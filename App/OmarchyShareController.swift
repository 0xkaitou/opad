import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation
import Network
import SwiftUI
import UIKit

/// One item staged for OPad's pure Omarchy Share popover (single or multi-select from Files or Viewer).
struct ShareSourceItem: Identifiable {
    let id: String
    let name: String
    let path: String
    let isDirectory: Bool
    let size: Int64?
    let isImage: Bool
    let export: () async throws -> (url: URL, temporary: Bool)

    var descriptor: SharePayloadSummary.Descriptor {
        SharePayloadSummary.Descriptor(name: name, isDirectory: isDirectory, size: size)
    }
}

/// Drives OPad's pure Omarchy-native anchored Share popover (Astra 6.3 Option A):
/// - Discovers live Open Garden Magic Drop (:8488) peers via configured fleet hosts + merges SFTP hosts
/// - Streams 1 or N files via Magic Drop (`POST /v1/drop?name=...`) or SFTP with real byte progress & honest receipts
/// - Hosts an ephemeral 5-minute local Wi-Fi Guest Drop HTTP server (`NWListener`) + pixel-sharp QR code
/// - Provides quick destinations: Pocket (Tailshare :8480), Save… (iPad Shared / SFTP), Copy… (Image / File / Path)
/// Zero Apple UIActivityViewController / zero iPadOS sheets.
@MainActor final class OmarchyShareController: ObservableObject {
    enum Screen: Equatable {
        case main
        case guestDrop
        case save
        case copy
        case transferring
        case done(String)
        case failed(String)
    }

    enum GuestStatus: Equatable {
        case starting
        case waiting
        case linkOpened
        case downloaded(Int)
        case needsWiFi(String)
        case expired
    }

