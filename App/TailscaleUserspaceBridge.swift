import Foundation
import NIOCore
import NIOPosix
import Security
import UIKit
#if OPAD_TSNET
import Darwin
import LibTailscale
#endif

/// Errors emitted by the embedded userspace Tailscale bridge.
enum TailscaleBridgeError: LocalizedError, Equatable {
    case notBuilt
    case invalidPort
    case invalidAuthKey
    case failedToStart(String)
    case dialFailed(String)
    case loginRequired(URL)
    case closed

    var errorDescription: String? {
        switch self {
        case .notBuilt:
            return TailscaleBuildSupport.unavailableMessage
        case .invalidPort:
            return "Invalid target port for Tailscale connection"
        case .invalidAuthKey:
            return "Auth key must be a single non-empty token"
        case let .failedToStart(message):
            return "Embedded Tailscale failed to start: \(message)"
        case let .dialFailed(message):
            return "Tailscale dial failed: \(message)"
        case .loginRequired:
            return "Waiting for Tailscale sign-in in the browser tile"
        case .closed:
            return "Tailscale loopback bridge is closed"
        }
    }
}

/// Bidirectional byte stream returned by a userspace Tailscale dialer.
protocol TailscaleStream: AnyObject, Sendable {
    func read(maxBytes: Int) async throws -> Data
    func write(_ data: Data) async throws
    func closeWrite() async
    func close() async
}

/// Runtime options passed to a userspace Tailscale node implementation.
struct TailscaleRuntimeOptions: Equatable, Sendable {
    var hostname: String
    var stateDirectory: URL
    var authKey: String?
    var controlURL: URL?
    var ephemeral: Bool
    var disableTelemetry: Bool = true
}

/// Status update emitted by the underlying userspace Tailscale node.
struct TailscaleBackendEvent: Equatable, Sendable {
    var state: TailscaleMeshState
    var loginURL: URL?
}

/// Userspace Tailscale node & dialer interface.
/// Under `#if OPAD_TSNET`, backed by `tailscale/libtailscale` (`tsnet`).
/// In unit/integration tests, backed by an injected in-process dialer.
protocol TailscaleStreamDialer: AnyObject, Sendable {
    func start(
        options: TailscaleRuntimeOptions,
        onStatus: @escaping @Sendable (TailscaleBackendEvent) -> Void
    ) async throws
    func dial(host: String, port: Int) async throws -> TailscaleStream
    func stop() async
}

/// Injectable Keychain secret store for the Tailscale auth key (`"tailscale/authkey"`).
protocol TailscaleSecretStore: Sendable {
    func read(account: String) -> Data?
    func save(_ value: Data, account: String) throws
    func delete(account: String) throws
}

struct VaultTailscaleSecretStore: TailscaleSecretStore {
    func read(account: String) -> Data? {
        Vault.read(account)
    }

    func save(_ value: Data, account: String) throws {
        try Vault.save(value, account)
    }

    func delete(account: String) throws {
        let status = SecItemDelete(Vault.query(account) as CFDictionary)
        if status != errSecSuccess && status != errSecItemNotFound {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
    }
}

/// Result of inspecting `Documents/tailscale-authkey.import` (or `tailscale.authKeyFile`).
enum TailscaleAuthKeyImportResult: Equatable {
    case notPresent
    case imported
    case failed(String)
}

/// Zero-UI auth-key importer: reads `Documents/tailscale-authkey.import`, stores it in Keychain
/// under `"tailscale/authkey"`, and deletes the plaintext import file from `Documents/`.
enum TailscaleAuthKeyImporter {
    static func consumeImportFile(
        in documents: URL,
        config: TailscaleConfig?,
        store: TailscaleSecretStore
    ) -> TailscaleAuthKeyImportResult {
        let filename = config?.effectiveAuthKeyFilename ?? TailscaleConfig.defaultAuthKeyImportFilename
        let fileURL = documents.appendingPathComponent(filename)
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return .notPresent
        }
        do {
            let data = try Data(contentsOf: fileURL)
            guard data.count <= 4096,
                  let text = String(data: data, encoding: .utf8),
                  let authKey = TailscaleConfig.extractAuthKey(from: text) else {
                return .failed("Tailscale auth key import file is invalid")
            }
            try store.save(Data(authKey.utf8), account: TailscaleConfig.authKeyVaultAccount)
            try FileManager.default.removeItem(at: fileURL)
            return .imported
        } catch {
            return .failed("Tailscale auth key import failed")
        }
    }
}

// MARK: - In-Process SwiftNIO 127.0.0.1 Loopback TCP Forwarder

