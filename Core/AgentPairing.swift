import Darwin
import Foundation

/// Pure protocol, validation, smart address selection, and HTTP router for Zero-Form Agent Pairing.
/// Zero UIKit dependencies so every rule is unit-tested in `CoreTests`.
enum AgentPairing {
    static let defaultPort: UInt16 = 8492
    static let timeoutSeconds: TimeInterval = 300
    static let scriptURL = "https://raw.githubusercontent.com/0xkaitou/opad/main/scripts/pair.sh"
    static let repoURL = "https://github.com/0xkaitou/opad"

    struct LocalAddresses: Equatable, Sendable {
        var lanIP: String?
        var tailscaleIP: String?

        var preferredDisplayIP: String {
            lanIP ?? tailscaleIP ?? "<ipad-ip>"
        }
    }

    struct Session: Equatable, Sendable {
        var code: String
        var listenPort: UInt16
        var localAddresses: LocalAddresses

        init(
            code: String = AgentPairing.generateCode(),
            listenPort: UInt16 = AgentPairing.defaultPort,
            localAddresses: LocalAddresses = AgentPairing.detectLocalAddresses()
        ) {
            self.code = code
            self.listenPort = listenPort
            self.localAddresses = localAddresses
        }

        var displayIP: String { localAddresses.preferredDisplayIP }
    }

    struct Request: Codable, Equatable, Sendable {
        var code: String
        var name: String
        var hostname: String
        var lanIp: String?
        var tailscaleIp: String?
        var username: String
        var port: Int?
    }

    struct ResolvedHost: Equatable, Sendable {
        var name: String
        var hostname: String
        var username: String
        var port: Int
        var viaTailscale: Bool
    }

    enum ValidationError: Error, Equatable, Sendable {
        case invalidCode
        case invalidJSON
        case invalidUsername
        case invalidHostname
        case invalidName
        case invalidPort

        var httpStatus: Int {
            switch self {
            case .invalidCode: return 403
            default: return 400
            }
        }

        var message: String {
            switch self {
            case .invalidCode: return "invalid pairing code"
            case .invalidJSON: return "invalid pairing payload"
            case .invalidUsername: return "invalid username"
            case .invalidHostname: return "invalid hostname or IP"
            case .invalidName: return "invalid host name"
            case .invalidPort: return "port must be between 1 and 65535"
            }
        }
    }

    /// Generates a random 6-digit pairing code in `100000...999999`.
    static func generateCode() -> String {
        var rng = SystemRandomNumberGenerator()
        return generateCode(using: &rng)
    }

    static func generateCode<R: RandomNumberGenerator>(using rng: inout R) -> String {
        String(Int.random(in: 100_000...999_999, using: &rng))
    }

    /// True for Tailscale's CGNAT IPv4 range (`100.64.0.0/10`, `100.64.x.x` – `100.127.x.x`),
    /// including IPv4-mapped IPv6 addresses (`::ffff:100.x.x.x`).
    static func isTailscaleIPv4(_ raw: String) -> Bool {
        var ip = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if ip.lowercased().hasPrefix("::ffff:") {
            ip = String(ip.dropFirst(7))
        }
        let octets = ip.split(separator: ".", omittingEmptySubsequences: false)
        guard octets.count == 4,
              let o0 = Int(octets[0]), let o1 = Int(octets[1]),
              let o2 = Int(octets[2]), let o3 = Int(octets[3]),
              (0...255).contains(o0), (0...255).contains(o1),
              (0...255).contains(o2), (0...255).contains(o3) else {
            return false
        }
        return o0 == 100 && (64...127).contains(o1)
    }

    /// Detects active iPad IPv4 interfaces via POSIX `getifaddrs`: Wi-Fi (`en0` / `en*`) and Tailscale (`utun*` `100.x`).
    static func detectLocalAddresses() -> LocalAddresses {
        var addresses = LocalAddresses()
        var ifaddrPtr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddrPtr) == 0, let first = ifaddrPtr else { return addresses }
        defer { freeifaddrs(ifaddrPtr) }

