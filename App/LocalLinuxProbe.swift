import Foundation
import Network

/// Parallel, zero-permission-nag loopback TCP + SSH banner prober across `127.0.0.1` ports `[2222, 8022, 2200, 22]`.
@MainActor final class LocalLinuxProber: ObservableObject {
    @Published private(set) var scanning = false
    @Published private(set) var results: [LocalLinuxProbeResult] = []

    var liveResults: [LocalLinuxProbeResult] {
        results.filter(\.reachable)
    }

    private var scanTask: Task<Void, Never>?

    func scan() {
        scanTask?.cancel()
        scanning = true
        scanTask = Task { [weak self] in
            let ports = LocalLinuxCompanion.probePorts
            let collected = await withTaskGroup(of: LocalLinuxProbeResult.self) { group in
                for port in ports {
                    group.addTask {
                        await Self.probe(port: port, timeoutMs: 250)
                    }
                }
                var list: [LocalLinuxProbeResult] = []
                for await result in group {
                    list.append(result)
                }
                return list
            }
            guard !Task.isCancelled else { return }
            let ordered = ports.compactMap { p in collected.first(where: { $0.port == p }) }
            self?.results = ordered
            self?.scanning = false
        }
    }

    func stop() {
        scanTask?.cancel()
        scanTask = nil
        scanning = false
    }

    nonisolated private static func probe(port: UInt16, timeoutMs: UInt64) async -> LocalLinuxProbeResult {
        guard let nwPort = NWEndpoint.Port(rawValue: port) else {
            return LocalLinuxCompanion.classify(port: port, reachable: false, sshBanner: nil)
        }
        return await withCheckedContinuation { continuation in
            let queue = DispatchQueue(label: "org.omarchypad.locallinux.probe.\(port)", qos: .userInitiated)
            let conn = NWConnection(host: NWEndpoint.Host("127.0.0.1"), port: nwPort, using: .tcp)
            let state = ProbeGate()

            func finish(reachable: Bool, banner: String?) {
                guard state.claim() else { return }
                conn.stateUpdateHandler = nil
                conn.cancel()
                continuation.resume(returning: LocalLinuxCompanion.classify(port: port, reachable: reachable, sshBanner: banner))
            }

            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now() + .milliseconds(Int(timeoutMs)))
            timer.setEventHandler {
                timer.cancel()
                finish(reachable: state.didConnect, banner: nil)
            }
            timer.resume()

            conn.stateUpdateHandler = { connState in
                switch connState {
                case .ready:
                    state.markConnected()
                    // Read initial SSH-2.0-... banner if server emits one within the remaining window.
                    conn.receive(minimumIncompleteLength: 1, maximumLength: 128) { data, _, _, _ in
                        timer.cancel()
                        let banner = data.flatMap { String(data: $0, encoding: .utf8) }
                        finish(reachable: true, banner: banner)
                    }
                case .failed, .cancelled:
                    timer.cancel()
                    finish(reachable: false, banner: nil)
                default:
                    break
                }
            }
            conn.start(queue: queue)
        }
    }
}

private final class ProbeGate: @unchecked Sendable {
    private let lock = NSLock()
    private var finished = false
    private var connected = false

    var didConnect: Bool {
        lock.lock()
        defer { lock.unlock() }
        return connected
    }

    func markConnected() {
        lock.lock()
        connected = true
        lock.unlock()
    }

    func claim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if finished { return false }
        finished = true
        return true
    }
}
