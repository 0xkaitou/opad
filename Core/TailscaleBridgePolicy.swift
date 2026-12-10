import Foundation

/// Compile-time availability and messaging for the optional embedded userspace Tailscale (`OPAD_TSNET`) backend.
enum TailscaleBuildSupport {
    #if OPAD_TSNET
    static let isCompiledIn = true
    #else
    static let isCompiledIn = false
    #endif

    static let unavailableMessage = "Using system Tailscale VPN (embedded mesh not included in this build)"
    static let userspaceNotice = "Userspace-only: only OPad sees the tailnet; other iPad apps are unaffected."
    static let backgroundIdleTimeoutSeconds: TimeInterval = 60
}

/// Lifecycle state of the in-process userspace Tailscale node.
enum TailscaleMeshState: Equatable, Sendable {
    enum PillTone: Equatable, Sendable {
        case ok, warn, err
    }

    case disabled
    case unavailable
    case idle
    case starting
    case needsLogin(URL)
    case connected(addresses: [String], tailnetName: String?)
    case failed(String)

    var pillTone: PillTone? {
        switch self {
        case .disabled, .idle: return nil
        case .connected: return .ok
        case .starting, .needsLogin, .unavailable: return .warn
        case .failed: return .err
        }
    }

    var pillLabel: String? {
        switch self {
        case .disabled, .idle: return nil
        case .unavailable: return "ts off"
        case .starting: return "ts…"
        case .needsLogin: return "ts login"
        case .connected: return "ts"
        case .failed: return "ts err"
        }
    }

    var statusSummary: String {
        switch self {
        case .disabled:
            return "Off"
        case .unavailable:
            return TailscaleBuildSupport.unavailableMessage
        case .idle:
            return "Ready (starts on connect)"
        case .starting:
            return "Connecting to tailnet…"
        case .needsLogin:
            return "Waiting for sign-in"
        case let .connected(addresses, tailnetName):
            let ip = addresses.first ?? "connected"
            if let tailnetName, !tailnetName.isEmpty {
                return "Connected · \(tailnetName) (\(ip))"
            }
            return "Connected · \(ip)"
        case let .failed(reason):
            return reason
        }
    }

    var isConnected: Bool {
        if case .connected = self { return true }
        return false
    }

    var isWaitingForLogin: Bool {
        if case .needsLogin = self { return true }
        return false
    }
}

/// Per-host routing decision made before establishing an SSH transport.
enum TailscaleRoutingDecision: Equatable, Sendable {
    case direct
    case viaTailscale(targetHost: String, targetPort: Int)
    case blockedUnavailable(reason: String)
}

/// Parsed subset of `tailscale_status_json` (`ipnstate.Status`) returned by `libtailscale`.
struct TailscaleStatusSnapshot: Equatable, Sendable {
    var backendState: String
    var authURL: URL?
    var addresses: [String]
    var tailnetName: String?
    var health: [String]

    func meshState(controlURL: URL? = nil) -> TailscaleMeshState {
        switch backendState {
        case "Running":
            return .connected(addresses: addresses, tailnetName: tailnetName)
        case "NeedsLogin":
            if let authURL, TailscaleBridgePolicy.isTailscaleLoginURL(authURL, controlURL: controlURL) {
                return .needsLogin(authURL)
            }
            return .starting
        case "Starting", "NeedsMachineAuth":
            return .starting
        case "Stopped", "NoState":
            return .idle
        default:
            if let issue = health.first, !issue.isEmpty {
                return .failed(issue)
            }
            return .starting
        }
    }
}

/// Pure routing, login-URL interception, status decoding, and idle-timeout policy for embedded Tailscale.
enum TailscaleBridgePolicy {
    /// Determines whether an SSH host should dial directly or traverse the in-process Tailscale loopback bridge.
    /// When embedded `tsnet` is not compiled into this binary (e.g. public builds), 100.x and `.ts.net` hosts
    /// always dial directly over standard iPadOS OS sockets so the system Tailscale VPN app routes them cleanly.
    static func decide(
        host: Host,
        config: TailscaleConfig?,
        compiledIn: Bool = TailscaleBuildSupport.isCompiledIn
    ) -> TailscaleRoutingDecision {
        guard compiledIn else { return .direct }
        let port = host.port ?? 22
        let requested = shouldRouteViaTailscale(host: host, config: config)
        guard requested else { return .direct }
        return .viaTailscale(targetHost: host.hostname, targetPort: port)
    }

    /// Evaluates whether a host opts into embedded Tailscale via explicit host flag, `.ts.net` suffix, or `tailscale.hosts`.
    static func shouldRouteViaTailscale(host: Host, config: TailscaleConfig?) -> Bool {
        if host.viaTailscale == false || host.tailnet == false {
            return false
        }
        if host.viaTailscale == true || host.tailnet == true {
            return true
        }
        guard config?.effectiveEnabled == true else { return false }
        if isMagicDNSHost(host.hostname) {
            return true
        }
        if let patterns = config?.hosts, matchesConfiguredHost(host, patterns: patterns) {
            return true
        }
        return false
    }

