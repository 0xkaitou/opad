import Foundation
import CoreGraphics
import ImageIO

/// Supported host-side Linux GUI streaming backends in auto-selection priority order.
enum RemoteDisplayBackend: String, Codable, CaseIterable, Equatable, Sendable {
    case selkies
    case kasm
    case xpra
    case novnc

    var displayName: String {
        switch self {
        case .selkies: return "Selkies-GStreamer"
        case .kasm: return "KasmVNC"
        case .xpra: return "Xpra HTML5"
        case .novnc: return "noVNC"
        }
    }

    /// Backends that carry Apple Pencil pressure and tilt natively.
    var supportsPencilPressure: Bool {
        self == .selkies || self == .xpra
    }

    /// Backends that can target ProMotion refresh rates up to 120 Hz.
    var supportsHighRefresh: Bool {
        self == .selkies || self == .kasm
    }
}

/// Configured GUI application preset in `omarchy-pad.json` under `guiApps`.
struct GuiAppPreset: Codable, Identifiable, Equatable, Sendable {
    var name: String
    var command: String
    var backend: RemoteDisplayBackend?
    var host: String?
    var syncClipboard: Bool?
    /// A PNG in Documents/icons/ ("foo" or "foo.png"); without one, "<slugified name>.png" there is used if present.
    var icon: String? = nil

    var id: String { name }

    /// Normalizes a display name or command into a safe session slug (`[a-z0-9_-]`, 1...48 chars).
    static func sessionName(from raw: String) -> String {
        let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var out = ""
        var previousWasDash = false
        for scalar in lower.unicodeScalars {
            if (scalar >= "a" && scalar <= "z") || (scalar >= "0" && scalar <= "9") || scalar == "_" {
                out.unicodeScalars.append(scalar)
                previousWasDash = false
            } else if !out.isEmpty && !previousWasDash {
                out.append("-")
                previousWasDash = true
            }
            if out.count >= 48 { break }
        }
        while out.hasSuffix("-") { out.removeLast() }
        return out.isEmpty ? "app" : out
    }
}

/// Launch specification serialized into `Tile.address` for `.remoteDisplay` tiles.
struct RemoteDisplayRequest: Codable, Equatable, Sendable {
    var name: String
    var command: String
    var backend: RemoteDisplayBackend?
    var host: String?
    var syncClipboard: Bool
    /// Optional loopback-only HTTP URL (`http://127.0.0.1:<port>/...`) used by loopback fixtures/tests.
    var directURL: String?

    init(name: String, command: String, backend: RemoteDisplayBackend? = nil, host: String? = nil,
         syncClipboard: Bool = false, directURL: String? = nil) {
        self.name = name
        self.command = command
        self.backend = backend
        self.host = host
        self.syncClipboard = syncClipboard
        self.directURL = directURL
    }

    init(preset: GuiAppPreset) {
        self.name = preset.name
        self.command = preset.command
        self.backend = preset.backend
        self.host = preset.host
        self.syncClipboard = preset.syncClipboard ?? false
        self.directURL = nil
    }

    var sessionName: String {
        GuiAppPreset.sessionName(from: name.isEmpty ? command : name)
    }

    func encode() -> String? {
        guard let data = try? JSONEncoder().encode(self) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func decode(_ raw: String?) -> RemoteDisplayRequest? {
        guard let raw, !raw.isEmpty else { return nil }
        if let data = raw.data(using: .utf8), let parsed = try? JSONDecoder().decode(Self.self, from: data),
           !parsed.command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return parsed
        }
        // Allow plain command strings as a graceful fallback.
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let label = trimmed.split(whereSeparator: \.isWhitespace).first.map(String.init) ?? trimmed
        return RemoteDisplayRequest(name: label, command: trimmed)
    }
}

/// One-line JSON response printed to stdout by `host-gui-stream.sh start`.
struct HostStreamResponse: Codable, Equatable, Sendable {
    enum ParseError: LocalizedError, Equatable {
        case emptyOutput
        case invalidJSON
        case invalidPort(Int)
        case invalidToken
        case nonLoopbackBind

        var errorDescription: String? {
            switch self {
            case .emptyOutput: return "Host helper returned no session data"
            case .invalidJSON: return "Host helper output was not valid JSON"
            case .invalidPort(let port): return "Invalid stream port: \(port)"
            case .invalidToken: return "Invalid or missing session token"
            case .nonLoopbackBind: return "Refusing non-loopback stream bind"
            }
        }
    }