        var fallbackEnIP: String?
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let current = cursor {
            defer { cursor = current.pointee.ifa_next }
            let flags = Int32(current.pointee.ifa_flags)
            guard (flags & IFF_UP) != 0, (flags & IFF_LOOPBACK) == 0 else { continue }
            guard let addr = current.pointee.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET) else { continue }
            let ifName = String(cString: current.pointee.ifa_name)

            var hostBuf = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let rc = getnameinfo(
                addr,
                socklen_t(addr.pointee.sa_len),
                &hostBuf,
                socklen_t(hostBuf.count),
                nil,
                0,
                NI_NUMERICHOST
            )
            guard rc == 0 else { continue }
            let ip = String(cString: hostBuf)
            guard !ip.isEmpty, !ip.hasPrefix("169.254.") else { continue }

            if ifName == "en0" {
                if addresses.lanIP == nil { addresses.lanIP = ip }
            } else if ifName.hasPrefix("en") {
                if fallbackEnIP == nil { fallbackEnIP = ip }
            } else if ifName.hasPrefix("utun") && isTailscaleIPv4(ip) {
                if addresses.tailscaleIP == nil { addresses.tailscaleIP = ip }
            }
        }
        if addresses.lanIP == nil {
            addresses.lanIP = fallbackEnIP
        }
        return addresses
    }

    /// Strict validation + smart Tailscale-vs-LAN address selection.
    static func validateAndResolve(
        request: Request,
        expectedCode: String,
        peerIP: String?,
        ipadAddresses: LocalAddresses
    ) -> Result<ResolvedHost, ValidationError> {
        guard !expectedCode.isEmpty, request.code == expectedCode else {
            return .failure(.invalidCode)
        }
        guard let username = sanitizeUsername(request.username) else {
            return .failure(.invalidUsername)
        }
        let port = request.port ?? 22
        guard (1...65535).contains(port) else {
            return .failure(.invalidPort)
        }

        let cleanTS = sanitizeOptionalHost(request.tailscaleIp)
        if request.tailscaleIp?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false && cleanTS == nil {
            return .failure(.invalidHostname)
        }
        let cleanLAN = sanitizeOptionalHost(request.lanIp)
        if request.lanIp?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false && cleanLAN == nil {
            return .failure(.invalidHostname)
        }
        let cleanHost = sanitizeHost(request.hostname)

        // Smart address picker: if request came over 100.x OR iPad has a 100.x Tailscale interface and tailscaleIp is provided,
        // prefer tailscaleIp so SSH works away from home; otherwise fall back to lanIp / hostname.
        let peerOnTailscale = peerIP.map(isTailscaleIPv4) ?? false
        let ipadOnTailscale = ipadAddresses.tailscaleIP != nil
        let chosenAddress: String
        let viaTailscale: Bool

        if (peerOnTailscale || ipadOnTailscale), let ts = cleanTS {
            chosenAddress = ts
            viaTailscale = true
        } else if let lan = cleanLAN {
            chosenAddress = lan
            viaTailscale = isTailscaleIPv4(lan)
        } else if let host = cleanHost {
            chosenAddress = host
            viaTailscale = isTailscaleIPv4(host)
        } else if let ts = cleanTS {
            chosenAddress = ts
            viaTailscale = true
        } else {
            return .failure(.invalidHostname)
        }

        let cleanName: String
        let trimmedName = request.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedName.isEmpty {
            cleanName = chosenAddress
        } else if let validName = sanitizeDisplayName(trimmedName) {
            cleanName = validName
        } else {
            return .failure(.invalidName)
        }

        return .success(ResolvedHost(
            name: cleanName,
            hostname: chosenAddress,
            username: username,
            port: port,
            viaTailscale: viaTailscale
        ))
    }

    static func curlCommand(ip: String, port: UInt16, code: String) -> String {
        "curl -fsSL \(scriptURL) | bash -s -- \(ip):\(port) \(code)"
    }

    static func agentPrompt(ip: String, port: UInt16, code: String) -> String {
        "Pair my computer with OPad at \(ip):\(port) using code \(code) (run scripts/pair.sh from \(repoURL))"
    }

    static func clipboardText(ip: String, port: UInt16, code: String) -> String {
        "\(agentPrompt(ip: ip, port: port, code: code))\n\(curlCommand(ip: ip, port: port, code: code))"
    }

    /// Pure HTTP handler for `GET /pubkey?code=` and `POST /pair`.
    static func handleHTTP(
        _ request: HTTPRequest,
        session: Session,
        publicKey: String,
        onResolved: (@Sendable (ResolvedHost) -> Void)? = nil
    ) -> HTTPResponse {
        switch (request.method.uppercased(), request.path) {
        case ("GET", "/pubkey"):
            let code = queryValue(named: "code", in: request.query)
            guard let code, code == session.code else {
                return .json(403, ["ok": false, "error": ValidationError.invalidCode.message])
            }
            let body = publicKey.trimmingCharacters(in: .whitespacesAndNewlines) + "\n"
            return HTTPResponse(
                status: 200,
                headers: ["Content-Type": "text/plain; charset=utf-8"],
                body: Data(body.utf8)
            )

        case ("POST", "/pair"):
            guard let payload = try? JSONDecoder().decode(Request.self, from: request.body) else {
                return .json(400, ["ok": false, "error": ValidationError.invalidJSON.message])
            }
            switch validateAndResolve(
                request: payload,
                expectedCode: session.code,
                peerIP: request.peer,
                ipadAddresses: session.localAddresses
            ) {
            case .failure(let error):
                return .json(error.httpStatus, ["ok": false, "error": error.message])
            case .success(let resolved):
                onResolved?(resolved)
                return .json(200, ["ok": true, "status": "confirm_on_ipad"])
            }

        case (_, "/pubkey"), (_, "/pair"):
            return .json(405, ["ok": false, "error": "method not allowed"])

        default:
            return .json(404, ["ok": false, "error": "not found"])
        }
    }

    // MARK: - Helpers

    private static func queryValue(named key: String, in query: String) -> String? {
        guard !query.isEmpty else { return nil }
        for pair in query.split(separator: "&") {
            let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2 else { continue }
            let name = String(parts[0]).removingPercentEncoding ?? String(parts[0])
            if name == key {
                return String(parts[1]).removingPercentEncoding ?? String(parts[1])
            }
        }
        return nil
    }

    private static func containsControlOrWhitespace(_ value: String) -> Bool {
        value.unicodeScalars.contains { scalar in
            scalar.value <= 0x20 || scalar.value == 0x7F
        }
    }

    private static func sanitizeUsername(_ raw: String) -> String? {
        guard !raw.isEmpty, raw.count <= 64, !containsControlOrWhitespace(raw) else { return nil }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "._-"))
        guard raw.unicodeScalars.allSatisfy({ allowed.contains($0) }) else { return nil }
        return raw
    }

    private static func sanitizeHost(_ raw: String) -> String? {
        guard !raw.isEmpty, raw.count <= 253, !containsControlOrWhitespace(raw) else { return nil }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: ".-:"))
        guard raw.unicodeScalars.allSatisfy({ allowed.contains($0) }) else { return nil }
        guard !raw.hasPrefix("-") else { return nil }
        return raw
    }

    private static func sanitizeOptionalHost(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return sanitizeHost(trimmed)
    }

    private static func sanitizeDisplayName(_ raw: String) -> String? {
        guard !raw.isEmpty, raw.count <= 64 else { return nil }
        let hasControl = raw.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7F }
        return hasControl ? nil : raw
    }
}
