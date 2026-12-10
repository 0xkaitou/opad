import Foundation

struct SSHConfigEntry: Equatable, Codable {
    var alias: String
    var hostname: String
    var username: String?
    var port: Int?
    var identityFile: String?
    var proxyJump: String?
    var usedProxyCommand: Bool = false
}

struct SSHConfigParseResult: Equatable {
    var hosts: [Host]
    var entries: [SSHConfigEntry]
    var skippedWildcards: [String]
    var skippedProxyCommand: [String]
}

struct SSHProxyJumpHop: Equatable {
    var label: String
    var hostname: String
    var username: String
    var port: Int
    var matchedHost: Host?

    /// Parses an OpenSSH ProxyJump specification (single or comma-separated hops)
    /// such as `bastion`, `ops@jump.example.org:2222`, or `hop1,ops@hop2:2200`.
    static func parse(_ raw: String, knownHosts: [Host] = [], defaultUser: String) -> [SSHProxyJumpHop] {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.lowercased() != "none" else { return [] }
        return trimmed.split(separator: ",").compactMap { segment in
            let token = segment.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !token.isEmpty else { return nil }
            var explicitUser: String?
            var hostPort = token
            if let at = token.firstIndex(of: "@") {
                let candidateUser = String(token[..<at])
                if !candidateUser.isEmpty { explicitUser = candidateUser }
                hostPort = String(token[token.index(after: at)...])
            }
            var hostPart = hostPort
            var explicitPort: Int?
            if hostPort.hasPrefix("["), let close = hostPort.firstIndex(of: "]") {
                hostPart = String(hostPort[hostPort.index(after: hostPort.startIndex)..<close])
                let after = hostPort.index(after: close)
                if after < hostPort.endIndex, hostPort[after] == ":" {
                    let portText = String(hostPort[hostPort.index(after: after)...])
                    explicitPort = Int(portText)
                }
            } else if let colon = hostPort.lastIndex(of: ":"), hostPort.firstIndex(of: ":") == colon {
                let portText = String(hostPort[hostPort.index(after: colon)...])
                if let parsedPort = Int(portText) {
                    hostPart = String(hostPort[..<colon])
                    explicitPort = parsedPort
                }
            }
            guard !hostPart.isEmpty else { return nil }
            let matched = knownHosts.first {
                $0.name.caseInsensitiveCompare(hostPart) == .orderedSame ||
                $0.hostname.caseInsensitiveCompare(hostPart) == .orderedSame
            }
            let resolvedHost = matched?.hostname ?? hostPart
            let resolvedUser = explicitUser ?? matched?.username ?? defaultUser
            let resolvedPort = explicitPort ?? matched?.port ?? 22
            guard (1...65535).contains(resolvedPort) else { return nil }
            return SSHProxyJumpHop(
                label: token,
                hostname: resolvedHost,
                username: resolvedUser,
                port: resolvedPort,
                matchedHost: matched
            )
        }
    }
}

enum SSHConfigParser {
    private struct Block {
        var patterns: [String]
        var hostname: String?
        var username: String?
        var port: Int?
        var identityFile: String?
        var proxyJump: String?
        var hasProxyCommand = false
    }