    var port: Int
    var token: String
    var backend: RemoteDisplayBackend
    var path: String?
    var bind: String?
    var reattached: Bool?

    static func parse(_ stdout: String) throws -> HostStreamResponse {
        let lines = stdout
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard let lastLine = lines.last, let data = lastLine.data(using: .utf8) else {
            throw ParseError.emptyOutput
        }
        let decoded: HostStreamResponse
        do {
            decoded = try JSONDecoder().decode(HostStreamResponse.self, from: data)
        } catch {
            throw ParseError.invalidJSON
        }
        guard (1...65535).contains(decoded.port) else {
            throw ParseError.invalidPort(decoded.port)
        }
        guard isSafeToken(decoded.token) else {
            throw ParseError.invalidToken
        }
        if let bind = decoded.bind, bind != "127.0.0.1" {
            throw ParseError.nonLoopbackBind
        }
        return decoded
    }

    static func isSafeToken(_ token: String) -> Bool {
        guard (8...256).contains(token.count) else { return false }
        return token.unicodeScalars.allSatisfy { scalar in
            (scalar >= "a" && scalar <= "z") ||
            (scalar >= "A" && scalar <= "Z") ||
            (scalar >= "0" && scalar <= "9") ||
            scalar == "-" || scalar == "_" || scalar == "." || scalar == "~"
        }
    }
}

/// Entry returned by `host-gui-stream.sh status`.
struct HostStreamSession: Codable, Equatable, Sendable {
    var name: String
    var port: Int
    var backend: RemoteDisplayBackend
    var pid: Int?
    var command: String?
    var running: Bool?

    static func parseList(_ stdout: String) throws -> [HostStreamSession] {
        let trimmed = stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        return try JSONDecoder().decode([HostStreamSession].self, from: Data(trimmed.utf8))
    }
}

/// Enforces strict loopback-only (`http://127.0.0.1:<port>/...`) stream URLs and WebKit confinement.
enum RemoteDisplayURLPolicy {
    enum NavigationAction: Equatable, Sendable {
        case allow
        case openWebTile
        case cancel
    }

