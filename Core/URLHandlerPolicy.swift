import Foundation

/// A custom URL scheme the user routes to a command on one of their hosts (`"urlHandlers"` in the config):
/// a page or a streamed app opening `scheme:...` gets a new Terminal tile beside it running `command`, with `{url}`
/// replaced by the URL, single-quoted for the shell.
struct URLHandlerSpec: Codable, Equatable, Sendable {
    /// Lowercase, `^[a-z][a-z0-9+.-]{1,31}$`, and none of `URLHandlerPolicy.reservedSchemes`.
    var scheme: String
    /// A configured host's name or id; without one the active (else first) host.
    var host: String?
    /// The command run on the host, e.g. `/usr/local/bin/tool --open {url}`. Must contain `{url}`.
    var command: String
    /// The Terminal tile's title; the scheme without one.
    var title: String?
}

/// What a custom-scheme URL may be, and how it reaches the shell. Nothing here trusts the URL: it is length- and
/// character-checked, its scheme must be one the user configured, and it reaches the command only as one POSIX
/// single-quoted word, so no `$(...)`, backtick, quote, `;` or newline in it can run anything.
enum URLHandlerPolicy {
    static let maxURLBytes = 2048
    static let placeholder = "{url}"

    /// Schemes that are never a handler: the web's own, script and local-data schemes, and the system's.
    static let reservedSchemes: Set<String> = [
        "http", "https", "javascript", "file", "data", "about", "blob", "tel", "mailto",
        "ftp", "ws", "wss", "vbscript", "sms", "facetime", "facetime-audio", "webkit", "x-apple", "app-settings",
    ]

    /// `^[a-z][a-z0-9+.-]{1,31}$`, not reserved.
    static func validScheme(_ scheme: String) -> Bool {
        let bytes = Array(scheme.utf8)
        guard (2...32).contains(bytes.count), let first = bytes.first, (0x61...0x7A).contains(first) else { return false }
        for byte in bytes.dropFirst() {
            let ok = (0x61...0x7A).contains(byte) || (0x30...0x39).contains(byte) || byte == 0x2B || byte == 0x2E || byte == 0x2D
            if !ok { return false }
        }
        return !reservedSchemes.contains(scheme)
    }

    /// Whether a configured handler is usable: a valid scheme and a command carrying `{url}`.
    static func validHandler(_ handler: URLHandlerSpec) -> Bool {
        validScheme(handler.scheme) && handler.command.contains(placeholder)
            && !handler.command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// The URL as handed over, if it is a string of at most 2048 bytes with no control characters (0x00-0x1F, 0x7F).
    static func safeURL(_ raw: Any?) -> String? {
        guard let text = raw as? String, !text.isEmpty, text.utf8.count <= maxURLBytes else { return nil }
        guard !text.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) else { return nil }
        return text
    }

    /// The URL's scheme, lowercased (the text before the first `:`), if it is a well-formed one.
    static func scheme(of url: String) -> String? {
        guard let colon = url.firstIndex(of: ":") else { return nil }
        let scheme = url[..<colon].lowercased()
        let bytes = Array(scheme.utf8)
        guard let first = bytes.first, (0x61...0x7A).contains(first),
              bytes.allSatisfy({ (0x61...0x7A).contains($0) || (0x30...0x39).contains($0) || [0x2B, 0x2E, 0x2D].contains($0) })
        else { return nil }
        return scheme
    }

    /// The configured handler for `raw` (scheme compared case-insensitively) and the checked URL, or nil.
    static func match(_ raw: Any?, handlers: [URLHandlerSpec]) -> (handler: URLHandlerSpec, url: String)? {
        guard let url = safeURL(raw), let scheme = scheme(of: url), validScheme(scheme) else { return nil }
        guard let handler = handlers.first(where: { $0.scheme.lowercased() == scheme && validHandler($0) }) else { return nil }
        return (handler, url)
    }

    /// One POSIX shell word whose value is exactly `text`: wrapped in single quotes, each `'` written as `'\''`.
    static func quoted(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: #"'\''"#) + "'"
    }

    /// The handler's command with every `{url}` replaced by the quoted URL.
    static func command(for handler: URLHandlerSpec, url: String) -> String {
        handler.command.replacingOccurrences(of: placeholder, with: quoted(url))
    }

    /// The configured schemes a page bridge may hand over (valid ones only, lowercased, de-duplicated).
    static func schemes(_ handlers: [URLHandlerSpec]) -> [String] {
        var seen = Set<String>()
        return handlers.filter(validHandler).map { $0.scheme.lowercased() }.filter { seen.insert($0).inserted }
    }

    /// Document-start script telling a page bridge which schemes it may hand over (read-only to the page).
    static func bridgeSchemesScript(_ handlers: [URLHandlerSpec]) -> String {
        let list = schemes(handlers).map { String(reflecting: $0) }.joined(separator: ",")
        return "Object.defineProperty(window, '__opadURLSchemes', { value: Object.freeze([\(list)]), writable: false, configurable: false });"
    }
}
