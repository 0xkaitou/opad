import XCTest
import NIOCore
import NIOPosix
@testable import OPad

// MARK: - Test Doubles

private final class InMemoryTailscaleSecretStore: TailscaleSecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String: Data] = [:]

    func read(account: String) -> Data? {
        lock.withLock { storage[account] }
    }

    func save(_ value: Data, account: String) throws {
        lock.withLock { storage[account] = value }
    }

    func delete(account: String) throws {
        lock.withLock { _ = storage.removeValue(forKey: account) }
    }
}

/// Real TCP-backed `TailscaleStream` that connects to a local echo server, proving the full
/// SwiftNIO `127.0.0.1` loopback forwarder bidirectional byte relay without external credentials.
private final class LoopbackTCPTestStream: TailscaleStream, @unchecked Sendable {
    private final class Collector: ChannelInboundHandler, @unchecked Sendable {
        typealias InboundIn = ByteBuffer
        let continuation: AsyncStream<Data>.Continuation

        init(continuation: AsyncStream<Data>.Continuation) {
            self.continuation = continuation
        }

        func channelRead(context: ChannelHandlerContext, data: NIOAny) {
            let buffer = unwrapInboundIn(data)
            let bytes = Data(buffer.readableBytesView)
            if !bytes.isEmpty {
                continuation.yield(bytes)
            }
        }

        func channelInactive(context: ChannelHandlerContext) {
            continuation.finish()
            context.fireChannelInactive()
        }

        func errorCaught(context: ChannelHandlerContext, error: Error) {
            continuation.finish()
            context.close(promise: nil)
        }
    }

    private let channel: Channel
    private var iterator: AsyncStream<Data>.AsyncIterator
    private let readLock = NSLock()
    private var buffered = Data()
    private(set) var didClose = false

    init(channel: Channel, inbound: AsyncStream<Data>) {
        self.channel = channel
        self.iterator = inbound.makeAsyncIterator()
    }

    static func connect(toLoopbackPort port: Int, group: EventLoopGroup) async throws -> LoopbackTCPTestStream {
        let (stream, continuation) = AsyncStream<Data>.makeStream()
        let bootstrap = ClientBootstrap(group: group)
            .channelOption(ChannelOptions.allowRemoteHalfClosure, value: true)
            .channelInitializer { channel in
                channel.pipeline.addHandler(Collector(continuation: continuation))
            }
        let channel = try await bootstrap.connect(host: "127.0.0.1", port: port).get()
        return LoopbackTCPTestStream(channel: channel, inbound: stream)
    }

    func read(maxBytes: Int) async throws -> Data {
        if let pending = popBuffered(maxBytes: maxBytes) {
            return pending
        }
        guard let next = await iterator.next() else {
            return Data()
        }
        if next.count <= maxBytes {
            return next
        }
        readLock.withLock {
            buffered.append(next.dropFirst(maxBytes))
        }
        return Data(next.prefix(maxBytes))
    }

    private func popBuffered(maxBytes: Int) -> Data? {
        readLock.withLock {
            guard !buffered.isEmpty else { return nil }
            let count = min(maxBytes, buffered.count)
            let out = Data(buffered.prefix(count))
            buffered.removeFirst(count)
            return out
        }
    }

    func write(_ data: Data) async throws {
        var buffer = channel.allocator.buffer(capacity: data.count)
        buffer.writeBytes(data)
        try await channel.writeAndFlush(buffer)
    }

    func closeWrite() async {
        try? await channel.close(mode: .output)
    }

    func close() async {
        readLock.withLock { didClose = true }
        try? await channel.close()
    }
}

private final class MockTailscaleDialer: TailscaleStreamDialer, @unchecked Sendable {
    private let lock = NSLock()
    private var statusCallback: (@Sendable (TailscaleBackendEvent) -> Void)?
    private(set) var startCount = 0
    private(set) var stopCount = 0
    private(set) var lastOptions: TailscaleRuntimeOptions?
    private(set) var dialedTargets: [String] = []
    private(set) var openedStreams: [LoopbackTCPTestStream] = []

    var backendEchoPort: Int?
    var emitOnStart: TailscaleBackendEvent? = TailscaleBackendEvent(
        state: .connected(addresses: ["100.64.0.42"], tailnetName: "example.ts.net"),
        loginURL: nil
    )

    func start(
        options: TailscaleRuntimeOptions,
        onStatus: @escaping @Sendable (TailscaleBackendEvent) -> Void
    ) async throws {
        let initial = lock.withLock { () -> TailscaleBackendEvent? in
            startCount += 1
            lastOptions = options
            statusCallback = onStatus
            return emitOnStart
        }
        if let initial {
            onStatus(initial)
        }
    }