    static func isLoopbackStreamURL(_ url: URL?) -> Bool {
        guard let url, let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return false
        }
        guard components.scheme?.lowercased() == "http" else { return false }
        guard components.host == "127.0.0.1" else { return false }
        guard components.user == nil, components.password == nil else { return false }
        guard let port = components.port, (1...65535).contains(port) else { return false }
        return true
    }

    /// Xpra's HTML5 client options for a tile that is one app window, not a desktop session: reconnect by itself,
    /// keep Cmd and Ctrl where they are (the tile maps keys itself), and leave sound, clipboard polling, file
    /// transfer, printing, notifications, the bell and the floating menu to OPad.
    static let xpraHardening: [URLQueryItem] = [
        ("reconnect", "true"), ("swap_keys", "false"), ("sound", "false"), ("clipboard_poll", "false"),
        ("file_transfer", "false"), ("printing", "false"), ("notifications", "false"), ("bell", "false"),
        ("floating_menu", "false"),
    ].map { URLQueryItem(name: $0.0, value: $0.1) }

    /// Xpra's client sends the page to its generic login screen (`connect.html`) when the session drops. The tile
    /// never shows it: it cancels that navigation and reloads the session URL it was given.
    static func isXpraLoginPage(_ url: URL?) -> Bool {
        guard let url, isLoopbackStreamURL(url) else { return false }
        return url.lastPathComponent.lowercased() == "connect.html"
    }

    /// The wait before the n-th reload in a row (0-based): 0.5 s, 1 s, 2 s, then 4 s at most.
    static func reconnectDelay(attempt: Int) -> TimeInterval {
        min(4, 0.5 * pow(2, Double(max(0, min(attempt, 8)))))
    }

    /// Reloads further apart than this start the backoff over.
    static let reconnectQuietPeriod: TimeInterval = 30

    static func streamURL(localPort: Int, response: HostStreamResponse) -> URL? {
        guard (1...65535).contains(localPort), HostStreamResponse.isSafeToken(response.token) else {
            return nil
        }
        var components = URLComponents()
        components.scheme = "http"
        components.host = "127.0.0.1"
        components.port = localPort

        if let customPath = response.path, customPath.hasPrefix("/"), !customPath.contains("://"),
           !customPath.hasPrefix("//") {
            let parts = customPath.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
            components.path = String(parts[0])
            if parts.count == 2 {
                components.percentEncodedQuery = String(parts[1])
            }
        } else {
            switch response.backend {
            case .selkies:
                components.path = "/"
                components.queryItems = [
                    URLQueryItem(name: "token", value: response.token)
                ]
            case .kasm:
                components.path = "/"
                components.queryItems = [
                    URLQueryItem(name: "token", value: response.token),
                    URLQueryItem(name: "autoconnect", value: "1"),
                    URLQueryItem(name: "resize", value: "remote")
                ]
            case .xpra:
                components.path = "/"
                components.queryItems = [
                    URLQueryItem(name: "token", value: response.token),
                    URLQueryItem(name: "sharing", value: "false")
                ] + xpraHardening
            case .novnc:
                components.path = "/vnc.html"
                components.queryItems = [
                    URLQueryItem(name: "autoconnect", value: "1"),
                    URLQueryItem(name: "resize", value: "remote"),
                    URLQueryItem(name: "password", value: response.token)
                ]
            }
        }

        guard let url = components.url, isLoopbackStreamURL(url) else { return nil }
        return url
    }

    /// Confines the remote display tile to its loopback origin. Navigation to any other HTTP(S) origin
    /// or new window opens a separate OPad Web tile instead of navigating the stream away.
    static func decideNavigation(url: URL?, streamPort: Int, isMainFrame: Bool, isNewWindow: Bool) -> NavigationAction {
        guard let url else { return .cancel }
        if url.absoluteString == "about:blank" { return .allow }
        let scheme = url.scheme?.lowercased() ?? ""
        guard scheme == "http" || scheme == "https" else { return .cancel }
        if !isNewWindow, isLoopbackStreamURL(url), url.port == streamPort {
            return .allow
        }
        guard url.host != nil else { return .cancel }
        if isNewWindow || isMainFrame {
            return .openWebTile
        }
        return .cancel
    }

    /// Longest link a streamed app may hand over (xdg-open / Xpra open-url) before it is dropped.
    static let externalLinkLimit = 8 * 1024

    /// A link a streamed app opened (Xpra's open-url calls `window.open`, which the bridge posts here). Only a plain
    /// http or https URL with a host becomes a Web tile; file, javascript, data and every other scheme are dropped.
    static func externalLink(_ raw: Any?) -> URL? {
        guard let text = (raw as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty, text.utf8.count <= externalLinkLimit,
              text.unicodeScalars.allSatisfy({ $0.value > 0x20 && $0.value != 0x7F }),
              let url = URL(string: text),
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host, !host.isEmpty else { return nil }
        return url
    }
}

/// Builds safely shell-quoted SSH exec commands for `~/.local/bin/opad-gui-stream`.
enum RemoteDisplayCommandBuilder {
    static let remoteHelperPath = "$HOME/.local/bin/opad-gui-stream"
    static let remoteHelperRelativePath = ".local/bin/opad-gui-stream"

    static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    static func commandTokens(for raw: String) -> [String] {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let shellMeta = CharacterSet(charactersIn: "|&;<>()$`\\\"'*?[]#~=%")
        if trimmed.rangeOfCharacter(from: shellMeta) != nil {
            return ["sh", "-lc", trimmed]
        }
        return trimmed.split(whereSeparator: \.isWhitespace).map(String.init)
    }

    static func checkHelperCommand() -> String {
        "test -x \(remoteHelperPath) && printf ok"
    }

    static func startCommand(request: RemoteDisplayRequest, size: CGSize) -> String {
        var parts = [
            remoteHelperPath,
            "start",
            "--name", shellQuote(request.sessionName)
        ]
        if let backend = request.backend {
            parts += ["--backend", shellQuote(backend.rawValue)]
        }
        let width = max(320, Int(size.width.rounded()))
        let height = max(240, Int(size.height.rounded()))
        parts += ["--size", shellQuote("\(width)x\(height)")]
        parts.append("--")
        let tokens = commandTokens(for: request.command)
        parts += tokens.map(shellQuote)
        return parts.joined(separator: " ")
    }

