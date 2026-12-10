import Foundation

/// Optional embedded userspace Tailscale (`tsnet`) configuration stored in `omarchy-pad.json`.
/// Supports standard Tailscale as well as self-hosted Headscale coordination servers via `controlURL`.
struct TailscaleConfig: Codable, Equatable, Sendable {
    static let defaultHostname = "opad"
    static let defaultStateDirName = "tailscale-state"
    static let defaultAuthKeyImportFilename = "tailscale-authkey.import"
    static let authKeyVaultAccount = "tailscale/authkey"

    enum ValidationError: LocalizedError, Equatable {
        case invalidControlURL
        case insecureControlURL
        case invalidStateDir
        case invalidAuthKeyFile

        var errorDescription: String? {
            switch self {
            case .invalidControlURL:
                return "Enter a valid Tailscale or Headscale control URL"
            case .insecureControlURL:
                return "Control URL must use HTTPS (HTTP is allowed only for localhost)"
            case .invalidStateDir:
                return "Tailscale stateDir must be a relative folder name inside Application Support"
            case .invalidAuthKeyFile:
                return "Tailscale authKeyFile must be a filename inside Documents"
            }
        }
    }

    var enabled: Bool?
    var hostname: String?
    var controlURL: String?
    var ephemeral: Bool?
    var stateDir: String?
    var authKeyFile: String?
    var hosts: [String]?

    init(
        enabled: Bool? = nil,
        hostname: String? = nil,
        controlURL: String? = nil,
        ephemeral: Bool? = nil,
        stateDir: String? = nil,
        authKeyFile: String? = nil,
        hosts: [String]? = nil
    ) {
        self.enabled = enabled
        self.hostname = hostname
        self.controlURL = controlURL
        self.ephemeral = ephemeral
        self.stateDir = stateDir
        self.authKeyFile = authKeyFile
        self.hosts = hosts
    }

    var effectiveEnabled: Bool { enabled == true }
    var effectiveEphemeral: Bool { ephemeral == true }
    var effectiveHostname: String { Self.sanitizedHostname(hostname) }
    var effectiveStateDirName: String { (try? Self.validatedStateDirName(stateDir)) ?? Self.defaultStateDirName }
    var effectiveAuthKeyFilename: String { (try? Self.validatedAuthKeyFilename(authKeyFile)) ?? Self.defaultAuthKeyImportFilename }

    /// Validates all optional fields in `omarchy-pad.json` before persisting or starting the node.
    func validate() throws {
        _ = try Self.validatedControlURL(controlURL)
        _ = try Self.validatedStateDirName(stateDir)
        _ = try Self.validatedAuthKeyFilename(authKeyFile)
    }

    /// Returns a normalized DNS-safe Tailscale node hostname (1–63 ASCII `[a-z0-9-]`, defaulting to `"opad"`).
    static func sanitizedHostname(_ raw: String?) -> String {
        guard let raw else { return defaultHostname }
        let lowered = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var out = ""
        var lastHyphen = false
        for scalar in lowered.unicodeScalars {
            if (scalar >= "a" && scalar <= "z") || (scalar >= "0" && scalar <= "9") {
                out.append(Character(scalar))
                lastHyphen = false
            } else if (scalar == "-" || scalar == "_" || scalar == " ") && !out.isEmpty && !lastHyphen {
                out.append("-")
                lastHyphen = true
            }
            if out.count >= 63 { break }
        }
        while out.hasSuffix("-") { out.removeLast() }
        return out.isEmpty ? defaultHostname : out
    }

    /// Validates an optional Headscale/Tailscale coordination server URL.
    /// Remote servers must use `https://`. Plain `http://` is permitted only for loopback hosts during local testing.
    static func validatedControlURL(_ raw: String?) throws -> URL? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        guard let components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(),
              scheme == "https" || scheme == "http",
              let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil,
              let url = components.url else {
            throw ValidationError.invalidControlURL
        }
        if let port = components.port, !(1...65535).contains(port) {
            throw ValidationError.invalidControlURL
        }
        if scheme == "http" {
            let lowerHost = host.lowercased()
            let loopback = lowerHost == "localhost" || lowerHost == "127.0.0.1" || lowerHost == "::1" || lowerHost == "[::1]"
            guard loopback else { throw ValidationError.insecureControlURL }
        }
        return url
    }

    /// Validates that `stateDir` stays strictly inside Application Support (no absolute paths or `..` traversal).
    static func validatedStateDirName(_ raw: String?) throws -> String {
        guard let raw else { return defaultStateDirName }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return defaultStateDirName }
        guard !trimmed.hasPrefix("/"),
              !trimmed.hasPrefix("~"),
              !trimmed.contains("\\"),
              !trimmed.contains("\0") else {
            throw ValidationError.invalidStateDir
        }
        let parts = trimmed.split(separator: "/", omittingEmptySubsequences: false)
        guard !parts.isEmpty,
              parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else {
            throw ValidationError.invalidStateDir
        }
        return parts.joined(separator: "/")
    }

    /// Validates that `authKeyFile` is a single filename inside `Documents/`.
    static func validatedAuthKeyFilename(_ raw: String?) throws -> String {
        guard let raw else { return defaultAuthKeyImportFilename }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return defaultAuthKeyImportFilename }
        guard !trimmed.contains("/"),
              !trimmed.contains("\\"),
              !trimmed.contains("\0"),
              trimmed != ".",
              trimmed != ".." else {
            throw ValidationError.invalidAuthKeyFile
        }
        return trimmed
    }

    /// Extracts and validates an auth key from pasted text or `Documents/tailscale-authkey.import`.
    /// Accepts Tailscale `tskey-auth-...` keys and Headscale pre-auth keys (single token, printable ASCII, <= 512 chars).
    static func extractAuthKey(from raw: String) -> String? {
        let lines = raw
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && !$0.hasPrefix("#") }
        guard lines.count == 1, let candidate = lines.first else { return nil }
        guard (8...512).contains(candidate.count) else { return nil }
        let validASCII = candidate.unicodeScalars.allSatisfy { $0.value >= 0x21 && $0.value <= 0x7E }
        return validASCII ? candidate : nil
    }
}