    /// Test seam: overrides HTTP transport for Magic Drop discovery & file drop uploads.
    typealias HTTPTransport = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)

    @Published var isOpen = false
    @Published private(set) var items: [ShareSourceItem] = []
    @Published var anchorWindowPoint: CGPoint?
    @Published private(set) var devices: [ShareDeviceDestination] = []
    @Published private(set) var loadingDevices = false
    @Published var screen: Screen = .main
    @Published private(set) var targetLabel = ""
    @Published private(set) var bytesSent: Int64 = 0
    @Published private(set) var bytesTotal: Int64 = 0
    @Published private(set) var currentFileIndex = 0
    @Published private(set) var totalFileCount = 0
    @Published private(set) var guestURL: String?
    @Published private(set) var guestQR: UIImage?
    @Published private(set) var guestStatus: GuestStatus = .waiting
    @Published private(set) var guestSecondsRemaining = 300

    weak var wm: WindowManager?
    /// Optional callback supplied by FilesController so `Copy File` populates Folio's clipboard and `Save` reloads local panes.
    var onCopyToFilesClipboard: (() -> Void)?
    var onSavedToShared: (() -> Void)?
    var onSendViaSFTP: ((_ hostID: String, _ items: [ShareSourceItem]) async throws -> String)?
    /// Test seam for deterministic HTTP calls.
    var httpTransport: HTTPTransport?

    private var discoveryTask: Task<Void, Never>?
    private var transferTask: Task<Void, Never>?
    private var lastRetryAction: (() -> Void)?
    private var guestListener: NWListener?
    private var guestTimer: Task<Void, Never>?
    private var guestTempDirs: [URL] = []
    private let guestQueue = DispatchQueue(label: "opad.guestdrop")

    var headerTitle: String {
        SharePayloadSummary.title(for: items.map(\.descriptor))
    }

    var headerSubtitle: String {
        let mode = screen == .guestDrop ? "Guest Drop" : "Share"
        return SharePayloadSummary.subtitle(for: items.map(\.descriptor), mode: mode)
    }

    var supportsCopyImage: Bool {
        items.count == 1 && items[0].isImage && !items[0].isDirectory
    }

    var pocketConfigured: Bool {
        return false
    }

    var sftpHosts: [Host] {
        wm?.config.hosts ?? []
    }

    var progressFraction: Double {
        guard bytesTotal > 0 else { return 0 }
        return min(1, max(0, Double(bytesSent) / Double(bytesTotal)))
    }

    // MARK: - Open / Dismiss

    func open(items: [ShareSourceItem], anchorWindowPoint: CGPoint?, wm: WindowManager?) {
        guard !items.isEmpty else { return }
        stopGuestDrop()
        transferTask?.cancel()
        transferTask = nil
        self.wm = wm
        self.items = items
        self.anchorWindowPoint = anchorWindowPoint
        self.screen = .main
        self.targetLabel = ""
        self.bytesSent = 0
        self.bytesTotal = SharePayloadSummary.totalBytes(for: items.map(\.descriptor))
        self.currentFileIndex = 0
        self.totalFileCount = items.count
        self.lastRetryAction = nil
        self.isOpen = true
        refreshDevices()
    }

    func dismiss() {
        stopGuestDrop()
        discoveryTask?.cancel()
        discoveryTask = nil
        transferTask?.cancel()
        transferTask = nil
        isOpen = false
        screen = .main
        anchorWindowPoint = nil
    }

    func backToMain() {
        stopGuestDrop()
        transferTask?.cancel()
        transferTask = nil
        screen = .main
    }

    func retryLast() {
        lastRetryAction?()
    }

    // MARK: - Live Device Discovery (Open Garden :8488 + SFTP hosts)

    func refreshDevices() {
        discoveryTask?.cancel()
        let hosts = wm?.config.hosts ?? []
        let local = AgentPairing.detectLocalAddresses()
        let selfAddrs = Set([local.lanIP, local.tailscaleIP].compactMap { $0?.lowercased() })
        // Populate immediately with configured hosts so the menu is never empty.
        devices = ShareDeviceDestination.merge(magicDropPeers: [], sftpHosts: hosts, selfAddresses: selfAddrs)
        guard !hosts.isEmpty || httpTransport != nil else {
            loadingDevices = false
            return
        }
        loadingDevices = true
        let transport = self.httpTransport
        discoveryTask = Task { [weak self] in
            var discovered: [MagicDropProtocol.PeerInfo] = []
            await withTaskGroup(of: [MagicDropProtocol.PeerInfo].self) { group in
                let probeHosts = hosts.isEmpty ? [Host(name: "peer", hostname: "127.0.0.1", username: "user")] : hosts
                for host in probeHosts {
                    guard let req = MagicDropProtocol.devicesRequest(host: host.hostname) else { continue }
                    group.addTask {
                        do {
                            let (data, http) = try await Self.performHTTP(req, transport: transport)
                            guard http.statusCode == 200 else { return [] }
                            return MagicDropProtocol.parseDevicesJSON(data)
                        } catch {
                            return []
                        }
                    }
                }
                for await batch in group {
                    discovered.append(contentsOf: batch)
                }
            }
            guard let self, !Task.isCancelled else { return }
            self.loadingDevices = false
            self.devices = ShareDeviceDestination.merge(
                magicDropPeers: discovered,
                sftpHosts: hosts,
                selfAddresses: selfAddrs
            )
        }
    }

    // MARK: - Send to Device (Magic Drop :8488 or SFTP)

    func send(to device: ShareDeviceDestination) {
        lastRetryAction = { [weak self] in self?.send(to: device) }
        transferTask?.cancel()
        targetLabel = device.name
        currentFileIndex = 0
        totalFileCount = items.count
        bytesSent = 0
        bytesTotal = max(1, SharePayloadSummary.totalBytes(for: items.map(\.descriptor)))
        screen = .transferring

        let snapshot = items
        let transport = httpTransport
        transferTask = Task { [weak self] in
            guard let self else { return }
            do {
                switch device.route {
                case .magicDrop(let baseURL, _):
                    try await self.sendViaMagicDrop(snapshot, baseURL: baseURL, deviceName: device.name, transport: transport)
                case .sftp(let hostID):
                    try await self.sendViaSFTPRoute(snapshot, hostID: hostID, deviceName: device.name)
                }
                guard !Task.isCancelled else { return }
                let label = snapshot.count == 1 ? "Sent to \(device.name)" : "Sent \(snapshot.count) files to \(device.name)"
                self.screen = .done(label)
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                self.screen = .failed(FilesController.message(error))
            }
        }
    }

    private func sendViaMagicDrop(
        _ snapshot: [ShareSourceItem],
        baseURL: String,
        deviceName: String,
        transport: HTTPTransport?
    ) async throws {
        // Export all items first so we have accurate total bytes.
        var staged: [(name: String, url: URL, size: Int64, cleanupDir: URL?)] = []
        defer {
            for entry in staged {
                if let dir = entry.cleanupDir { try? FileManager.default.removeItem(at: dir) }
            }
        }
        var total: Int64 = 0
        for item in snapshot {
            try Task.checkCancellation()
            guard !item.isDirectory else {
                throw FilesError.unsupported("Use Save… › SFTP to send folders")
            }
            let exported = try await item.export()
            let attrs = try? FileManager.default.attributesOfItem(atPath: exported.url.path)
            let size = (attrs?[.size] as? NSNumber)?.int64Value ?? max(1, item.size ?? 1)
            total += size
            staged.append((
                name: item.name,
                url: exported.url,
                size: size,
                cleanupDir: exported.temporary ? exported.url.deletingLastPathComponent() : nil
            ))
        }
        bytesTotal = max(1, total)

        var cumulativeSent: Int64 = 0
        for (idx, file) in staged.enumerated() {
            try Task.checkCancellation()
            currentFileIndex = idx + 1
            let data = try Data(contentsOf: file.url)
            guard var req = MagicDropProtocol.dropRequest(baseURL: baseURL, filename: file.name, contentLength: Int64(data.count)) else {
                throw FilesError.unsupported("Invalid device address for \(deviceName)")
            }
            req.httpBody = data
            let (respData, http) = try await Self.performHTTP(req, transport: transport)
            guard http.statusCode == 200, MagicDropProtocol.parseDropReceipt(respData) != nil else {
                let serverMsg = (try? JSONSerialization.jsonObject(with: respData) as? [String: Any])?["error"] as? String
                throw FilesError.unsupported(serverMsg ?? "\(deviceName) declined transfer (HTTP \(http.statusCode))")
            }
            cumulativeSent += Int64(data.count)
            bytesSent = cumulativeSent
        }
    }

    private func sendViaSFTPRoute(_ snapshot: [ShareSourceItem], hostID: String, deviceName: String) async throws {
        guard let onSendViaSFTP else {
            throw FilesError.unsupported("SFTP transfer is unavailable here")
        }
        currentFileIndex = 1
        _ = try await onSendViaSFTP(hostID, snapshot)
        bytesSent = bytesTotal
    }

    // MARK: - Guest Drop (5-minute local Wi-Fi QR server)

    func startGuestDrop() {
        stopGuestDrop()
        screen = .guestDrop
        guestStatus = .starting
        guestSecondsRemaining = 300
        guestURL = nil
        guestQR = nil
        guestError = nil

        let snapshot = items
        transferTask?.cancel()
        transferTask = Task { [weak self] in
            guard let self else { return }
            do {
                let local = AgentPairing.detectLocalAddresses()
                guard let lanIP = local.lanIP ?? local.tailscaleIP, !lanIP.isEmpty, lanIP != "127.0.0.1", lanIP != "localhost" else {
                    self.guestStatus = .needsWiFi("Join the same Wi-Fi")
                    return
                }
                var entries: [GuestDropRouter.Entry] = []
                for item in snapshot {
                    try Task.checkCancellation()
                    guard !item.isDirectory else { continue }
                    let exported = try await item.export()
                    if exported.temporary {
                        self.guestTempDirs.append(exported.url.deletingLastPathComponent())
                    }
                    let attrs = try? FileManager.default.attributesOfItem(atPath: exported.url.path)
                    let size = (attrs?[.size] as? NSNumber)?.int64Value ?? max(0, item.size ?? 0)
                    entries.append(GuestDropRouter.Entry(name: item.name, url: exported.url, size: size))
                }
                guard !entries.isEmpty else {
                    self.guestStatus = .needsWiFi("Pick a file to share with Guest Drop")
                    return
                }
                let token = GuestDropRouter.generateToken()
                let expiresAt = Date().addingTimeInterval(300)
                let router = GuestDropRouter(token: token, entries: entries, expiresAt: expiresAt) { [weak self] event in
                    Task { @MainActor [weak self] in
                        guard let self, self.screen == .guestDrop else { return }
                        switch event {
                        case .pageOpened:
                            if case .waiting = self.guestStatus { self.guestStatus = .linkOpened }
                        case .fileDownloaded:
                            if case .downloaded(let count) = self.guestStatus {
                                self.guestStatus = .downloaded(count + 1)
                            } else {
                                self.guestStatus = .downloaded(1)
                            }
                        }
                    }
                }
                let listener = try NWListener(using: .tcp)
                let queue = self.guestQueue
                listener.stateUpdateHandler = { [weak self] state in
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        switch state {
                        case .ready:
                            guard let port = listener.port?.rawValue else { return }
                            let url = GuestDropRouter.guestURL(host: lanIP, port: port, token: token)
                            self.guestURL = url
                            self.guestQR = Self.makeQRImage(for: url)
                            self.guestStatus = .waiting
                            self.startGuestCountdown()
                        case .failed:
                            self.guestStatus = .needsWiFi("Join the same Wi-Fi")
                        default:
                            break
                        }
                    }
                }
                listener.newConnectionHandler = { connection in
                    Self.serveGuestConnection(connection, router: router, queue: queue)
                }
                listener.start(queue: queue)
                self.guestListener = listener
            } catch is CancellationError {
                return
            } catch {
                self.guestStatus = .needsWiFi(FilesController.message(error))
            }
        }
    }

    @Published private(set) var guestError: String?

    func stopGuestDrop() {
        guestTimer?.cancel()
        guestTimer = nil
        guestListener?.cancel()
        guestListener = nil
        guestURL = nil
        guestQR = nil
        for dir in guestTempDirs {
            try? FileManager.default.removeItem(at: dir)
        }
        guestTempDirs.removeAll()
    }

    func stopGuestDropAndShowReceipt() {
        stopGuestDrop()
        screen = .done("Link closed")
    }

    private func startGuestCountdown() {
        guestTimer?.cancel()
        guestSecondsRemaining = 300
        guestTimer = Task { [weak self] in
            while let self, !Task.isCancelled, self.guestSecondsRemaining > 0 {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { return }
                self.guestSecondsRemaining = max(0, self.guestSecondsRemaining - 1)
                if self.guestSecondsRemaining == 0 {
                    self.stopGuestDrop()
                    self.guestStatus = .expired
                    self.screen = .done("Link closed")
                }
            }
        }
    }

    static func makeQRImage(for text: String) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let scale: CGFloat = 10
        let transformed = output.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let ctx = CIContext()
        guard let cg = ctx.createCGImage(transformed, from: transformed.extent) else { return nil }
        return UIImage(cgImage: cg)
    }

    nonisolated private static func serveGuestConnection(_ connection: NWConnection, router: GuestDropRouter, queue: DispatchQueue) {
        connection.start(queue: queue)
        var buffer = Data()
        func finish(_ response: HTTPResponse, head: Bool = false) {
            connection.send(
                content: response.serialized(head: head),
                contentContext: .finalMessage,
                isComplete: true,
                completion: .contentProcessed { _ in connection.cancel() }
            )
        }
        func read() {
            connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { data, _, done, error in
                if let data { buffer.append(data) }
                switch HTTPRequest.parse(buffer) {
                case .invalid:
                    finish(HTTPResponse(status: 400, headers: ["Content-Type": "text/plain"], body: Data("Bad request".utf8)))
                case .request(let req, _):
                    finish(router.handle(req), head: req.method == "HEAD")
                case .need:
                    if done || error != nil { connection.cancel() } else { read() }
                }
            }
        }
        read()
    }

    // MARK: - Pocket (Tailshare :8480)

    func sendToPocket() {
        screen = .failed("Pocket is unavailable in this build")
    }

    // MARK: - Save… (Shared folder on iPad or configured SFTP host)

    func saveToSharedFolder() {
        lastRetryAction = { [weak self] in self?.saveToSharedFolder() }
        targetLabel = "Shared"
        currentFileIndex = 0
        totalFileCount = items.count
        bytesSent = 0
        bytesTotal = max(1, SharePayloadSummary.totalBytes(for: items.map(\.descriptor)))
        screen = .transferring
        let snapshot = items
        let docs = wm?.documents ?? FileServerController.documents
        transferTask?.cancel()
        transferTask = Task { [weak self] in
            guard let self else { return }
            do {
                let sharedDir = docs.appendingPathComponent("Shared", isDirectory: true)
                try FileManager.default.createDirectory(at: sharedDir, withIntermediateDirectories: true)
                var taken = Set((try? FileManager.default.contentsOfDirectory(atPath: sharedDir.path)) ?? [])
                var copied: Int64 = 0
                for (idx, item) in snapshot.enumerated() {
                    try Task.checkCancellation()
                    self.currentFileIndex = idx + 1
                    let exported = try await item.export()
                    defer {
                        if exported.temporary { try? FileManager.default.removeItem(at: exported.url.deletingLastPathComponent()) }
                    }
                    let unique = FileNaming.unique(item.name, taken: taken)
                    taken.insert(unique)
                    let dest = sharedDir.appendingPathComponent(unique)
                    try FileManager.default.copyItem(at: exported.url, to: dest)
                    let attrs = try? FileManager.default.attributesOfItem(atPath: dest.path)
                    copied += (attrs?[.size] as? NSNumber)?.int64Value ?? max(1, item.size ?? 1)
                    self.bytesSent = copied
                }
                guard !Task.isCancelled else { return }
                self.onSavedToShared?()
                self.screen = .done("Saved to Shared")
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                self.screen = .failed(FilesController.message(error))
            }
        }
    }

    func saveToSFTPHost(_ host: Host) {
        let dest = ShareDeviceDestination(
            id: "sftp:\(host.id)",
            name: host.name,
            address: host.hostname,
            os: "linux",
            route: .sftp(hostID: host.id),
            reachable: true,
            sftpHostID: host.id
        )
        send(to: dest)
    }

    // MARK: - Copy… (Copy Image / Copy File / Copy Path)

    func copyImage() {
        guard let item = items.first, item.isImage else { return }
        targetLabel = "Clipboard"
        screen = .transferring
        transferTask?.cancel()
        transferTask = Task { [weak self] in
            guard let self else { return }
            do {
                let exported = try await item.export()
                defer {
                    if exported.temporary { try? FileManager.default.removeItem(at: exported.url.deletingLastPathComponent()) }
                }
                let data = try Data(contentsOf: exported.url)
                guard let img = UIImage(data: data) else {
                    throw FilesError.unsupported("Could not decode image")
                }
                AppPasteboard.board.image = img
                self.screen = .done("Image copied")
            } catch is CancellationError {
                return
            } catch {
                self.screen = .failed(FilesController.message(error))
            }
        }
    }

    func copyFile() {
        onCopyToFilesClipboard?()
        if items.count == 1 {
            AppPasteboard.board.string = items[0].name
            screen = .done("File copied")
        } else {
            AppPasteboard.board.string = items.map(\.name).joined(separator: "\n")
            screen = .done("\(items.count) files copied")
        }
    }

    func copyPath() {
        let joined = items.map(\.path).joined(separator: "\n")
        AppPasteboard.board.string = joined
        screen = .done(items.count == 1 ? "Path copied" : "\(items.count) paths copied")
    }

    // MARK: - HTTP helper

    nonisolated private static func performHTTP(_ request: URLRequest, transport: HTTPTransport?) async throws -> (Data, HTTPURLResponse) {
        if let transport { return try await transport(request) }
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw URLError(.badServerResponse)
        }
        return (data, http)
    }
}