    func emit(_ event: TailscaleBackendEvent) {
        let cb = lock.withLock { statusCallback }
        cb?(event)
    }

    func dial(host: String, port: Int) async throws -> TailscaleStream {
        let target = "\(host):\(port)"
        let echoPort: Int? = lock.withLock {
            dialedTargets.append(target)
            return backendEchoPort
        }
        guard let echoPort else {
            throw TailscaleBridgeError.dialFailed("No mock backend port configured")
        }
        let stream = try await LoopbackTCPTestStream.connect(
            toLoopbackPort: echoPort,
            group: MultiThreadedEventLoopGroup.singleton
        )
        lock.withLock { openedStreams.append(stream) }
        return stream
    }

    func stop() async {
        lock.withLock {
            stopCount += 1
            statusCallback = nil
        }
    }
}

/// Simple SwiftNIO echo server on `127.0.0.1:0` simulating a remote tailnet TCP endpoint.
private final class EchoHandler: ChannelInboundHandler, Sendable {
    typealias InboundIn = ByteBuffer
    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        context.writeAndFlush(data, promise: nil)
    }
}

private final class ClientCollectorHandler: ChannelInboundHandler, @unchecked Sendable {
    typealias InboundIn = ByteBuffer
    let continuation: AsyncStream<Data>.Continuation

    init(continuation: AsyncStream<Data>.Continuation) {
        self.continuation = continuation
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let buffer = unwrapInboundIn(data)
        continuation.yield(Data(buffer.readableBytesView))
    }

    func channelInactive(context: ChannelHandlerContext) {
        continuation.finish()
        context.fireChannelInactive()
    }
}

// MARK: - Integration Tests

@MainActor final class TailscaleBridgeIntegrationTests: XCTestCase {
    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    func testAuthKeyImportConsumesFileIntoKeychainAndDeletesPlaintext() throws {
        let docs = try temporaryDirectory()
        let appSupport = try temporaryDirectory()
        let store = InMemoryTailscaleSecretStore()
        let importURL = docs.appendingPathComponent(TailscaleConfig.defaultAuthKeyImportFilename)

        try Data("# USB-C seed\ntskey-auth-kTestSeed123456-xyz\n".utf8).write(to: importURL)
        XCTAssertTrue(FileManager.default.fileExists(atPath: importURL.path))

        let bridge = TailscaleBridgeController(secretStore: store, observeAppLifecycle: false)
        let result = bridge.configure(documents: docs, appSupport: appSupport, config: Config())

        XCTAssertEqual(result, .imported)
        XCTAssertTrue(bridge.hasStoredAuthKey)
        XCTAssertEqual(
            store.read(account: TailscaleConfig.authKeyVaultAccount).flatMap { String(data: $0, encoding: .utf8) },
            "tskey-auth-kTestSeed123456-xyz"
        )
        XCTAssertFalse(FileManager.default.fileExists(atPath: importURL.path), "Import file must be deleted after Keychain save")

        // Corrupt import file fails without overwriting stored key.
        try Data("invalid key with spaces\nsecond line\n".utf8).write(to: importURL)
        let badResult = bridge.configure(documents: docs, appSupport: appSupport, config: Config())
        if case .failed = badResult {
            // expected
        } else {
            XCTFail("Expected failed import for invalid key file, got \(badResult)")
        }
        XCTAssertEqual(
            store.read(account: TailscaleConfig.authKeyVaultAccount).flatMap { String(data: $0, encoding: .utf8) },
            "tskey-auth-kTestSeed123456-xyz"
        )
    }

    func testStateDirectoryExcludedFromBackup() throws {
        let docs = try temporaryDirectory()
        let appSupport = try temporaryDirectory()
        let store = InMemoryTailscaleSecretStore()
        let bridge = TailscaleBridgeController(secretStore: store, observeAppLifecycle: false)
        _ = bridge.configure(documents: docs, appSupport: appSupport, config: Config())

        let dir = try bridge.prepareStateDirectory(named: "tailscale-state")
        let values = try dir.resourceValues(forKeys: [.isExcludedFromBackupKey])
        XCTAssertEqual(values.isExcludedFromBackup, true)
    }

