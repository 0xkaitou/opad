import Foundation
import SwiftUI
import UIKit
import Citadel
import Crypto
import NIOCore
import NIOSSH

/// Output captured from a non-interactive SSH exec command.
struct RemoteExecResult: Sendable {
    var stdout: String
    var stderr: String
    var exitCode: Int
}

/// The tile's link to its host for an image paste: one upload and one command. Tests swap in a mock.
protocol RemoteClipTransport: Sendable {
    func upload(_ data: Data, to path: String, directories: [String]) async throws
    func exec(_ command: String) async throws -> RemoteExecResult
}

/// The real transport: SFTP over the tile's SSH connection (folders 0700, the file 0600) and an SSH exec.
struct SSHClipTransport: RemoteClipTransport, @unchecked Sendable {
    let ssh: SSHClient

    func upload(_ data: Data, to path: String, directories: [String]) async throws {
        try await ssh.withSFTP { client in
            var folder = SFTPFileAttributes()
            folder.permissions = 0o700
            for dir in directories { try? await client.createDirectory(atPath: dir, attributes: folder) }
            var attrs = SFTPFileAttributes()
            attrs.permissions = 0o600
            let file = try await client.openFile(filePath: path, flags: [.write, .create, .truncate], attributes: attrs)
            do {
                var offset = 0
                while offset < data.count {
                    try Task.checkCancellation()
                    let end = min(offset + 32 * 1024, data.count)
                    try await file.write(ByteBuffer(bytes: data[offset..<end]), at: UInt64(offset))
                    offset = end
                }
                try await file.close()
            } catch {
                try? await file.close()
                throw error
            }
        }
    }

    func exec(_ command: String) async throws -> RemoteExecResult {
        try await RemoteDisplaySession.exec(ssh, command: command)
    }
}

/// Manages one `.remoteDisplay` tile's SSH stream session, loopback forward, and lifecycle.
@MainActor final class RemoteDisplaySession: ObservableObject {
    enum Phase: Equatable {
        case idle
        case connecting(String)
        case helperMissing(hostName: String)
        case installingHelper
        case streaming(URL, HostStreamResponse)
        case noBackend(String)
        case error(String)
    }

    let tileID: UUID
    @Published var request: RemoteDisplayRequest
    @Published var phase: Phase = .idle
    @Published var hostName: String = "host"
    @Published var syncClipboard: Bool
    @Published var helperReviewOpen = false

    weak var webView: RemoteDisplayWebView?
    /// Replaces the SSH transport for an image paste (tests).
    var clipTransport: RemoteClipTransport?
    /// Replaces the web view as where the Ctrl+V after an image paste goes (tests).
    var keySink: ((RemoteHIDKeyPayload) -> Void)?
    private var pasteTask: Task<RemoteClipImage.Outcome, Never>?
    /// Counts paste requests; one still waiting its turn when a newer one arrives is dropped.
    private var pasteGeneration = 0
    /// Pastes asked for and not yet finished; a paste asked for while one is unfinished waits its turn.
    private var pastesPending = 0
    /// How long the host gets for the upload and for `clip-image` (tests shorten it).
    var clipTimeout: TimeInterval = RemoteClipImage.timeout

    private var forward: LoopbackForward?
    private var ownedSSH: SSHClient?
    private var activeSSH: SSHClient?
    private var startTask: Task<Void, Never>?
    private var resizeTask: Task<Void, Never>?
    private var lastSentSize: CGSize = .zero
    private var startedSessionName: String?

    init(tileID: UUID, request: RemoteDisplayRequest) {
        self.tileID = tileID
        self.request = request
        self.syncClipboard = request.syncClipboard
    }