    static func parse(_ contents: String, defaultUsername: String = "root") -> SSHConfigParseResult {
        var blocks: [Block] = []
        var current: Block?

        for rawLine in contents.components(separatedBy: .newlines) {
            let line = stripComment(rawLine).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            guard let (key, value) = splitDirective(line) else { continue }
            let lower = key.lowercased()

            if lower == "host" {
                if let existing = current { blocks.append(existing) }
                let patterns = tokenizeValues(value)
                current = Block(patterns: patterns)
                continue
            }
            if lower == "match" {
                if let existing = current { blocks.append(existing) }
                current = nil
                continue
            }
            guard var block = current else { continue }
            switch lower {
            case "hostname":
                if block.hostname == nil { block.hostname = unquote(value) }
            case "user":
                if block.username == nil { block.username = unquote(value) }
            case "port":
                if block.port == nil, let parsed = Int(unquote(value)), (1...65535).contains(parsed) {
                    block.port = parsed
                }
            case "identityfile":
                if block.identityFile == nil { block.identityFile = unquote(value) }
            case "proxyjump":
                if block.proxyJump == nil {
                    let jump = unquote(value)
                    block.proxyJump = jump.lowercased() == "none" ? "" : jump
                }
            case "proxycommand":
                let command = unquote(value)
                if !command.isEmpty && command.lowercased() != "none" {
                    block.hasProxyCommand = true
                }
            default:
                break
            }
            current = block
        }
        if let existing = current { blocks.append(existing) }

        // Gather global defaults from `Host *` blocks (first-match wins, OpenSSH order).
        var globalUser: String?
        var globalPort: Int?
        var globalIdentity: String?
        var globalProxyJump: String?
        var skippedWildcards: [String] = []
        var skippedProxyCommand: [String] = []

        for block in blocks where block.patterns.contains("*") {
            if globalUser == nil { globalUser = block.username }
            if globalPort == nil { globalPort = block.port }
            if globalIdentity == nil { globalIdentity = block.identityFile }
            if globalProxyJump == nil { globalProxyJump = block.proxyJump }
        }

        // Preserve OpenSSH first-seen order and merge repeated exact aliases.
        var orderedAliases: [String] = []
        var byAlias: [String: SSHConfigEntry] = [:]

        for block in blocks {
            for pattern in block.patterns {
                if isWildcardPattern(pattern) {
                    if !skippedWildcards.contains(pattern) { skippedWildcards.append(pattern) }
                    continue
                }
                if block.hasProxyCommand {
                    if !skippedProxyCommand.contains(pattern) { skippedProxyCommand.append(pattern) }
                    byAlias.removeValue(forKey: pattern)
                    orderedAliases.removeAll { $0 == pattern }
                    continue
                }
                if skippedProxyCommand.contains(pattern) { continue }
                if var existing = byAlias[pattern] {
                    if existing.hostname == pattern, let host = block.hostname { existing.hostname = host }
                    if existing.username == nil { existing.username = block.username }
                    if existing.port == nil { existing.port = block.port }
                    if existing.identityFile == nil { existing.identityFile = block.identityFile }
                    if existing.proxyJump == nil { existing.proxyJump = block.proxyJump }
                    byAlias[pattern] = existing
                } else {
                    orderedAliases.append(pattern)
                    byAlias[pattern] = SSHConfigEntry(
                        alias: pattern,
                        hostname: block.hostname ?? pattern,
                        username: block.username,
                        port: block.port,
                        identityFile: block.identityFile,
                        proxyJump: block.proxyJump,
                        usedProxyCommand: false
                    )
                }
            }
        }

        var entries: [SSHConfigEntry] = []
        var hosts: [Host] = []
        var seenHostIDs = Set<String>()

        for alias in orderedAliases {
            guard var entry = byAlias[alias] else { continue }
            if entry.username == nil { entry.username = globalUser }
            if entry.port == nil { entry.port = globalPort }
            if entry.identityFile == nil { entry.identityFile = globalIdentity }
            if entry.proxyJump == nil, let fallbackJump = globalProxyJump, !fallbackJump.isEmpty {
                entry.proxyJump = fallbackJump
            }
            if entry.proxyJump?.isEmpty == true { entry.proxyJump = nil }
            entries.append(entry)

            let resolvedUser = (entry.username?.isEmpty == false ? entry.username! : defaultUsername)
            let resolvedPort = entry.port == 22 ? nil : entry.port
            var host = Host(
                name: entry.alias,
                hostname: entry.hostname,
                username: resolvedUser,
                port: resolvedPort
            )
            host.proxyJump = entry.proxyJump
            host.imported = true
            if seenHostIDs.insert(host.id).inserted {
                hosts.append(host)
            }
        }

        return SSHConfigParseResult(
            hosts: hosts,
            entries: entries,
            skippedWildcards: skippedWildcards,
            skippedProxyCommand: skippedProxyCommand
        )
    }

    private static func isWildcardPattern(_ pattern: String) -> Bool {
        pattern.contains("*") || pattern.contains("?") || pattern.hasPrefix("!")
    }

    private static func stripComment(_ line: String) -> String {
        var inQuotes = false
        var result = ""
        for ch in line {
            if ch == "\"" { inQuotes.toggle() }
            if ch == "#" && !inQuotes { break }
            result.append(ch)
        }
        return result
    }

    private static func splitDirective(_ line: String) -> (String, String)? {
        if let eq = line.firstIndex(of: "=") {
            let beforeEq = line[..<eq].trimmingCharacters(in: .whitespaces)
            if !beforeEq.isEmpty && !beforeEq.contains(where: { $0.isWhitespace }) {
                let afterEq = line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces)
                return (beforeEq, afterEq)
            }
        }
        guard let split = line.firstIndex(where: { $0.isWhitespace }) else { return nil }
        let key = String(line[..<split])
        let value = line[split...].trimmingCharacters(in: .whitespaces)
        guard !key.isEmpty, !value.isEmpty else { return nil }
        return (key, value)
    }

    private static func tokenizeValues(_ raw: String) -> [String] {
        var tokens: [String] = []
        var current = ""
        var inQuotes = false
        for ch in raw {
            if ch == "\"" {
                inQuotes.toggle()
                continue
            }
            if ch.isWhitespace && !inQuotes {
                if !current.isEmpty { tokens.append(current); current = "" }
            } else {
                current.append(ch)
            }
        }
        if !current.isEmpty { tokens.append(current) }
        return tokens
    }

    private static func unquote(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.count >= 2, trimmed.hasPrefix("\""), trimmed.hasSuffix("\"") {
            return String(trimmed.dropFirst().dropLast())
        }
        return trimmed
    }
}