    func testLoopbackForwarderRelaysBidirectionalBytesAndTearsDownCleanly() async throws {
        let group = MultiThreadedEventLoopGroup.singleton
        let echoServer = try await ServerBootstrap(group: group)
            .serverChannelOption(ChannelOptions.socketOption(.so_reuseaddr), value: 1)
            .childChannelInitializer { channel in
                channel.pipeline.addHandler(EchoHandler())
            }
            .bind(host: "127.0.0.1", port: 0)
            .get()
        defer { Task { try? await echoServer.close() } }
        let echoPort = try XCTUnwrap(echoServer.localAddress?.port)

        let mockDialer = MockTailscaleDialer()
        mockDialer.backendEchoPort = echoPort

        let docs = try temporaryDirectory()
        let appSupport = try temporaryDirectory()
        let store = InMemoryTailscaleSecretStore()
        let bridge = TailscaleBridgeController(
            secretStore: store,
            dialerFactory: { mockDialer },
            observeAppLifecycle: false
        )
        let host = Host(name: "workstation", hostname: "workstation.example.ts.net", username: "dev", port: 2222, viaTailscale: true)
        let config = Config(hosts: [host], tailscale: TailscaleConfig(enabled: true, hostname: "ipad-test"))
        _ = bridge.configure(documents: docs, appSupport: appSupport, config: config)

        let forwarder = try await bridge.openForward(for: host, config: config, singleUse: true)
        XCTAssertEqual(forwarder.localHost, "127.0.0.1")
        XCTAssertGreaterThan(forwarder.localPort, 0)
        XCTAssertEqual(bridge.activeForwardCount, 1)
        XCTAssertEqual(mockDialer.lastOptions?.disableTelemetry, true)
        XCTAssertEqual(mockDialer.lastOptions?.hostname, "ipad-test")

        // Connect a real TCP client to 127.0.0.1:<ephemeralPort> and exchange ordered payloads.
        let (receivedStream, receivedCont) = AsyncStream<Data>.makeStream()
        let client = try await ClientBootstrap(group: group)
            .channelInitializer { channel in
                channel.pipeline.addHandler(ClientCollectorHandler(continuation: receivedCont))
            }
            .connect(host: forwarder.localHost, port: forwarder.localPort)
            .get()
        defer { Task { try? await client.close() } }

        let banner = Data("SSH-2.0-OpenSSH_9.8\r\n".utf8)
        let largePayload = Data((0..<65_536).map { UInt8($0 & 0xFF) })
        let expected = banner + largePayload

        var b1 = client.allocator.buffer(capacity: banner.count)
        b1.writeBytes(banner)
        try await client.writeAndFlush(b1)

        var b2 = client.allocator.buffer(capacity: largePayload.count)
        b2.writeBytes(largePayload)
        try await client.writeAndFlush(b2)

        var collected = Data()
        for await chunk in receivedStream {
            collected.append(chunk)
            if collected.count >= expected.count { break }
        }

        XCTAssertEqual(collected, expected, "Loopback TCP bridge must preserve exact bidirectional byte ordering")
        XCTAssertEqual(mockDialer.dialedTargets, ["workstation.example.ts.net:2222"])

        // Single-use listener must refuse subsequent connections on the ephemeral port.
        let secondPort = forwarder.localPort
        do {
            let extra = try await ClientBootstrap(group: group)
                .connectTimeout(.milliseconds(300))
                .connect(host: "127.0.0.1", port: secondPort)
                .get()
            try? await extra.close()
            XCTFail("Single-use loopback forwarder should close listener after first connection")
        } catch {
            // Expected connection refused after single-use accept.
        }

        await bridge.releaseForward(forwarder)
        XCTAssertTrue(forwarder.isClosed)
        XCTAssertEqual(forwarder.activeConnectionCount, 0)
        XCTAssertEqual(bridge.activeForwardCount, 0)
        XCTAssertEqual(mockDialer.openedStreams.first?.didClose, true)
    }

    func testInteractiveLoginOpensInAppWebTileNeverSafariAndAutoClosesOnAuth() async throws {
        let dir = try temporaryDirectory()
        let wm = WindowManager(storage: dir)
        let mockDialer = MockTailscaleDialer()
        let loginURL = URL(string: "https://login.tailscale.com/a/guided-access-safe-token")!
        mockDialer.emitOnStart = TailscaleBackendEvent(state: .needsLogin(loginURL), loginURL: loginURL)

        let store = InMemoryTailscaleSecretStore()
        let bridge = TailscaleBridgeController(
            secretStore: store,
            dialerFactory: { mockDialer },
            observeAppLifecycle: false
        )
        var openedInAppURLs: [URL] = []
        bridge.openLoginTile = { url in
            openedInAppURLs.append(url)
            return wm.open(.web, url.absoluteString, overflow: true, webApp: true)
        }
        bridge.closeLoginTile = { tileID in
            wm.closeTile(id: tileID)
        }

        let config = Config(tailscale: TailscaleConfig(enabled: true))
        _ = bridge.configure(documents: dir, appSupport: dir, config: config)
        try await bridge.ensureStarted(config: config)

        // Allow main-actor status callback to execute.
        try await Task.sleep(for: .milliseconds(50))

        XCTAssertEqual(bridge.state, .needsLogin(loginURL))
        XCTAssertEqual(openedInAppURLs, [loginURL])
        let loginTileID = try XCTUnwrap(bridge.loginTileID)
        let webTile = wm.desk.spaces.flatMap { $0.root?.tiles ?? [] }.first { $0.id == loginTileID }
        XCTAssertEqual(webTile?.kind, .web)
        XCTAssertEqual(webTile?.address, loginURL.absoluteString)
        XCTAssertEqual(webTile?.webApp, true)

        // Completing authentication updates state to .connected and closes the in-app Web tile automatically.
        mockDialer.emit(TailscaleBackendEvent(
            state: .connected(addresses: ["100.64.0.99"], tailnetName: "example.ts.net"),
            loginURL: nil
        ))
        try await Task.sleep(for: .milliseconds(50))

        XCTAssertTrue(bridge.state.isConnected)
        XCTAssertEqual(bridge.state.pillTone, .ok)
        XCTAssertNil(bridge.loginTileID)
        XCTAssertNil(bridge.activeLoginURL)
        let remainingTile = wm.desk.spaces.flatMap { $0.root?.tiles ?? [] }.first { $0.id == loginTileID }
        XCTAssertNil(remainingTile, "Login Web tile must auto-close once Tailscale authentication completes")
    }