/// Strict `127.0.0.1:0` loopback TCP forwarder bridging Citadel SSH connections bidirectionally
/// into an arbitrary `TailscaleStreamDialer`.
/// SSH remains end-to-end encrypted and host-key-verified through the bridge.
final class TailscaleLoopbackForwarder: @unchecked Sendable {
    private enum OutboundChunk: Sendable {
        case bytes(Data)
        case halfClose
    }

    private final class RelayEntry {
        let channel: Channel
        var stream: TailscaleStream?
        var dialTask: Task<Void, Never>?
        var readTask: Task<Void, Never>?
        var writeTask: Task<Void, Never>?
        var outbound: AsyncStream<OutboundChunk>.Continuation?

        init(channel: Channel) {
            self.channel = channel
        }
    }

    private final class InboundHandler: ChannelInboundHandler, @unchecked Sendable {
        typealias InboundIn = ByteBuffer
        private let continuation: AsyncStream<OutboundChunk>.Continuation
        private let onActive: (Channel) -> Void
        private let onInactive: () -> Void

        init(
            continuation: AsyncStream<OutboundChunk>.Continuation,
            onActive: @escaping (Channel) -> Void,
            onInactive: @escaping () -> Void
        ) {
            self.continuation = continuation
            self.onActive = onActive
            self.onInactive = onInactive
        }

        func channelActive(context: ChannelHandlerContext) {
            onActive(context.channel)
            context.fireChannelActive()
        }

        func channelRead(context: ChannelHandlerContext, data: NIOAny) {
            let buffer = unwrapInboundIn(data)
            let bytes = Data(buffer.readableBytesView)
            if !bytes.isEmpty {
                continuation.yield(.bytes(bytes))
            }
        }

        func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
            if event as? ChannelEvent == .inputClosed {
                continuation.yield(.halfClose)
            } else {
                context.fireUserInboundEventTriggered(event)
            }
        }

        func channelInactive(context: ChannelHandlerContext) {
            continuation.finish()
            onInactive()
            context.fireChannelInactive()
        }

