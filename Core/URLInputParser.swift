import Foundation

/// Turns what was typed into the address bar into a URL: a full URL, a bare domain, `localhost:3000`, an IP, or
/// otherwise a web search.
enum URLInputParser {
    enum Engine: String, CaseIterable, Identifiable {
        case duckDuckGo = "duckduckgo", google, kagi
        var id: String { rawValue }
        var label: String {
            switch self {
            case .duckDuckGo: "DuckDuckGo"
            case .google: "Google"
            case .kagi: "Kagi"
            }
        }
        func searchURL(_ query: String) -> URL? {
            let base = switch self {
            case .duckDuckGo: "https://duckduckgo.com/"
            case .google: "https://www.google.com/search"
            case .kagi: "https://kagi.com/search"
            }
            // Strict encoding: `+ & % # = ?` in the query must reach the engine literally ("c++" stays "c++").
            guard let q = query.addingPercentEncoding(withAllowedCharacters: queryAllowed) else { return nil }
            return URL(string: base + "?q=" + q)
        }
        private var queryAllowed: CharacterSet {
            CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        }
    }

    static let enginePreferenceKey = "browser.searchEngine"
    static func engine(_ defaults: UserDefaults = .standard) -> Engine {
        defaults.string(forKey: enginePreferenceKey).flatMap(Engine.init(rawValue:)) ?? .google
    }

    enum Result: Equatable {
        case url(URL)
        case search(URL)
        var url: URL {
            switch self { case .url(let url), .search(let url): url }
        }
    }

    static func parse(_ raw: String, engine: Engine = .google) -> Result? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        // "? anything" forces a search, like Chromium's omnibox.
        if text.hasPrefix("?") {
            let query = text.dropFirst().trimmingCharacters(in: .whitespaces)
            return query.isEmpty ? nil : engine.searchURL(query).map(Result.search)
        }
        if text.lowercased() == "about:blank" { return URL(string: "about:blank").map(Result.url) }
        let search = { engine.searchURL(text).map(Result.search) }
        if text.contains(where: \.isWhitespace) { return search() }
        let lower = text.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") {
            guard let url = URL(string: text), url.host?.isEmpty == false else { return search() }
            return .url(url)
        }
        if text.contains("://") { return search() }
        // Split host[:port] from the rest so "localhost:3000/x" and "github.com/rails" both work.
        let hostPort = String(text.prefix { $0 != "/" && $0 != "?" && $0 != "#" })
        var host = hostPort
        var port: String?
        if let colon = hostPort.lastIndex(of: ":"), !hostPort.hasPrefix("[") {
            host = String(hostPort[..<colon])
            port = String(hostPort[hostPort.index(after: colon)...])
            guard let port, !port.isEmpty, port.allSatisfy(\.isNumber), Int(port).map({ (1...65535).contains($0) }) == true
            else { return search() }
        }
        let lowerHost = host.lowercased()
        let local = lowerHost == "localhost" || lowerHost.hasSuffix(".localhost") || lowerHost.hasSuffix(".local")
            || isIPv4(lowerHost) || lowerHost.hasPrefix("[")
        let domain = isDomain(lowerHost)
        guard local || domain || (port != nil && isLabel(lowerHost)) else { return search() }
        // Local dev servers rarely have TLS; everything else gets https.
        let scheme = local || (port != nil && !domain) ? "http" : "https"
        guard let url = URL(string: scheme + "://" + text), url.host?.isEmpty == false else { return search() }
        return .url(url)
    }

    static func isIPv4(_ host: String) -> Bool {
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count == 4 && parts.allSatisfy { Int($0).map { (0...255).contains($0) } == true && $0.count <= 3 }
    }

    private static func isLabel<S: StringProtocol>(_ label: S) -> Bool {
        !label.isEmpty && label.count <= 63 && !label.hasPrefix("-") && !label.hasSuffix("-")
            && label.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" }
    }

    /// `name.tld` with an alphabetic TLD of 2+ letters ("rails.docs" is a domain, "v1.2" and "file.7z" are not).
    private static func isDomain(_ host: String) -> Bool {
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2, labels.allSatisfy(isLabel), let tld = labels.last else { return false }
        return tld.count >= 2 && tld.allSatisfy(\.isLetter)
    }
}