    func testDefaultBuildWithoutTSNETRoutesNormalHostsDirectAndBlocksTailnetHostsGracefully() async throws {
        // Without OPAD_TSNET compiled in and with no injected dialer, verify default build behavior.
        guard !TailscaleBuildSupport.isCompiledIn else { return }

        let dir = try temporaryDirectory()
        let store = InMemoryTailscaleSecretStore()
        let bridge = TailscaleBridgeController(secretStore: store, observeAppLifecycle: false)
        let directHost = Host(name: "lan", hostname: "192.168.1.10", username: "dev")
        let tailnetHost = Host(name: "ts", hostname: "box.example.ts.net", username: "dev", viaTailscale: true)
        let config = Config(hosts: [directHost, tailnetHost], tailscale: TailscaleConfig(enabled: true))
        _ = bridge.configure(documents: dir, appSupport: dir, config: config)

        XCTAssertEqual(bridge.state, .unavailable)
        XCTAssertEqual(bridge.routingDecision(for: directHost, config: config), .direct)
        // Public/non-tsnet builds always fall back to direct OS sockets so the system Tailscale VPN routes 100.x/.ts.net cleanly.
        XCTAssertEqual(bridge.routingDecision(for: tailnetHost, config: config), .direct)
        XCTAssertFalse(TailscaleBuildSupport.unavailableMessage.contains("build-tsnet-xcframework.sh"))
    }

    func testBackgroundIdleTeardownAndForegroundReconnect() async throws {
        let dir = try temporaryDirectory()
        let store = InMemoryTailscaleSecretStore()
        let mockDialer = MockTailscaleDialer()
        let bridge = TailscaleBridgeController(
            secretStore: store,
            dialerFactory: { mockDialer },
            idleTimeoutSeconds: 0.15,
            observeAppLifecycle: false
        )
        let config = Config(tailscale: TailscaleConfig(enabled: true))
        _ = bridge.configure(documents: dir, appSupport: dir, config: config)
        try await bridge.ensureStarted(config: config)
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertTrue(bridge.state.isConnected)

        bridge.handleDidEnterBackground()
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(mockDialer.stopCount, 1)
        XCTAssertEqual(bridge.state, .idle)

        bridge.handleWillEnterForeground()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertGreaterThanOrEqual(mockDialer.startCount, 2)
        XCTAssertTrue(bridge.state.isConnected)
    }

    func testRepeatedBackgroundAfterIdleTeardownStillReconnectsOnForeground() async throws {
        let dir = try temporaryDirectory()
        let store = InMemoryTailscaleSecretStore()
        let mockDialer = MockTailscaleDialer()
        let bridge = TailscaleBridgeController(
            secretStore: store,
            dialerFactory: { mockDialer },
            idleTimeoutSeconds: 0.08,
            observeAppLifecycle: false
        )
        let config = Config(tailscale: TailscaleConfig(enabled: true))
        _ = bridge.configure(documents: dir, appSupport: dir, config: config)
        try await bridge.ensureStarted(config: config)
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertTrue(bridge.state.isConnected)

        bridge.handleDidEnterBackground()
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(bridge.state, .idle)

        // Second background notification (e.g. multi-scene iPadOS) after idle teardown must not clear pending reconnect.
        bridge.handleDidEnterBackground()
        XCTAssertEqual(bridge.state, .idle)

        bridge.handleWillEnterForeground()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertGreaterThanOrEqual(mockDialer.startCount, 2)
        XCTAssertTrue(bridge.state.isConnected)
    }
}