    func start(using wm: WindowManager, initialSize: CGSize) {
        startTask?.cancel()
        resizeTask?.cancel()
        closeForwardOnly()
        helperReviewOpen = false

        // Direct loopback URL path (used for local loopback fixtures and tests).
        if let direct = request.directURL {
            guard let url = URL(string: direct), RemoteDisplayURLPolicy.isLoopbackStreamURL(url),
                  let port = url.port else {
                phase = .error("Refusing non-loopback stream URL")
                return
            }
            let response = HostStreamResponse(
                port: port,
                token: "loopback-session",
                backend: request.backend ?? .xpra,
                path: nil,
                bind: "127.0.0.1",
                reattached: nil
            )
            hostName = "127.0.0.1"
            phase = .streaming(url, response)
            return
        }

        guard let host = resolveHost(in: wm) else {
            phase = .error("No SSH host configured. Press \(wm.leader.glyph)+, to add one.")
            return
        }
        hostName = host.name
        phase = .connecting("Connecting to \(host.name)…")

        let targetSize = initialSize.width >= 160 && initialSize.height >= 100
            ? initialSize
            : CGSize(width: 1024, height: 768)

        startTask = Task { [weak self] in
            guard let self else { return }
            await self.runLaunch(wm: wm, host: host, size: targetSize)
        }
    }

    func installHelperAndStart(using wm: WindowManager, initialSize: CGSize) {
        startTask?.cancel()
        guard let host = resolveHost(in: wm) else {
            phase = .error("No SSH host configured")
            return
        }
        guard let scriptData = RemoteDisplayBridge.helperScriptData() else {
            phase = .error("Bundled host-gui-stream.sh helper not found")
            return
        }
        hostName = host.name
        helperReviewOpen = false
        phase = .installingHelper

        let targetSize = initialSize.width >= 160 && initialSize.height >= 100
            ? initialSize
            : CGSize(width: 1024, height: 768)

        startTask = Task { [weak self] in
            guard let self else { return }
            do {
                let ssh = try await self.acquireSSHClient(wm: wm, host: host)
                try Task.checkCancellation()
                try await Self.installHelper(scriptData, via: ssh)
                try Task.checkCancellation()
                await self.runLaunch(wm: wm, host: host, size: targetSize, existingSSH: ssh)
            } catch is CancellationError {
                return
            } catch {
                self.phase = .error("Install helper failed: \(error.localizedDescription)")
            }
        }
    }