    static func stopCommand(sessionName: String) -> String {
        "\(remoteHelperPath) stop --name \(shellQuote(GuiAppPreset.sessionName(from: sessionName)))"
    }

    static func resizeCommand(sessionName: String, size: CGSize) -> String {
        let width = max(320, Int(size.width.rounded()))
        let height = max(240, Int(size.height.rounded()))
        return "\(remoteHelperPath) resize --name \(shellQuote(GuiAppPreset.sessionName(from: sessionName))) --size \(shellQuote("\(width)x\(height)"))"
    }

    /// Puts an uploaded PNG on the session's X11 CLIPBOARD (`clip-image`); the path is relative to the home directory.
    static func clipImageCommand(sessionName: String, remotePath: String) -> String {
        "\(remoteHelperPath) clip-image --name \(shellQuote(GuiAppPreset.sessionName(from: sessionName))) --file \(shellQuote(remotePath))"
    }

    static func removeFileCommand(_ remotePath: String) -> String {
        "rm -f -- \(shellQuote(remotePath))"
    }

    static func statusCommand(sessionName: String? = nil) -> String {
        if let sessionName {
            return "\(remoteHelperPath) status --name \(shellQuote(GuiAppPreset.sessionName(from: sessionName)))"
        }
        return "\(remoteHelperPath) status"
    }
}

/// Maps USB HID Usage Page 0x07 key codes (as exposed by `UIKeyboardHIDUsage.rawValue`)
/// into standard W3C DOM `KeyboardEvent` `code`, `key`, and `keyCode` payloads.
struct RemoteHIDKeyPayload: Codable, Equatable, Sendable {
    var type: String
    var code: String
    var key: String
    var keyCode: Int
    var hidUsage: Int
    var ctrlKey: Bool
    var shiftKey: Bool
    var altKey: Bool
    var metaKey: Bool
    var isRepeat: Bool
}

enum RemoteHIDKeyMapper {
    struct Descriptor: Equatable, Sendable {
        var code: String
        var key: String
        var keyCode: Int
    }