        func errorCaught(context: ChannelHandlerContext, error: Error) {
            continuation.finish()
            context.close(promise: nil)
        }
    }

    let localHost = "127.0.0.1"
    let targetHost: String
    let targetPort: Int
    let singleUse: Bool

    private let dialer: TailscaleStreamDialer
    private let group: EventLoopGroup
    private let lock = NSLock()
    private var listener: Channel?
    private var entries: [ObjectIdentifier: RelayEntry] = [:]
    private var acceptedCount = 0
    private var closed = false
    private(set) var localPort: Int = 0

    init(
        targetHost: String,
        targetPort: Int,
        dialer: TailscaleStreamDialer,
        singleUse: Bool = true,
        group: EventLoopGroup = MultiThreadedEventLoopGroup.singleton
    ) {
        self.targetHost = targetHost
        self.targetPort = targetPort
        self.dialer = dialer
        self.singleUse = singleUse
        self.group = group
    }

    var isClosed: Bool {
        lock.withLock { closed }
    }

    var activeConnectionCount: Int {
        lock.withLock { entries.count }
    }

    func start() async throws -> Int {
        guard (1...65535).contains(targetPort) else {
            throw TailscaleBridgeError.invalidPort
        }
        guard !isClosed else {
            throw TailscaleBridgeError.closed
        }

        let bootstrap = ServerBootstrap(group: group)
            .serverChannelOption(ChannelOptions.backlog, value: 16)
            .serverChannelOption(ChannelOptions.socketOption(.so_reuseaddr), value: 1)
            .childChannelOption(ChannelOptions.autoRead, value: false)
            .childChannelOption(ChannelOptions.allowRemoteHalfClosure, value: true)
            .childChannelInitializer { [weak self] localChannel in
                guard let self else { return localChannel.close() }
                return self.accept(localChannel: localChannel)
            }

        let boundListener = try await bootstrap.bind(host: localHost, port: 0).get()
        guard let port = boundListener.localAddress?.port, port > 0 else {
            try? await boundListener.close()
            throw TailscaleBridgeError.failedToStart("Could not bind ephemeral 127.0.0.1 loopback port")
        }

        let shouldImmediatelyClose: Bool = lock.withLock {
            if closed {
                return true
            }
            listener = boundListener
            localPort = port
            return false
        }
        if shouldImmediatelyClose {
            try? await boundListener.close()
            throw TailscaleBridgeError.closed
        }
        return port
    }

    private func accept(localChannel: Channel) -> EventLoopFuture<Void> {
        let key = ObjectIdentifier(localChannel)
        let entry = RelayEntry(channel: localChannel)
        let (outboundStream, outboundCont) = AsyncStream<OutboundChunk>.makeStream()
        entry.outbound = outboundCont

        let listenerToClose: Channel?
        let rejected: Bool

        (rejected, listenerToClose) = lock.withLock {
            if closed || (singleUse && acceptedCount >= 1) {
                return (true, nil)
            }
            acceptedCount += 1
            entries[key] = entry
            let closeListener = singleUse ? listener : nil
            if singleUse { listener = nil }
            return (false, closeListener)
        }

        if rejected {
            outboundCont.finish()
            return localChannel.close()
        }

        localChannel.closeFuture.whenComplete { [weak self] _ in
            self?.cleanupEntry(key: key)
        }

        let handler = InboundHandler(
            continuation: outboundCont,
            onActive: { [weak self] channel in
                // Close the single-use listening socket only after the accepted child channel
                // has completed ServerBootstrap registration and activation.
                listenerToClose?.close(promise: nil)
                self?.startBridge(for: key, entry: entry, localChannel: channel, outboundStream: outboundStream, outboundCont: outboundCont)
            },
            onInactive: { [weak self] in
                self?.cleanupEntry(key: key)
            }
        )
        return localChannel.pipeline.addHandler(handler)
    }

    private func startBridge(
        for key: ObjectIdentifier,
        entry: RelayEntry,
        localChannel: Channel,
        outboundStream: AsyncStream<OutboundChunk>,
        outboundCont: AsyncStream<OutboundChunk>.Continuation
    ) {
        let targetHost = self.targetHost
        let targetPort = self.targetPort
        let dialer = self.dialer

        let dialTask = Task { [weak self] in
            guard let self else {
                outboundCont.finish()
                try? await localChannel.close()
                return
            }
            do {
                let stream = try await dialer.dial(host: targetHost, port: targetPort)
                let stillOpen: Bool = self.lock.withLock {
                    guard !self.closed, self.entries[key] != nil else { return false }
                    entry.stream = stream
                    return true
                }
                guard stillOpen else {
                    await stream.close()
                    outboundCont.finish()
                    try? await localChannel.close()
                    return
                }

                let writeTask = Task {
                    for await chunk in outboundStream {
                        do {
                            switch chunk {
                            case let .bytes(data):
                                try await stream.write(data)
                            case .halfClose:
                                await stream.closeWrite()
                            }
                        } catch {
                            break
                        }
                    }
                    await stream.close()
                    try? await localChannel.close()
                }

                let readTask = Task {
                    defer {
                        outboundCont.finish()
                        Task { await stream.close() }
                    }
                    while !Task.isCancelled {
                        do {
                            let data = try await stream.read(maxBytes: 32_768)
                            if data.isEmpty {
                                try? await localChannel.close(mode: .output)
                                break
                            }
                            var buffer = localChannel.allocator.buffer(capacity: data.count)
                            buffer.writeBytes(data)
                            try await localChannel.writeAndFlush(buffer)
                        } catch {
                            try? await localChannel.close()
                            break
                        }
                    }
                }

                self.lock.withLock {
                    entry.writeTask = writeTask
                    entry.readTask = readTask
                }

                try await localChannel.eventLoop.flatSubmit {
                    guard !self.isClosed else { return localChannel.close() }
                    return localChannel.setOption(ChannelOptions.autoRead, value: true)
                }.get()
            } catch {
                self.cleanupEntry(key: key)
                try? await localChannel.close()
            }
        }

        lock.withLock {
            entry.dialTask = dialTask
        }
    }

    private func cleanupEntry(key: ObjectIdentifier) {
        let removed: RelayEntry? = lock.withLock {
            entries.removeValue(forKey: key)
        }
        guard let removed else { return }
        removed.outbound?.finish()
        removed.dialTask?.cancel()
        removed.readTask?.cancel()
        removed.writeTask?.cancel()
        if let stream = removed.stream {
            Task { await stream.close() }
        }
    }

    func close() async {
        let (listenerCopy, entriesCopy): (Channel?, [RelayEntry]) = lock.withLock {
            closed = true
            let snapListener = listener
            let snapEntries = Array(entries.values)
            listener = nil
            entries.removeAll()
            return (snapListener, snapEntries)
        }

        if let listenerCopy {
            try? await listenerCopy.close()
        }
        for entry in entriesCopy {
            entry.outbound?.finish()
            entry.dialTask?.cancel()
            entry.readTask?.cancel()
            entry.writeTask?.cancel()
            if let stream = entry.stream {
                await stream.close()
            }
            try? await entry.channel.close()
        }
    }
}

// MARK: - Optional C ABI Implementation (`#if OPAD_TSNET`)