    func scheduleResize(_ size: CGSize) {
        guard size.width >= 160, size.height >= 100 else { return }
        let rounded = CGSize(width: size.width.rounded(), height: size.height.rounded())
        guard rounded != lastSentSize else { return }
        resizeTask?.cancel()
        resizeTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
            guard !Task.isCancelled, let self else { return }
            self.lastSentSize = rounded
            let width = Int(rounded.width)
            let height = Int(rounded.height)
            self.webView?.notifyResize(width: width, height: height)
            if let ssh = self.activeSSH, let name = self.startedSessionName {
                let cmd = RemoteDisplayCommandBuilder.resizeCommand(sessionName: name, size: rounded)
                _ = try? await Self.exec(ssh, command: cmd)
            }
        }
    }

    func stop(sendRemoteStop: Bool = true) {
        startTask?.cancel(); startTask = nil
        resizeTask?.cancel(); resizeTask = nil
        closeForwardOnly()

        let sshToStop = sendRemoteStop ? activeSSH : nil
        let sessionToStop = startedSessionName
        let sshToClose = ownedSSH
        activeSSH = nil
        ownedSSH = nil
        startedSessionName = nil

        if sshToStop != nil || sshToClose != nil {
            Task.detached {
                if let ssh = sshToStop, let name = sessionToStop {
                    let cmd = RemoteDisplayCommandBuilder.stopCommand(sessionName: name)
                    _ = try? await RemoteDisplaySession.exec(ssh, command: cmd)
                }
                if let sshToClose {
                    try? await sshToClose.close()
                }
            }
        }
    }

    /// Pastes a PNG into the streamed app: upload it, have the host helper put it on the X11 CLIPBOARD, then Ctrl+V.
    /// Pastes run one after another, never two at once; of those queued behind a slow one, only the newest runs.
    func pasteImage(_ png: Data) async -> RemoteClipImage.Outcome {
        let previous = pasteTask
        pasteGeneration += 1
        let generation = pasteGeneration
        let queued = pastesPending > 0
        pastesPending += 1
        let task = Task { [weak self] () -> RemoteClipImage.Outcome in
            _ = await previous?.value
            guard let self else { return .notStreaming }
            defer { self.pastesPending -= 1 }
            if queued, generation != self.pasteGeneration { return .superseded }
            return await self.runPaste(png)
        }
        pasteTask = task
        return await task.value
    }

    private func runPaste(_ png: Data) async -> RemoteClipImage.Outcome {
        guard case .streaming = phase else { return .notStreaming }
        guard !png.isEmpty else { return .noImage }
        guard png.count <= RemoteClipImage.maxBytes else { return .tooLarge }
        let transport: RemoteClipTransport
        if let clipTransport { transport = clipTransport }
        else if let ssh = activeSSH { transport = SSHClipTransport(ssh: ssh) }
        else { return .notStreaming }
        let name = startedSessionName ?? request.sessionName
        let path = RemoteClipImage.remotePath(sessionName: name)
        let outcome: RemoteClipImage.Outcome
        let limit = clipTimeout
        let directories = RemoteClipImage.directories(sessionName: name)
        let command = RemoteDisplayCommandBuilder.clipImageCommand(sessionName: name, remotePath: path)
        do {
            try await RemoteClipImage.deadline(limit) { try await transport.upload(png, to: path, directories: directories) }
            let result = try await RemoteClipImage.deadline(limit) { try await transport.exec(command) }
            outcome = RemoteClipImage.outcome(exitCode: result.exitCode, stdout: result.stdout, stderr: result.stderr)
        } catch is RemoteClipImage.TimedOut {
            outcome = .timedOut
        } catch {
            outcome = .failed(error.localizedDescription)
        }
        guard outcome == .pasted else {
            // The helper removes the file once it holds it; on any failure it may still be there. A host that timed out
            // is cleaned up in the background so the next paste does not wait on it too.
            let remove = RemoteDisplayCommandBuilder.removeFileCommand(path)
            let cleanup = Task { _ = try? await RemoteClipImage.deadline(limit) { try await transport.exec(remove) } }
            if outcome != .timedOut { await cleanup.value }
            return outcome
        }
        guard case .streaming = phase else { return .notStreaming }
        sendControlV()
        return .pasted
    }

    /// Ctrl+V (down, up) into the streamed app, which reads the image from its CLIPBOARD.
    private func sendControlV() {
        for type in ["keydown", "keyup"] {
            guard let payload = RemoteHIDKeyMapper.payload(
                type: type, hidUsage: UIKeyboardHIDUsage.keyboardV.rawValue, characters: "v",
                ctrl: true, shift: false, alt: false, meta: false, isRepeat: false
            ) else { continue }
            if let keySink { keySink(payload) } else { webView?.dispatchHIDKey(payload) }
        }
    }

    private func closeForwardOnly() {
        forward?.close()
        forward = nil
    }

    private func runLaunch(wm: WindowManager, host: Host, size: CGSize, existingSSH: SSHClient? = nil) async {
        do {
            let ssh: SSHClient
            if let existingSSH {
                ssh = existingSSH
            } else {
                ssh = try await acquireSSHClient(wm: wm, host: host)
            }
            try Task.checkCancellation()
            activeSSH = ssh

            let check = try await Self.exec(ssh, command: RemoteDisplayCommandBuilder.checkHelperCommand())
            try Task.checkCancellation()
            guard check.exitCode == 0, check.stdout.trimmingCharacters(in: .whitespacesAndNewlines) == "ok" else {
                phase = .helperMissing(hostName: host.name)
                return
            }

            phase = .connecting("Starting \(request.name) on \(host.name)…")
            let startCmd = RemoteDisplayCommandBuilder.startCommand(request: request, size: size)
            let result = try await Self.exec(ssh, command: startCmd)
            try Task.checkCancellation()

            if result.exitCode != 0 {
                let hint = Self.lastNonEmptyLine(result.stderr) ?? Self.lastNonEmptyLine(result.stdout)
                    ?? "Host helper exited with status \(result.exitCode)"
                if hint.localizedCaseInsensitiveContains("no streaming backend") {
                    phase = .noBackend(hint)
                } else {
                    phase = .error(hint)
                }
                return
            }

            let parsed = try HostStreamResponse.parse(result.stdout)
            startedSessionName = request.sessionName

            let tunnel = LoopbackForward(ssh: ssh, port: parsed.port)
            try await tunnel.start()
            try Task.checkCancellation()

            guard tunnel.localPort > 0,
                  let streamURL = RemoteDisplayURLPolicy.streamURL(localPort: tunnel.localPort, response: parsed),
                  RemoteDisplayURLPolicy.isLoopbackStreamURL(streamURL) else {
                tunnel.close()
                phase = .error("Refusing non-loopback stream bind")
                return
            }

            forward = tunnel
            lastSentSize = CGSize(width: size.width.rounded(), height: size.height.rounded())
            phase = .streaming(streamURL, parsed)
        } catch is CancellationError {
            return
        } catch {
            let text = SSHConnectionFailure.message(error, host: host.hostname) ?? error.localizedDescription
            phase = .error(text)
        }
    }

    private func resolveHost(in wm: WindowManager) -> Host? {
        let hosts = wm.config.hosts ?? []
        if let wanted = request.host, !wanted.isEmpty {
            if let exact = hosts.first(where: { $0.id == wanted || $0.name.caseInsensitiveCompare(wanted) == .orderedSame }) {
                return exact
            }
        }
        return hosts.first
    }

    private func acquireSSHClient(wm: WindowManager, host: Host) async throws -> SSHClient {
        // Reuse an already authenticated terminal connection on this display or peer display.
        let workspaces = [wm.remote, wm.displays?.peer(of: wm)?.remote].compactMap { $0 }
        for space in workspaces {
            if let live = space.sessions.values.first(where: { $0.host?.id == host.id && $0.connected }),
               let client = live.sshClient {
                return client
            }
        }
        if let ownedSSH { return ownedSSH }

        let auth = try Self.authentication(for: host)
        var untrusted = false
        let validator = TrustCheck(host: host) { _, _ in untrusted = true }
        try await SSHPreflight.connect(host: host.hostname, port: host.port ?? 22)
        do {
            let client = try await SSHClient.connect(
                host: host.hostname,
                port: host.port ?? 22,
                authenticationMethod: auth,
                hostKeyValidator: .custom(validator),
                reconnect: .never,
                group: .singleton,
                connectTimeout: .seconds(20)
            )
            ownedSSH = client
            return client
        } catch {
            if untrusted {
                throw RemoteFiles.Failure("Verify SSH host key for \(host.name) in a terminal tile first")
            }
            throw error
        }
    }

    static func authentication(for host: Host) throws -> SSHAuthenticationMethod {
        if let data = Vault.read("key/" + host.id) {
            let key = try data.count == 32
                ? Curve25519.Signing.PrivateKey(rawRepresentation: data)
                : Curve25519.Signing.PrivateKey(sshEd25519: data)
            return .ed25519(username: host.username, privateKey: key)
        }
        if let data = Vault.read("password/" + host.id), let password = String(data: data, encoding: .utf8) {
            return .passwordBased(username: host.username, password: password)
        }
        throw RemoteFiles.Failure("Add a credential for \(host.name) in Settings / Hosts")
    }

    private static func installHelper(_ data: Data, via ssh: SSHClient) async throws {
        try await ssh.withSFTP { client in
            try? await client.createDirectory(atPath: ".local")
            try? await client.createDirectory(atPath: ".local/bin")
            var attrs = SFTPFileAttributes()
            attrs.permissions = 0o755
            let file = try await client.openFile(
                filePath: RemoteDisplayCommandBuilder.remoteHelperRelativePath,
                flags: [.write, .create, .truncate],
                attributes: attrs
            )
            do {
                var offset = 0
                while offset < data.count {
                    try Task.checkCancellation()
                    let end = min(offset + 32 * 1024, data.count)
                    try await file.write(ByteBuffer(bytes: data[offset..<end]), at: UInt64(offset))
                    offset = end
                }
                try await file.close()
            } catch {
                try? await file.close()
                throw error
            }
        }
        _ = try await exec(ssh, command: "chmod 0755 \(RemoteDisplayCommandBuilder.remoteHelperPath)")
    }

    nonisolated static func exec(_ ssh: SSHClient, command: String) async throws -> RemoteExecResult {
        let stream = try await ssh.executeCommandStream(command, inShell: false)
        var stdout = Data()
        var stderr = Data()
        var exitCode = 0
        do {
            for try await chunk in stream {
                try Task.checkCancellation()
                switch chunk {
                case .stdout(let buffer):
                    if stdout.count < 64 * 1024 {
                        stdout.append(contentsOf: buffer.readableBytesView)
                    }
                case .stderr(let buffer):
                    if stderr.count < 64 * 1024 {
                        stderr.append(contentsOf: buffer.readableBytesView)
                    }
                }
            }
        } catch let failure as SSHClient.CommandFailed {
            exitCode = failure.exitCode
        }
        return RemoteExecResult(
            stdout: String(decoding: stdout, as: UTF8.self),
            stderr: String(decoding: stderr, as: UTF8.self),
            exitCode: exitCode
        )
    }

    private static func lastNonEmptyLine(_ text: String) -> String? {
        text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .last { !$0.isEmpty }
    }
}

