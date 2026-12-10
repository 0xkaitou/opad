import CryptoKit
import Foundation
import Network
import NIOSSH

/// Ephemeral HTTP pairing listener (`:8492`, automatic ephemeral port fallback) active ONLY while the Setup TUI
/// pairing flow is open. Shuts down immediately on confirm, cancel (`Esc`), TUI exit, or 5-minute timeout.
@MainActor final class AgentPairingServer {
    private let privateKey: Curve25519.Signing.PrivateKey
    let openSSHPublicKey: String
    private(set) var session: AgentPairing.Session
    private var listener: NWListener?
    private let queue = DispatchQueue(label: "opad.agent-pairing")
    private var timeoutTask: Task<Void, Never>?
    private var stopped = false

    var onPortReady: ((UInt16) -> Void)?
    var onRequest: ((AgentPairing.ResolvedHost) -> Void)?
    var onTimeout: (() -> Void)?

    init(
        preferredPort: UInt16 = AgentPairing.defaultPort,
        addresses: AgentPairing.LocalAddresses = AgentPairing.detectLocalAddresses()
    ) {
        let key = Curve25519.Signing.PrivateKey()
        self.privateKey = key
        let baseKey = String(openSSHPublicKey: NIOSSHPrivateKey(ed25519Key: key).publicKey)
        self.openSSHPublicKey = baseKey + " opad"
        self.session = AgentPairing.Session(
            code: AgentPairing.generateCode(),
            listenPort: preferredPort,
            localAddresses: addresses
        )
    }

    /// Starts listening on `session.listenPort` (default 8492), falling back to an OS-assigned ephemeral port if busy.
    func start() {
        stop()
        stopped = false
        startListener(port: session.listenPort, allowFallback: true)
        timeoutTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(AgentPairing.timeoutSeconds))
            guard let self, !Task.isCancelled, !self.stopped else { return }
            self.stop()
            self.onTimeout?()
        }
    }

    func stop() {
        stopped = true
        timeoutTask?.cancel()
        timeoutTask = nil
        listener?.stateUpdateHandler = nil
        listener?.newConnectionHandler = nil
        listener?.cancel()
        listener = nil
    }

    /// Stores the generated Ed25519 private key in Keychain under `"key/<host.id>"` so Citadel SSH connects passwordless.
    func storeKey(for host: Host) throws {
        try Vault.save(privateKey.rawRepresentation, "key/" + host.id)
    }

    deinit {
        timeoutTask?.cancel()
        listener?.cancel()
    }

    private func startListener(port: UInt16, allowFallback: Bool) {
        do {
            let nwPort: NWEndpoint.Port? = port == 0 ? .any : NWEndpoint.Port(rawValue: port)
            let nwListener = try nwPort.map { try NWListener(using: .tcp, on: $0) } ?? NWListener(using: .tcp)
            let pubKey = openSSHPublicKey
            nwListener.stateUpdateHandler = { [weak self] state in
                Task { @MainActor [weak self] in
                    guard let self, !self.stopped, self.listener === nwListener else { return }
                    switch state {
                    case .ready:
                        if let boundPort = nwListener.port?.rawValue, boundPort > 0 {
                            self.session.listenPort = boundPort
                            self.onPortReady?(boundPort)
                        }
                    case .failed:
                        if allowFallback && port != 0 {
                            nwListener.cancel()
                            self.listener = nil
                            self.startListener(port: 0, allowFallback: false)
                        }
                    default:
                        break
                    }
                }
            }
            let sessionSnapshot = { [weak self] () async -> AgentPairing.Session? in
                await MainActor.run { self?.session }
            }
            let deliver: @Sendable (AgentPairing.ResolvedHost) -> Void = { [weak self] resolved in
                Task { @MainActor [weak self] in
                    guard let self, !self.stopped else { return }
                    self.onRequest?(resolved)
                }
            }
            let q = queue
            nwListener.newConnectionHandler = { connection in
                Self.serve(connection, queue: q) { request in
                    guard let activeSession = await sessionSnapshot() else {
                        return .json(503, ["ok": false, "error": "pairing session closed"])
                    }
                    return AgentPairing.handleHTTP(request, session: activeSession, publicKey: pubKey, onResolved: deliver)
                }
            }
            nwListener.start(queue: queue)
            listener = nwListener
        } catch {
            if allowFallback && port != 0 {
                startListener(port: 0, allowFallback: false)
            }
        }
    }

    nonisolated private static func serve(
        _ connection: NWConnection,
        queue: DispatchQueue,
        handler: @escaping @Sendable (HTTPRequest) async -> HTTPResponse
    ) {
        connection.start(queue: queue)
        var buffer = Data()
        func finish(_ response: HTTPResponse, head: Bool) {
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
                    finish(.json(400, ["ok": false, "error": "bad request"]), head: false)
                case .request(var req, _):
                    req.peer = ControlPeer.address(of: connection.endpoint)
                    Task { finish(await handler(req), head: req.method == "HEAD") }
                case .need:
                    if done || error != nil { connection.cancel() } else { read() }
                }
            }
        }
        read()
    }
}