#if OPAD_TSNET
/// POSIX file-descriptor stream wrapping a `tailscale_conn` returned by `tailscale_dial`.
private final class POSIXTailscaleStream: TailscaleStream, @unchecked Sendable {
    private let queue = DispatchQueue(label: "org.omarchypad.tsnet.stream", attributes: .concurrent)
    private let lock = NSLock()
    private var fd: Int32
    private var closed = false

    init(fd: Int32) {
        self.fd = fd
    }

    deinit {
        let remaining: Int32? = lock.withLock {
            guard !closed, fd >= 0 else { return nil }
            closed = true
            let value = fd
            fd = -1
            return value
        }
        if let remaining {
            Darwin.close(remaining)
        }
    }

    func read(maxBytes: Int) async throws -> Data {
        let descriptor: Int32 = lock.withLock { closed ? -1 : fd }
        guard descriptor >= 0 else { return Data() }
        let limit = max(1, maxBytes)
        return try await withCheckedThrowingContinuation { continuation in
            queue.async {
                var buffer = [UInt8](repeating: 0, count: limit)
                while true {
                    let count = Darwin.read(descriptor, &buffer, limit)
                    if count > 0 {
                        continuation.resume(returning: Data(buffer.prefix(count)))
                        return
                    }
                    if count == 0 {
                        continuation.resume(returning: Data())
                        return
                    }
                    let code = errno
                    if code == EINTR { continue }
                    if code == EBADF {
                        continuation.resume(returning: Data())
                        return
                    }
                    continuation.resume(throwing: NSError(domain: NSPOSIXErrorDomain, code: Int(code)))
                    return
                }
            }
        }
    }

    func write(_ data: Data) async throws {
        guard !data.isEmpty else { return }
        let descriptor: Int32 = lock.withLock { closed ? -1 : fd }
        guard descriptor >= 0 else { throw TailscaleBridgeError.closed }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async {
                data.withUnsafeBytes { raw in
                    guard let base = raw.baseAddress else {
                        continuation.resume()
                        return
                    }
                    var sent = 0
                    while sent < data.count {
                        let written = Darwin.write(descriptor, base.advanced(by: sent), data.count - sent)
                        if written > 0 {
                            sent += written
                            continue
                        }
                        let code = errno
                        if code == EINTR { continue }
                        continuation.resume(throwing: NSError(domain: NSPOSIXErrorDomain, code: Int(code)))
                        return
                    }
                    continuation.resume()
                }
            }
        }
    }

    func closeWrite() async {
        let descriptor: Int32 = lock.withLock { closed ? -1 : fd }
        if descriptor >= 0 {
            _ = Darwin.shutdown(descriptor, SHUT_WR)
        }
    }

    func close() async {
        let toClose: Int32? = lock.withLock {
            guard !closed, fd >= 0 else { return nil }
            closed = true
            let value = fd
            fd = -1
            return value
        }
        if let toClose {
            _ = Darwin.shutdown(toClose, SHUT_RDWR)
            Darwin.close(toClose)
        }
    }
}

/// Real `tailscale/libtailscale` (`tsnet`) C ABI dialer compiled only when `OPAD_TSNET` is enabled.
final class LibTailscaleDialer: TailscaleStreamDialer, @unchecked Sendable {
    private let queue = DispatchQueue(label: "org.omarchypad.tsnet.control", qos: .userInitiated)
    private let lock = NSLock()
    private var handle: tailscale?
    private var statusPollTask: Task<Void, Never>?