/// Workspace-scoped coordinator owning all active `.remoteDisplay` tile sessions.
@MainActor final class RemoteDisplayBridge: ObservableObject {
    weak var wm: WindowManager?
    private(set) var sessions: [UUID: RemoteDisplaySession] = [:]

    func session(for tile: Tile) -> RemoteDisplaySession {
        if let existing = sessions[tile.id] { return existing }
        let request = RemoteDisplayRequest.decode(tile.address)
            ?? RemoteDisplayRequest(name: "GUI app", command: "xterm")
        let created = RemoteDisplaySession(tileID: tile.id, request: request)
        sessions[tile.id] = created
        return created
    }

    func reconcile(_ desk: Desktop) {
        var live = Set(desk.spaces.flatMap { $0.root?.tiles.map(\.id) ?? [] })
        if let pad = desk.scratchpad { live.insert(pad.tile.id) }
        if let peer = wm?.displays?.peer(of: wm!) {
            live.formUnion(peer.desk.spaces.flatMap { $0.root?.tiles.map(\.id) ?? [] })
            if let otherPad = peer.desk.scratchpad { live.insert(otherPad.tile.id) }
        }
        for id in Array(sessions.keys) where !live.contains(id) {
            sessions.removeValue(forKey: id)?.stop(sendRemoteStop: true)
        }
    }