    /// Pure mapping from USB HID usage ID (`UIKeyboardHIDUsage.rawValue`) to DOM KeyboardEvent descriptor.
    static func descriptor(forHIDUsage usage: Int, characters: String = "", shift: Bool = false) -> Descriptor? {
        // Letters A (0x04) ... Z (0x1D)
        if (0x04...0x1D).contains(usage) {
            let offset = usage - 0x04
            let upper = Character(UnicodeScalar(65 + offset)!)
            let lower = Character(UnicodeScalar(97 + offset)!)
            let resolvedKey: String
            if !characters.isEmpty, characters.count == 1, !characters.unicodeScalars.contains(where: { $0.value < 0x20 }) {
                resolvedKey = characters
            } else {
                resolvedKey = String(shift ? upper : lower)
            }
            return Descriptor(code: "Key\(upper)", key: resolvedKey, keyCode: 65 + offset)
        }
        // Digits 1 (0x1E) ... 9 (0x26), 0 (0x27)
        if (0x1E...0x26).contains(usage) {
            let digit = usage - 0x1E + 1
            let shifted = ["!", "@", "#", "$", "%", "^", "&", "*", "("][digit - 1]
            let fallback = shift ? shifted : String(digit)
            let resolved = (!characters.isEmpty && !characters.unicodeScalars.contains(where: { $0.value < 0x20 })) ? characters : fallback
            return Descriptor(code: "Digit\(digit)", key: resolved, keyCode: 48 + digit)
        }
        if usage == 0x27 {
            let fallback = shift ? ")" : "0"
            let resolved = (!characters.isEmpty && !characters.unicodeScalars.contains(where: { $0.value < 0x20 })) ? characters : fallback
            return Descriptor(code: "Digit0", key: resolved, keyCode: 48)
        }
        // Function keys F1 (0x3A) ... F12 (0x45)
        if (0x3A...0x45).contains(usage) {
            let num = usage - 0x3A + 1
            return Descriptor(code: "F\(num)", key: "F\(num)", keyCode: 111 + num)
        }

        switch usage {
        case 0x28: return Descriptor(code: "Enter", key: "Enter", keyCode: 13)
        case 0x29: return Descriptor(code: "Escape", key: "Escape", keyCode: 27)
        case 0x2A: return Descriptor(code: "Backspace", key: "Backspace", keyCode: 8)
        case 0x2B: return Descriptor(code: "Tab", key: "Tab", keyCode: 9)
        case 0x2C: return Descriptor(code: "Space", key: " ", keyCode: 32)
        case 0x2D: return Descriptor(code: "Minus", key: characters.isEmpty ? (shift ? "_" : "-") : characters, keyCode: 189)
        case 0x2E: return Descriptor(code: "Equal", key: characters.isEmpty ? (shift ? "+" : "=") : characters, keyCode: 187)
        case 0x2F: return Descriptor(code: "BracketLeft", key: characters.isEmpty ? (shift ? "{" : "[") : characters, keyCode: 219)
        case 0x30: return Descriptor(code: "BracketRight", key: characters.isEmpty ? (shift ? "}" : "]") : characters, keyCode: 221)
        case 0x31: return Descriptor(code: "Backslash", key: characters.isEmpty ? (shift ? "|" : "\\") : characters, keyCode: 220)
        case 0x33: return Descriptor(code: "Semicolon", key: characters.isEmpty ? (shift ? ":" : ";") : characters, keyCode: 186)
        case 0x34: return Descriptor(code: "Quote", key: characters.isEmpty ? (shift ? "\"" : "'") : characters, keyCode: 222)
        case 0x35: return Descriptor(code: "Backquote", key: characters.isEmpty ? (shift ? "~" : "`") : characters, keyCode: 192)
        case 0x36: return Descriptor(code: "Comma", key: characters.isEmpty ? (shift ? "<" : ",") : characters, keyCode: 188)
        case 0x37: return Descriptor(code: "Period", key: characters.isEmpty ? (shift ? ">" : ".") : characters, keyCode: 190)
        case 0x38: return Descriptor(code: "Slash", key: characters.isEmpty ? (shift ? "?" : "/") : characters, keyCode: 191)
        case 0x39: return Descriptor(code: "CapsLock", key: "CapsLock", keyCode: 20)
        case 0x49: return Descriptor(code: "Insert", key: "Insert", keyCode: 45)
        case 0x4A: return Descriptor(code: "Home", key: "Home", keyCode: 36)
        case 0x4B: return Descriptor(code: "PageUp", key: "PageUp", keyCode: 33)
        case 0x4C: return Descriptor(code: "Delete", key: "Delete", keyCode: 46)
        case 0x4D: return Descriptor(code: "End", key: "End", keyCode: 35)
        case 0x4E: return Descriptor(code: "PageDown", key: "PageDown", keyCode: 34)
        case 0x4F: return Descriptor(code: "ArrowRight", key: "ArrowRight", keyCode: 39)
        case 0x50: return Descriptor(code: "ArrowLeft", key: "ArrowLeft", keyCode: 37)
        case 0x51: return Descriptor(code: "ArrowDown", key: "ArrowDown", keyCode: 40)
        case 0x52: return Descriptor(code: "ArrowUp", key: "ArrowUp", keyCode: 38)
        case 0x58: return Descriptor(code: "NumpadEnter", key: "Enter", keyCode: 13)
        case 0xE0: return Descriptor(code: "ControlLeft", key: "Control", keyCode: 17)
        case 0xE1: return Descriptor(code: "ShiftLeft", key: "Shift", keyCode: 16)
        case 0xE2: return Descriptor(code: "AltLeft", key: "Alt", keyCode: 18)
        case 0xE3: return Descriptor(code: "MetaLeft", key: "Meta", keyCode: 91)
        case 0xE4: return Descriptor(code: "ControlRight", key: "Control", keyCode: 17)
        case 0xE5: return Descriptor(code: "ShiftRight", key: "Shift", keyCode: 16)
        case 0xE6: return Descriptor(code: "AltRight", key: "Alt", keyCode: 18)
        case 0xE7: return Descriptor(code: "MetaRight", key: "Meta", keyCode: 93)
        default:
            if !characters.isEmpty {
                return Descriptor(code: "Unidentified", key: characters, keyCode: 0)
            }
            return nil
        }
    }