    func start(
        options: TailscaleRuntimeOptions,
        onStatus: @escaping @Sendable (TailscaleBackendEvent) -> Void
    ) async throws {
        if options.disableTelemetry {
            setenv("TS_NO_LOGS_NO_SUPPORT", "true", 1)
        }

        let sd: tailscale = try await withCheckedThrowingContinuation { continuation in
            queue.async {
                let server = tailscale_new()
                guard server >= 0 else {
                    continuation.resume(throwing: TailscaleBridgeError.failedToStart("tailscale_new failed"))
                    return
                }
                func check(_ rc: Int32, step: String) throws {
                    guard rc == 0 else {
                        let msg = Self.lastError(server) ?? "\(step) failed (\(rc))"
                        _ = tailscale_close(server)
                        throw TailscaleBridgeError.failedToStart(msg)
                    }
                }
                do {
                    try check(tailscale_set_logfd(server, -1), step: "tailscale_set_logfd")
                    try check(tailscale_set_dir(server, options.stateDirectory.path), step: "tailscale_set_dir")
                    try check(tailscale_set_hostname(server, options.hostname), step: "tailscale_set_hostname")
                    if let authKey = options.authKey, !authKey.isEmpty {
                        try check(tailscale_set_authkey(server, authKey), step: "tailscale_set_authkey")
                    }
                    if let controlURL = options.controlURL {
                        try check(tailscale_set_control_url(server, controlURL.absoluteString), step: "tailscale_set_control_url")
                    }
                    try check(tailscale_set_ephemeral(server, options.ephemeral ? 1 : 0), step: "tailscale_set_ephemeral")
                    try check(tailscale_start(server), step: "tailscale_start")
                    continuation.resume(returning: server)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }

        let controlURL = options.controlURL
        let pollTask = Task.detached(priority: .utility) { [weak self] in
            var lastState: TailscaleMeshState?
            while !Task.isCancelled {
                guard let self, let current = self.currentHandle(), current == sd else { return }
                if let snapshot = Self.fetchStatus(sd) {
                    let next = snapshot.meshState(controlURL: controlURL)
                    if next != lastState {
                        lastState = next
                        let url: URL? = if case let .needsLogin(login) = next { login } else { nil }
                        onStatus(TailscaleBackendEvent(state: next, loginURL: url))
                    }
                    if next.isConnected {
                        try? await Task.sleep(for: .seconds(5))
                        continue
                    }
                }
                try? await Task.sleep(for: .milliseconds(500))
            }
        }

        let previous: (tailscale?, Task<Void, Never>?) = lock.withLock {
            let old = (handle, statusPollTask)
            handle = sd
            statusPollTask = pollTask
            return old
        }
        previous.1?.cancel()
        if let oldHandle = previous.0 {
            _ = tailscale_close(oldHandle)
        }

        // Kick off tailscale_up asynchronously so interactive login URLs surface immediately through status polling.
        queue.async {
            let rc = tailscale_up(sd)
            if rc != 0 {
                let message = Self.lastError(sd) ?? "tailscale_up returned \(rc)"
                onStatus(TailscaleBackendEvent(state: .failed(message), loginURL: nil))
            } else if let snapshot = Self.fetchStatus(sd) {
                onStatus(TailscaleBackendEvent(state: snapshot.meshState(controlURL: controlURL), loginURL: nil))
            }
        }
    }

    func dial(host: String, port: Int) async throws -> TailscaleStream {
        guard let sd = currentHandle() else {
            throw TailscaleBridgeError.closed
        }
        let target = "\(host):\(port)"
        let connFD: tailscale_conn = try await withCheckedThrowingContinuation { continuation in
            queue.async {
                var conn: tailscale_conn = -1
                let rc = tailscale_dial(sd, "tcp", target, &conn)
                if rc == 0 && conn >= 0 {
                    continuation.resume(returning: conn)
                } else {
                    let msg = Self.lastError(sd) ?? "dial \(target) failed (\(rc))"
                    continuation.resume(throwing: TailscaleBridgeError.dialFailed(msg))
                }
            }
        }
        return POSIXTailscaleStream(fd: connFD)
    }

    func stop() async {
        let (oldHandle, oldPoll): (tailscale?, Task<Void, Never>?) = lock.withLock {
            let snap = (handle, statusPollTask)
            handle = nil
            statusPollTask = nil
            return snap
        }
        oldPoll?.cancel()
        if let oldHandle {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                queue.async {
                    _ = tailscale_close(oldHandle)
                    continuation.resume()
                }
            }
        }
    }

    private func currentHandle() -> tailscale? {
        lock.withLock { handle }
    }

    private static func fetchStatus(_ sd: tailscale) -> TailscaleStatusSnapshot? {
        var jsonPtr: UnsafeMutablePointer<CChar>?
        guard tailscale_status_json(sd, &jsonPtr) == 0, let ptr = jsonPtr else {
            return nil
        }
        defer { Darwin.free(ptr) }
        let data = Data(String(cString: ptr).utf8)
        return TailscaleBridgePolicy.parseStatusJSON(data)
    }

    private static func lastError(_ sd: tailscale) -> String? {
        var buf = [CChar](repeating: 0, count: 512)
        guard tailscale_errmsg(sd, &buf, buf.count) == 0 else { return nil }
        let text = String(cString: buf).trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }
}
#endif

// MARK: - MainActor Bridge Controller

/// Owns the embedded userspace Tailscale lifecycle, Keychain auth-key storage, Guided-Access-safe
/// in-app Web-tile sign-in flow, active `127.0.0.1` loopback forwards, and 60s background idle teardown.
@MainActor final class TailscaleBridgeController: ObservableObject {
    @Published private(set) var state: TailscaleMeshState = .disabled
    @Published private(set) var hasStoredAuthKey = false
    @Published private(set) var activeForwardCount = 0
    @Published private(set) var activeLoginURL: URL?
    @Published private(set) var loginTileID: UUID?
    @Published private(set) var lastMessage = ""