    func label(for tile: Tile) -> String {
        if let session = sessions[tile.id] {
            return session.request.name
        }
        return RemoteDisplayRequest.decode(tile.address)?.name ?? "Remote Display"
    }

    func hostLabel(for tile: Tile) -> String {
        if let session = sessions[tile.id] {
            if case .streaming(_, let response) = session.phase {
                return "\(session.hostName) · \(response.backend.rawValue)"
            }
            return session.hostName
        }
        if let wanted = RemoteDisplayRequest.decode(tile.address)?.host, !wanted.isEmpty {
            return wanted
        }
        return wm?.config.hosts?.first?.name ?? "remote"
    }

    func deliverKey(tileID: UUID, type: String, hidUsage: Int, characters: String,
                    flags: UIKeyModifierFlags, isRepeat: Bool) -> Bool {
        guard let session = sessions[tileID],
              case .streaming = session.phase,
              let webView = session.webView else {
            return false
        }
        guard let payload = RemoteHIDKeyMapper.payload(
            type: type,
            hidUsage: hidUsage,
            characters: characters,
            ctrl: flags.contains(.control),
            shift: flags.contains(.shift),
            alt: flags.contains(.alternate),
            meta: flags.contains(.command),
            isRepeat: isRepeat
        ) else {
            return false
        }
        webView.dispatchHIDKey(payload)
        return true
    }

