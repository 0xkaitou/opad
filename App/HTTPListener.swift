import Foundation
import Network

/// Small NWListener wrapper: parses one HTTP request per connection and answers with `handler`.
/// Used by the presence and control endpoints.
@MainActor final class HTTPListener {
    typealias Handler = @Sendable (HTTPRequest) async -> HTTPResponse
    private var listener: NWListener?
    private let queue: DispatchQueue
    private(set) var isReady = false
    private(set) var lastError: String?
    var label: String
    init(label: String) { self.label = label; queue = DispatchQueue(label: "opad." + label) }

    func start(port: UInt16, handler: @escaping Handler) {
        stop()
        do {
            let l = try NWListener(using: .tcp, on: NWEndpoint.Port(rawValue: port)!)
            let name = label
            l.stateUpdateHandler = { [weak self] state in
                Task { @MainActor in
                    switch state {
                    case .ready: self?.isReady = true; self?.lastError = nil; ServiceLog.write("\(name) ready port=\(port)")
                    case .failed(let e): self?.isReady = false; self?.lastError = e.localizedDescription; ServiceLog.write("\(name) failed \(e)")
                    default: break
                    }
                }
            }
            let queue = self.queue
            l.newConnectionHandler = { c in Self.serve(c, queue: queue, handler: handler) }
            l.start(queue: queue)
            listener = l
        } catch { lastError = error.localizedDescription }
    }

    func stop() { listener?.cancel(); listener = nil; isReady = false }

    nonisolated private static func serve(_ c: NWConnection, queue: DispatchQueue, handler: @escaping Handler) {
        c.start(queue: queue)
        var buffer = Data()
        func finish(_ r: HTTPResponse, head: Bool) {
            c.send(content: r.serialized(head: head), contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in c.cancel() })
        }
        func read() {
            c.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { data, _, done, error in
                if let data { buffer.append(data) }
                switch HTTPRequest.parse(buffer) {
                case .invalid: finish(.json(400, ["error": "bad request"]), head: false)
                case .request(var req, _):
                    req.peer = ControlPeer.address(of: c.endpoint)
                    Task { finish(await handler(req), head: req.method == "HEAD") }
                case .need: if done || error != nil { c.cancel() } else { read() }
                }
            }
        }
        read()
    }
}

extension ControlPeer {
    /// The connection's remote IP as text (`127.0.0.1`, `::1`, `::ffff:100.64.0.1`), scope id dropped.
    nonisolated static func address(of endpoint: NWEndpoint) -> String? {
        guard case let .hostPort(host, _) = endpoint else { return nil }
        let raw: String
        switch host {
        case .ipv4(let a): raw = "\(a)"
        case .ipv6(let a): raw = "\(a)"
        case .name(let n, _): raw = n
        @unknown default: return nil
        }
        return raw.split(separator: "%", maxSplits: 1).first.map(String.init)
    }
}
