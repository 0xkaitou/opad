import Combine
import Foundation
import Network

/// Opt-in HTTP/WebDAV listener over Documents plus user-picked folders (security-scoped bookmarks).
@MainActor final class FileServerController: ObservableObject {
    @Published var config = FileServerConfig() { didSet { if config != oldValue { restart() } } }
    @Published private(set) var isReady = false
    @Published private(set) var lastError: String?
    /// A PUT of Documents/omarchy-pad.json with a JSON object body was written: the shell reloads its config now.
    var onConfigPut: (@MainActor () -> Void)?
    /// A PNG was written into Documents/icons/.
    var onIconPut: (@MainActor () -> Void)?
    private var listener: NWListener?
    private let queue = DispatchQueue(label: "opad.fileserver")
    private static let bookmarksKey = "fileServer.folderBookmarks"

    static var documents: URL { FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0] }

    /// Documents plus bookmarked folders, with security scope started for the session.
    func roots() -> [(name: String, url: URL)] {
        var out: [(String, URL)] = [("Documents", Self.documents)]
        for (name, data) in (UserDefaults.standard.dictionary(forKey: Self.bookmarksKey) as? [String: Data]) ?? [:] {
            var stale = false
            if let url = try? URL(resolvingBookmarkData: data, options: [], relativeTo: nil, bookmarkDataIsStale: &stale) {
                _ = url.startAccessingSecurityScopedResource()
                out.append((name, url))
            }
        }
        return out
    }

    func addFolder(_ url: URL) {
        guard url.startAccessingSecurityScopedResource(), let data = try? url.bookmarkData() else { return }
        var all = (UserDefaults.standard.dictionary(forKey: Self.bookmarksKey) as? [String: Data]) ?? [:]
        var name = url.lastPathComponent == "Documents" ? "Folder" : url.lastPathComponent
        while all[name] != nil || name == "Documents" { name += "-" }
        all[name] = data
        UserDefaults.standard.set(all, forKey: Self.bookmarksKey)
        restart()
    }

    var readyURL: String? {
        guard isReady else { return nil }
        return "port \(config.listenPort)"
    }

    var statusText: String {
        if !config.isEnabled { return "off" }
        if let e = lastError { return e }
        return "port \(config.listenPort)"
    }

    var displayIP: String {
        if let bind = config.bindAddress, !bind.isEmpty { return bind }
        return AgentPairing.detectLocalAddresses().preferredDisplayIP
    }

    var mountGuide: FileServerMountInfo.MountGuide {
        FileServerMountInfo.mountGuide(ip: displayIP, port: config.listenPort)
    }

    /// Toggles the built-in WebDAV server on/off, auto-generating a local token if needed (never logged).
    func setEnabled(_ enabled: Bool, wm: WindowManager) throws {
        var cfg = wm.config.fileServer ?? FileServerConfig()
        cfg.enabled = enabled
        if enabled && (cfg.token ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            cfg.token = FileServerMountInfo.generateToken()
        }
        wm.config.fileServer = cfg
        try wm.saveConfig()
        config = cfg
    }

    /// Rotates the local WebDAV token and restarts the listener cleanly (never logged).
    func regenerateToken(wm: WindowManager) throws {
        var cfg = wm.config.fileServer ?? FileServerConfig()
        cfg.token = FileServerMountInfo.generateToken()
        wm.config.fileServer = cfg
        try wm.saveConfig()
        config = cfg
    }

    private func restart() {
        listener?.cancel(); listener = nil; isReady = false
        guard config.isEnabled else { return }
        do {
            let params = NWParameters.tcp
            let port = NWEndpoint.Port(rawValue: config.listenPort)!
            let l: NWListener
            if let bind = config.bindAddress, !bind.isEmpty, let ip = IPv4Address(bind) {
                params.requiredLocalEndpoint = .hostPort(host: .ipv4(ip), port: port)
                l = try NWListener(using: params)
            } else {
                l = try NWListener(using: params, on: port)
            }
            l.stateUpdateHandler = { [weak self] state in
                Task { @MainActor in
                    switch state {
                    case .ready: self?.isReady = true; self?.lastError = nil; ServiceLog.write("fileServer ready port=\(self?.config.listenPort ?? 0)")
                    case .failed(let e): self?.isReady = false; self?.lastError = e.localizedDescription; ServiceLog.write("fileServer failed \(e)")
                    default: break
                    }
                }
            }
            let router = Self.router(roots: roots(), token: config.token ?? "",
                                     iconPut: { [weak self] in self?.onIconPut?() }) { [weak self] in self?.onConfigPut?() }
            let queue = self.queue
            l.newConnectionHandler = { connection in Self.serve(connection, router: router, queue: queue) }
            l.start(queue: queue)
            listener = l
        } catch { lastError = error.localizedDescription }
    }

    /// The listener's router; a config write is handed to the main actor once it is on disk.
    nonisolated static func router(roots: [(name: String, url: URL)], token: String,
                                   iconPut: (@MainActor @Sendable () -> Void)? = nil,
                                   configPut: @escaping @MainActor @Sendable () -> Void) -> FileServerRouter {
        var router = FileServerRouter(roots: roots, token: token)
        router.onWrite = { parts, body in
            if UserIconWrite.applies(parts: parts), let iconPut { Task { @MainActor in iconPut() } }
            guard ConfigHotReload.applies(parts: parts, body: body) else { return }
            Task { @MainActor in configPut() }
        }
        return router
    }

    nonisolated private static func serve(_ c: NWConnection, router: FileServerRouter, queue: DispatchQueue) {
        c.start(queue: queue)
        var buffer = Data()
        var sentContinue = false
        func finish(_ response: HTTPResponse, head: Bool = false) {
            c.send(content: response.serialized(head: head), contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in c.cancel() })
        }
        func read() {
            c.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { data, _, done, error in
                if let data { buffer.append(data) }
                switch HTTPRequest.parse(buffer) {
                case .invalid: finish(.json(400, ["error": "bad request"]))
                case .request(let req, _): finish(router.handle(req), head: req.method == "HEAD")
                case .need:
                    if !sentContinue && HTTPRequest.expectsContinue(buffer) {
                        sentContinue = true
                        c.send(content: Data("HTTP/1.1 100 Continue\r\n\r\n".utf8), completion: .idempotent)
                    }
                    if done || error != nil { c.cancel() } else { read() }
                }
            }
        }
        read()
    }
}

import UIKit
import UniformTypeIdentifiers

/// Presents the system folder picker and hands the chosen folder (as a bookmark) to the file server.
final class FolderPicker: NSObject, UIDocumentPickerDelegate {
    private static var current: FolderPicker?
    private let done: (URL) -> Void
    private init(done: @escaping (URL) -> Void) { self.done = done }
    @MainActor static func present(done: @escaping (URL) -> Void) {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        guard var top = scene?.keyWindow?.rootViewController else { return }
        while let next = top.presentedViewController { top = next }
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.folder])
        let helper = FolderPicker(done: done)
        current = helper
        picker.delegate = helper
        top.present(picker, animated: true)
    }
    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        if let url = urls.first { done(url) }
        Self.current = nil
    }
    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { Self.current = nil }
}