    /// The focused remote display's image paste (Cmd+V or Paste with an image on the clipboard).
    func pasteImage(tileID: UUID, from board: UIPasteboard) {
        guard let session = sessions[tileID] else { return }
        // Read the pasteboard here (UIKit wants the main thread); decode, encode and scale down off it.
        guard let clip = RemoteClipboardImage.read(board) else {
            report(.noImage)
            return
        }
        Task { [weak self] in
            let fitted: Result<Data, RemoteClipImage.Outcome> = await Task.detached(priority: .userInitiated) {
                guard let png = RemoteClipboardImage.png(from: clip) else { return .failure(.noImage) }
                guard let small = RemoteClipImage.fitting(png) else { return .failure(.tooLarge) }
                return .success(small)
            }.value
            let data: Data
            switch fitted {
            case .success(let small): data = small
            case .failure(let outcome):
                self?.report(outcome)
                return
            }
            let outcome = await session.pasteImage(data)
            self?.report(outcome)
        }
    }

    private func report(_ outcome: RemoteClipImage.Outcome) {
        guard let text = RemoteClipImage.message(outcome) else { return }
        wm?.notifications.post(title: text, kind: outcome == .noImage ? .info : .error)
    }

    static func helperScriptData() -> Data? {
        if let url = Bundle.main.url(forResource: "host-gui-stream", withExtension: "sh"),
           let data = try? Data(contentsOf: url) {
            return data
        }
        return nil
    }

    static func helperScriptText() -> String {
        helperScriptData().flatMap { String(data: $0, encoding: .utf8) }
            ?? "# host-gui-stream.sh is bundled in scripts/host-gui-stream.sh"
    }
}


/// The clipboard's image as PNG bytes: PNG as is; JPEG, GIF, WebP, HEIC and TIFF decoded and re-encoded. `read` runs on
/// main (the pasteboard), `png(from: Clip)` anywhere (the slow decode and encode).
enum RemoteClipboardImage {
    static let types = ["public.png", "public.jpeg", "com.compuserve.gif", "org.webmproject.webp", "public.heic", "public.tiff"]

    /// What the pasteboard holds, read without decoding it.
    enum Clip: @unchecked Sendable {
        case data(Data, type: String)
        case image(UIImage)
    }

    @MainActor static func read(_ board: UIPasteboard) -> Clip? {
        guard board.hasImages else { return nil }
        for type in types {
            guard let data = board.data(forPasteboardType: type), !data.isEmpty else { continue }
            return .data(data, type: type)
        }
        return board.image.map(Clip.image)
    }

    static func png(from clip: Clip) -> Data? {
        switch clip {
        case .data(let data, let type):
            if type == "public.png", data.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return data }
            return UIImage(data: data)?.pngData()
        case .image(let image):
            return image.pngData()
        }
    }

    @MainActor static func png(from board: UIPasteboard) -> Data? {
        read(board).flatMap { png(from: $0) }
    }
}