    /// Opens an interactive Tailscale/Headscale login URL inside an in-app OPad Web tile (NEVER Safari).
    var openLoginTile: ((URL) -> UUID?)?
    /// Closes the in-app login Web tile automatically once sign-in finishes.
    var closeLoginTile: ((UUID) -> Void)?
    /// Emits subtle OPad toast notices (never system alerts/sheets).
    var onStatusToast: ((String, NotificationKind) -> Void)?

    private let secretStore: TailscaleSecretStore
    private let dialerFactory: () -> TailscaleStreamDialer?
    private let hasInjectedDialer: Bool
    private var dialer: TailscaleStreamDialer?
    private var activeForwards: [ObjectIdentifier: TailscaleLoopbackForwarder] = [:]
    private var appSupportDirectory: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    private var lastConfig: Config = Config()
    private var backgroundedAt: Date?
    private var idleStopTask: Task<Void, Never>?
    private var wasActiveBeforeBackground = false
    private var startTask: Task<Void, Error>?
    private var loginWaiters: [UUID: CheckedContinuation<Void, Error>] = [:]
    private let idleTimeoutSeconds: TimeInterval

    init(
        secretStore: TailscaleSecretStore = VaultTailscaleSecretStore(),
        dialerFactory: (() -> TailscaleStreamDialer?)? = nil,
        idleTimeoutSeconds: TimeInterval = TailscaleBuildSupport.backgroundIdleTimeoutSeconds,
        observeAppLifecycle: Bool = true
    ) {
        self.secretStore = secretStore
        self.idleTimeoutSeconds = idleTimeoutSeconds
        if let dialerFactory {
            self.dialerFactory = dialerFactory
            self.hasInjectedDialer = true
        } else {
            self.hasInjectedDialer = false
            self.dialerFactory = {
                #if OPAD_TSNET
                return LibTailscaleDialer()
                #else
                return nil
                #endif
            }
        }
        self.hasStoredAuthKey = secretStore.read(account: TailscaleConfig.authKeyVaultAccount) != nil

        if observeAppLifecycle {
            let center = NotificationCenter.default
            center.addObserver(self, selector: #selector(handleDidEnterBackground), name: UIApplication.didEnterBackgroundNotification, object: nil)
            center.addObserver(self, selector: #selector(handleWillEnterForeground), name: UIApplication.willEnterForegroundNotification, object: nil)
        }
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
        idleStopTask?.cancel()
        startTask?.cancel()
    }

    var isBackendAvailable: Bool {
        dialer != nil || hasInjectedDialer || TailscaleBuildSupport.isCompiledIn
    }

    var shouldShowWaybarIndicator: Bool {
        state.pillTone != nil
    }

    /// Configures storage directories, imports `Documents/tailscale-authkey.import` into Keychain
    /// (deleting the file immediately), and updates initial mesh state.
    @discardableResult
    func configure(documents: URL, appSupport: URL, config: Config) -> TailscaleAuthKeyImportResult {
        appSupportDirectory = appSupport
        lastConfig = config

        let importResult = TailscaleAuthKeyImporter.consumeImportFile(
            in: documents,
            config: config.effectiveTailscale,
            store: secretStore
        )
        refreshAuthKeyPresence()

        switch importResult {
        case .imported:
            lastMessage = "Tailscale auth key imported to Keychain"
        case let .failed(reason):
            lastMessage = reason
        case .notPresent:
            break
        }

        let tsConfig = config.effectiveTailscale
        if TailscaleBridgePolicy.shouldAutoStart(config: config) {
            if !isBackendAvailable {
                state = .unavailable
            } else if state == .disabled || state == .unavailable {
                state = .idle
                if tsConfig?.effectiveEnabled == true {
                    Task { [weak self] in
                        try? await self?.ensureStarted(config: config)
                    }
                }
            }
        } else {
            state = .disabled
        }
        return importResult
    }

    func refreshAuthKeyPresence() {
        hasStoredAuthKey = secretStore.read(account: TailscaleConfig.authKeyVaultAccount) != nil
    }

    func saveAuthKey(_ raw: String) throws {
        guard let cleaned = TailscaleConfig.extractAuthKey(from: raw) else {
            throw TailscaleBridgeError.invalidAuthKey
        }
        try secretStore.save(Data(cleaned.utf8), account: TailscaleConfig.authKeyVaultAccount)
        hasStoredAuthKey = true
        lastMessage = "Auth key saved in Keychain"
    }

    func clearAuthKey() throws {
        try secretStore.delete(account: TailscaleConfig.authKeyVaultAccount)
        hasStoredAuthKey = false
        lastMessage = "Auth key removed"
    }

    func routingDecision(for host: Host, config: Config) -> TailscaleRoutingDecision {
        TailscaleBridgePolicy.decide(
            host: host,
            config: config.effectiveTailscale,
            compiledIn: isBackendAvailable
        )
    }

    /// Starts the embedded userspace Tailscale node if needed.
    func ensureStarted(config: Config) async throws {
        lastConfig = config
        if state.isConnected, dialer != nil {
            return
        }
        if let existing = startTask {
            try await existing.value
            return
        }

        let activeDialer: TailscaleStreamDialer
        if let existingDialer = dialer {
            activeDialer = existingDialer
        } else if let created = dialerFactory() {
            dialer = created
            activeDialer = created
        } else {
            state = .unavailable
            throw TailscaleBridgeError.notBuilt
        }

        let tsConfig = config.effectiveTailscale ?? TailscaleConfig(enabled: true)
        try tsConfig.validate()
        let stateDir = try prepareStateDirectory(named: tsConfig.effectiveStateDirName)
        let controlURL = try TailscaleConfig.validatedControlURL(tsConfig.controlURL)
        let authKey = secretStore
            .read(account: TailscaleConfig.authKeyVaultAccount)
            .flatMap { String(data: $0, encoding: .utf8) }
            .flatMap(TailscaleConfig.extractAuthKey)

        let options = TailscaleRuntimeOptions(
            hostname: tsConfig.effectiveHostname,
            stateDirectory: stateDir,
            authKey: authKey,
            controlURL: controlURL,
            ephemeral: tsConfig.effectiveEphemeral,
            disableTelemetry: true
        )

        state = .starting
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await activeDialer.start(options: options) { [weak self] event in
                    Task { @MainActor [weak self] in
                        self?.applyBackendEvent(event)
                    }
                }
            } catch {
                self.state = .failed(error.localizedDescription)
                self.failLoginWaiters(with: error)
                throw error
            }
        }
        startTask = task
        defer { startTask = nil }
        try await task.value
    }