    /// Returns true if a hostname uses Tailscale MagicDNS (`.ts.net`).
    static func isMagicDNSHost(_ raw: String) -> Bool {
        let normalized = normalizeHostname(raw)
        return normalized.hasSuffix(".ts.net") && normalized.count > ".ts.net".count
    }

    /// Matches a host against `tailscale.hosts` entries (exact alias, exact hostname, or suffix pattern like `*.ts.net` / `.internal`).
    static func matchesConfiguredHost(_ host: Host, patterns: [String]) -> Bool {
        let hostNorm = normalizeHostname(host.hostname)
        let aliasNorm = host.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        for rawPattern in patterns {
            let pattern = rawPattern.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !pattern.isEmpty else { continue }
            if pattern == hostNorm || (!aliasNorm.isEmpty && pattern == aliasNorm) {
                return true
            }
            if pattern.hasPrefix("*.") {
                let suffix = String(pattern.dropFirst(1)) // ".ts.net"
                if hostNorm.hasSuffix(suffix) && hostNorm.count > suffix.count {
                    return true
                }
            } else if pattern.hasPrefix(".") {
                if hostNorm.hasSuffix(pattern) && hostNorm.count > pattern.count {
                    return true
                }
            }
        }
        return false
    }

    /// Validates an interactive login URL emitted by `tsnet` so OPad always opens it in an in-app Web tile (never Safari).
    static func isTailscaleLoginURL(_ url: URL, controlURL: URL? = nil) -> Bool {
        guard let scheme = url.scheme?.lowercased(),
              let host = url.host?.lowercased(),
              !host.isEmpty else {
            return false
        }
        if scheme == "https" {
            if host == "login.tailscale.com" || host == "controlplane.tailscale.com" || host == "login.tailscale.io" {
                return true
            }
            if host.hasSuffix(".tailscale.com") {
                return true
            }
        }
        if let controlURL, let controlHost = controlURL.host?.lowercased(), host == controlHost {
            if scheme == "https" { return true }
            if scheme == "http" && (controlHost == "localhost" || controlHost == "127.0.0.1" || controlHost == "::1") {
                return true
            }
        }
        return false
    }

    /// Parses the JSON emitted by `tailscale_status_json` (`ipnstate.Status`).
    static func parseStatusJSON(_ data: Data) -> TailscaleStatusSnapshot? {
        struct WireTailnet: Decodable {
            var Name: String?
        }
        struct WireStatus: Decodable {
            var BackendState: String?
            var AuthURL: String?
            var TailscaleIPs: [String]?
            var CurrentTailnet: WireTailnet?
            var Health: [String]?
        }
        guard let wire = try? JSONDecoder().decode(WireStatus.self, from: data),
              let state = wire.BackendState, !state.isEmpty else {
            return nil
        }
        let parsedURL: URL? = wire.AuthURL
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .flatMap { $0.isEmpty ? nil : URL(string: $0) }
        return TailscaleStatusSnapshot(
            backendState: state,
            authURL: parsedURL,
            addresses: wire.TailscaleIPs ?? [],
            tailnetName: wire.CurrentTailnet?.Name,
            health: wire.Health ?? []
        )
    }

    /// Extracts an interactive sign-in URL from a `tsnet` log line if present (e.g. `To authenticate, visit: https://login.tailscale.com/a/...`).
    static func parseAuthURL(fromLogLine line: String, controlURL: URL? = nil) -> URL? {
        for token in line.split(whereSeparator: \.isWhitespace) {
            let trimmed = String(token).trimmingCharacters(in: CharacterSet(charactersIn: "()[]<>\"',.;"))
            guard let url = URL(string: trimmed),
                  isTailscaleLoginURL(url, controlURL: controlURL) else { continue }
            return url
        }
        return nil
    }

    /// Returns whether an idle backgrounded mesh node should shut down (Section 17.1: 60s with no active tailnet connections).
    static func shouldStopForBackgroundIdle(
        activeForwardCount: Int,
        backgroundedAt: Date?,
        now: Date,
        timeoutSeconds: TimeInterval = TailscaleBuildSupport.backgroundIdleTimeoutSeconds
    ) -> Bool {
        guard activeForwardCount == 0, let backgroundedAt else { return false }
        return now.timeIntervalSince(backgroundedAt) >= timeoutSeconds
    }

    /// Returns true if any configured host or config flag wants embedded Tailscale at startup.
    static func shouldAutoStart(config: Config) -> Bool {
        if config.effectiveTailscale?.effectiveEnabled == true {
            return true
        }
        return (config.hosts ?? []).contains { $0.usesTailscale }
    }

    private static func normalizeHostname(_ raw: String) -> String {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        while value.hasSuffix(".") { value.removeLast() }
        return value
    }
}