    static func payload(type: String, hidUsage: Int, characters: String = "",
                        ctrl: Bool = false, shift: Bool = false, alt: Bool = false, meta: Bool = false,
                        isRepeat: Bool = false) -> RemoteHIDKeyPayload? {
        guard let desc = descriptor(forHIDUsage: hidUsage, characters: characters, shift: shift) else {
            return nil
        }
        return RemoteHIDKeyPayload(
            type: type,
            code: desc.code,
            key: desc.key,
            keyCode: desc.keyCode,
            hidUsage: hidUsage,
            ctrlKey: ctrl,
            shiftKey: shift,
            altKey: alt,
            metaKey: meta,
            isRepeat: isRepeat
        )
    }
}

/// Pure classifier deciding whether a hardware key event targets OPad or the focused remote Linux GUI app.
enum RemoteDisplayKeyRoute: Equatable, Sendable {
    case shell
    case remoteApp

    /// OPad intercepts leader chords and modal keys first; all other keys — including Escape,
    /// Cmd+C/V, Ctrl+[, Cmd+., and regular typing — go directly to the remote Linux GUI app.
    static func route(isPanelOpen: Bool, isLeaderChord: Bool) -> RemoteDisplayKeyRoute {
        if isPanelOpen || isLeaderChord { return .shell }
        return .remoteApp
    }
}


/// An image pasted into a remote display: uploaded under `~/.cache/opad-gui/<session>/`, then put on the session's
/// X11 CLIPBOARD by the host helper's `clip-image`, then pasted with Ctrl+V in the streamed app.
enum RemoteClipImage {
    static let maxBytes = 20 * 1024 * 1024
    static let root = ".cache/opad-gui"
    /// How long the host gets for the upload and for `clip-image`; a host that never answers frees the queue after it.
    static let timeout: TimeInterval = 15

    enum Outcome: Error, Equatable, Sendable {
        case pasted
        case noImage
        case tooLarge
        case notStreaming
        case helperOutdated
        case timedOut
        /// A newer paste was asked for while this one waited its turn; only the newest runs.
        case superseded
        case failed(String)
    }

    struct TimedOut: Error {}