    /// Opens an ephemeral `127.0.0.1` loopback TCP forwarder for an SSH host routed via embedded Tailscale.
    func openForward(
        for host: Host,
        config: Config,
        singleUse: Bool = true
    ) async throws -> TailscaleLoopbackForwarder {
        switch routingDecision(for: host, config: config) {
        case .direct:
            throw TailscaleBridgeError.dialFailed("Host is not configured for Tailscale")
        case .blockedUnavailable:
            state = .unavailable
            throw TailscaleBridgeError.notBuilt
        case let .viaTailscale(targetHost, targetPort):
            try await ensureStarted(config: config)
            if case .needsLogin = state {
                try await waitForInteractiveLogin()
            }
            guard let activeDialer = dialer else {
                throw TailscaleBridgeError.notBuilt
            }
            let forwarder = TailscaleLoopbackForwarder(
                targetHost: targetHost,
                targetPort: targetPort,
                dialer: activeDialer,
                singleUse: singleUse
            )
            _ = try await forwarder.start()
            activeForwards[ObjectIdentifier(forwarder)] = forwarder
            activeForwardCount = activeForwards.count
            idleStopTask?.cancel()
            idleStopTask = nil
            return forwarder
        }
    }

    func releaseForward(_ forwarder: TailscaleLoopbackForwarder) async {
        activeForwards.removeValue(forKey: ObjectIdentifier(forwarder))
        activeForwardCount = activeForwards.count
        await forwarder.close()
        if backgroundedAt != nil && activeForwardCount == 0 {
            scheduleBackgroundIdleStop()
        }
    }

    /// Re-opens the in-app Web tile for a pending interactive login URL (never Safari).
    @discardableResult
    func reopenLoginTileIfNeeded() -> UUID? {
        guard let url = activeLoginURL else { return nil }
        return presentInAppLoginTile(for: url)
    }