    /// Runs `operation`, but gives up after `seconds` and throws `TimedOut` (the operation is cancelled). Unstructured
    /// on purpose: a task group would wait for a hung child that ignores cancellation, such as a stalled SSH channel.
    static func deadline<T: Sendable>(_ seconds: TimeInterval, _ operation: @escaping @Sendable () async throws -> T) async throws -> T {
        let once = Once<T>()
        return try await withCheckedThrowingContinuation { continuation in
            once.continuation = continuation
            let work = Task {
                do { once.finish(.success(try await operation())) } catch { once.finish(.failure(error)) }
            }
            let timer = Task {
                try? await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000))
                if !Task.isCancelled { once.finish(.failure(TimedOut())) }
            }
            once.hold(work: work, timer: timer)
        }
    }

    /// Resumes the continuation once; whichever side loses is cancelled.
    private final class Once<T>: @unchecked Sendable {
        private let lock = NSLock()
        private var done = false
        private var tasks: [Task<Void, Never>] = []
        var continuation: CheckedContinuation<T, Error>?

        func hold(work: Task<Void, Never>, timer: Task<Void, Never>) {
            let finished = lock.withLock { () -> Bool in
                if !done { tasks = [work, timer] }
                return done
            }
            if finished { work.cancel(); timer.cancel() }
        }

        func finish(_ result: Result<T, Error>) {
            let (c, losers) = lock.withLock { () -> (CheckedContinuation<T, Error>?, [Task<Void, Never>]) in
                guard !done else { return (nil, []) }
                done = true
                defer { continuation = nil; tasks = [] }
                return (continuation, tasks)
            }
            guard let c else { return }
            c.resume(with: result)
            losers.forEach { $0.cancel() }
        }
    }

    /// An image over `maxBytes` scaled down (keeping its shape) and re-encoded as PNG until it fits. nil when the data
    /// is not an image. Runs off the main thread: decoding and encoding a big picture takes a while.
    static func fitting(_ png: Data, maxBytes: Int = maxBytes) -> Data? {
        guard png.count > maxBytes else { return png }
        guard let source = CGImageSourceCreateWithData(png as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = props[kCGImagePropertyPixelWidth] as? Int, let height = props[kCGImagePropertyPixelHeight] as? Int
        else { return nil }
        var side = Double(max(width, height))
        var bytes = png.count
        for _ in 0..<8 {
            side = max(1, (side * (Double(maxBytes) / Double(bytes)).squareRoot() * 0.9).rounded(.down))
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: Int(side),
            ]
            guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
            let out = NSMutableData()
            guard let dest = CGImageDestinationCreateWithData(out, "public.png" as CFString, 1, nil) else { return nil }
            CGImageDestinationAddImage(dest, image, nil)
            guard CGImageDestinationFinalize(dest) else { return nil }
            if out.length <= maxBytes { return out as Data }
            bytes = out.length
        }
        return nil
    }

    /// The folders to create (mode 0700), outermost first, all relative to the home directory.
    static func directories(sessionName: String) -> [String] {
        [".cache", root, "\(root)/\(GuiAppPreset.sessionName(from: sessionName))"]
    }

    static func remotePath(sessionName: String, id: UUID = UUID()) -> String {
        "\(root)/\(GuiAppPreset.sessionName(from: sessionName))/clip-\(id.uuidString.lowercased()).png"
    }

    /// What the helper's answer means: `ok` once the clipboard is held; an old helper without `clip-image` says so.
    static func outcome(exitCode: Int, stdout: String, stderr: String) -> Outcome {
        if exitCode == 0, stdout.split(whereSeparator: \.isNewline).contains(where: { $0.trimmingCharacters(in: .whitespaces) == "ok" }) {
            return .pasted
        }
        if stderr.contains("unknown subcommand") { return .helperOutdated }
        let line = stderr.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.last { !$0.isEmpty }
        return .failed(line ?? "Host helper exited with status \(exitCode)")
    }

    static func message(_ outcome: Outcome) -> String? {
        switch outcome {
        case .pasted: return nil
        case .noImage: return "No image on the clipboard"
        case .tooLarge: return "Image is too large to paste (max 20 MB)"
        case .notStreaming: return "The remote display is not connected"
        case .helperOutdated: return "Reinstall the host helper to paste images"
        case .timedOut: return "Image paste timed out: the host did not answer in \(Int(timeout)) s"
        case .superseded: return nil
        case .failed(let why): return "Image paste failed: \(why)"
        }
    }
}

/// Reads the host helper's "no streaming backend" line so the error card can offer the install command as a Copy
/// button. The line looks like `no streaming backend installed on host — install one: A (note) | B | C`.
enum RemoteDisplayInstallHint {
    /// The install commands in the order the helper suggests them, notes in parentheses dropped.
    static func commands(from hint: String) -> [String] {
        guard let marker = ["install one:", "install:"].lazy.compactMap({ hint.range(of: $0, options: .caseInsensitive) }).first
        else { return [] }
        return hint[marker.upperBound...].components(separatedBy: " | ").map { option in
            var text = option
            while let open = text.range(of: " ("), let close = text.range(of: ")", range: open.upperBound..<text.endIndex) {
                text.removeSubrange(open.lowerBound..<close.upperBound)
            }
            return text.trimmingCharacters(in: .whitespaces)
        }.filter { !$0.isEmpty }
    }

    /// The error's first line, naming the host that failed.
    static func title(hostName: String, primary: String) -> String {
        let host = hostName.trimmingCharacters(in: .whitespaces)
        guard !host.isEmpty else { return primary }
        let onHost = primary.replacingOccurrences(of: "installed on host", with: "installed on \(host)")
        return onHost == primary ? "\(host): \(primary)" : onHost
    }
}

/// How a GUI launcher row prints its command: the program by name (`/home/u/.local/bin/notes --x` → `notes --x`),
/// and where it runs as a separate tag the row keeps whole.
enum GUILaunchRowText {
    static func command(_ command: String) -> String {
        let trimmed = command.trimmingCharacters(in: .whitespaces)
        let space = trimmed.firstIndex(where: \.isWhitespace) ?? trimmed.endIndex
        let program = String(trimmed[..<space])
        guard let name = program.components(separatedBy: "/").last, name != program, !name.isEmpty else { return trimmed }
        return String(name) + trimmed[space...]
    }

    static func tag(backend: String?, host: String?) -> String? {
        let parts = [backend, host].compactMap { $0 }.filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}