    /// Processes a backend status transition, intercepting interactive login URLs into an in-app OPad Web tile
    /// and auto-closing that Web tile once authenticated.
    func applyBackendEvent(_ event: TailscaleBackendEvent) {
        let previousState = state
        let controlURL = try? TailscaleConfig.validatedControlURL(lastConfig.effectiveTailscale?.controlURL)

        switch event.state {
        case let .needsLogin(url):
            guard TailscaleBridgePolicy.isTailscaleLoginURL(url, controlURL: controlURL) else {
                state = .failed("Rejected untrusted Tailscale login URL")
                failLoginWaiters(with: TailscaleBridgeError.failedToStart("Untrusted login URL"))
                return
            }
            state = .needsLogin(url)
            if activeLoginURL != url || loginTileID == nil {
                activeLoginURL = url
                _ = presentInAppLoginTile(for: url)
                onStatusToast?("Tailscale sign-in opened in tile", .info)
            }
        case let .connected(addresses, tailnetName):
            state = .connected(addresses: addresses, tailnetName: tailnetName)
            dismissLoginTile()
            succeedLoginWaiters()
            if !previousState.isConnected {
                onStatusToast?("Tailscale connected", .confirmation)
            }
        case let .failed(reason):
            state = .failed(reason)
            dismissLoginTile()
            failLoginWaiters(with: TailscaleBridgeError.failedToStart(reason))
            onStatusToast?("Tailscale: \(reason)", .error)
        case .starting:
            state = .starting
        case .idle:
            state = .idle
        case .disabled:
            state = .disabled
            dismissLoginTile()
        case .unavailable:
            state = .unavailable
            dismissLoginTile()
        }
    }

    func disconnect() async {
        idleStopTask?.cancel()
        idleStopTask = nil
        startTask?.cancel()
        startTask = nil
        dismissLoginTile()
        failLoginWaiters(with: TailscaleBridgeError.closed)

        let forwards = Array(activeForwards.values)
        activeForwards.removeAll()
        activeForwardCount = 0
        for forward in forwards {
            await forward.close()
        }

        if let existing = dialer {
            dialer = nil
            await existing.stop()
        }
        if backgroundedAt == nil {
            wasActiveBeforeBackground = false
        }
        state = TailscaleBridgePolicy.shouldAutoStart(config: lastConfig) && isBackendAvailable ? .idle : .disabled
    }

    // MARK: - Background / Foreground Lifecycle

    @objc func handleDidEnterBackground() {
        backgroundedAt = Date()
        if state.isConnected || state == .starting {
            wasActiveBeforeBackground = true
        }
        if activeForwardCount == 0 {
            scheduleBackgroundIdleStop()
        }
    }

    @objc func handleWillEnterForeground() {
        backgroundedAt = nil
        idleStopTask?.cancel()
        idleStopTask = nil
        let shouldReconnect = wasActiveBeforeBackground
        wasActiveBeforeBackground = false
        if shouldReconnect,
           dialer == nil,
           TailscaleBridgePolicy.shouldAutoStart(config: lastConfig),
           isBackendAvailable {
            Task { [weak self] in
                guard let self else { return }
                try? await self.ensureStarted(config: self.lastConfig)
            }
        }
    }

    private func scheduleBackgroundIdleStop() {
        idleStopTask?.cancel()
        let timeout = idleTimeoutSeconds
        idleStopTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: .seconds(timeout))
            } catch {
                return
            }
            guard let self else { return }
            if TailscaleBridgePolicy.shouldStopForBackgroundIdle(
                activeForwardCount: self.activeForwardCount,
                backgroundedAt: self.backgroundedAt,
                now: Date(),
                timeoutSeconds: timeout
            ) {
                await self.disconnect()
            }
        }
    }

    // MARK: - Helpers

    @discardableResult
    private func presentInAppLoginTile(for url: URL) -> UUID? {
        // Strict Guided Access guarantee: ALWAYS open inside an OPad Web tile, NEVER Safari.
        let id = openLoginTile?(url)
        loginTileID = id
        return id
    }

    private func dismissLoginTile() {
        activeLoginURL = nil
        if let id = loginTileID {
            loginTileID = nil
            closeLoginTile?(id)
        }
    }

    private func waitForInteractiveLogin() async throws {
        if state.isConnected { return }
        let waiterID = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                if state.isConnected {
                    continuation.resume()
                    return
                }
                loginWaiters[waiterID] = continuation
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                if let cont = self?.loginWaiters.removeValue(forKey: waiterID) {
                    cont.resume(throwing: CancellationError())
                }
            }
        }
    }

    private func succeedLoginWaiters() {
        let waiters = Array(loginWaiters.values)
        loginWaiters.removeAll()
        for waiter in waiters {
            waiter.resume()
        }
    }

    private func failLoginWaiters(with error: Error) {
        let waiters = Array(loginWaiters.values)
        loginWaiters.removeAll()
        for waiter in waiters {
            waiter.resume(throwing: error)
        }
    }

    /// Creates and marks the `tsnet` state directory excluded from iCloud/iTunes backup (Section 17.1).
    func prepareStateDirectory(named subdir: String) throws -> URL {
        let safe = try TailscaleConfig.validatedStateDirName(subdir)
        var dir = appSupportDirectory.appendingPathComponent(safe, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? dir.setResourceValues(values)
        return dir
    }
}
