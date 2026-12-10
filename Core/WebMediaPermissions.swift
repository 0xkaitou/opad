import Foundation

/// What a web page is asking to capture.
enum WebMediaKind: String, Codable, Equatable {
    case microphone, camera, microphoneAndCamera

    /// Words for the prompt: "Allow host to use your <label>?"
    var label: String {
        switch self {
        case .microphone: return "microphone"
        case .camera: return "camera"
        case .microphoneAndCamera: return "camera and microphone"
        }
    }
}

enum WebMediaDecision: String, Codable, Equatable { case allow, deny }

/// Per-origin mic/camera choices that survive reloads and relaunches, so Hold-Space dictation asks once per site.
final class WebMediaPermissionStore {
    static let defaultsKey = "opad.webMediaPermissions.v1"
    static let shared = WebMediaPermissionStore()

    private let defaults: UserDefaults
    private let key: String
    /// origin -> ["microphone": "allow", "camera": "deny"]
    private var table: [String: [String: String]]

    init(defaults: UserDefaults = .standard, key: String = WebMediaPermissionStore.defaultsKey) {
        self.defaults = defaults
        self.key = key
        table = (defaults.dictionary(forKey: key) as? [String: [String: String]]) ?? [:]
    }

    /// protocol://host[:port], lowercase, default ports omitted. Nil for origins without a host (about:blank, file).
    static func originKey(scheme: String, host: String, port: Int?) -> String? {
        let scheme = scheme.lowercased()
        let host = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        guard !host.isEmpty, !scheme.isEmpty else { return nil }
        var key = "\(scheme)://\(host)"
        if let port, port > 0, !((scheme == "https" && port == 443) || (scheme == "http" && port == 80)) { key += ":\(port)" }
        return key
    }

    /// Host part of a key, for the prompt and the Shields row.
    static func displayHost(_ origin: String) -> String {
        origin.components(separatedBy: "://").last ?? origin
    }

    /// Decision for a request. A combined grant satisfies either half; separate mic + camera grants satisfy the
    /// combined request; any matching deny wins over an allow.
    func decision(origin: String, kind: WebMediaKind) -> WebMediaDecision? {
        guard let entry = table[origin] else { return nil }
        func stored(_ k: WebMediaKind) -> WebMediaDecision? { entry[k.rawValue].flatMap(WebMediaDecision.init(rawValue:)) }
        switch kind {
        case .microphone, .camera:
            let direct = stored(kind), both = stored(.microphoneAndCamera)
            if direct == .deny || both == .deny { return .deny }
            return direct ?? both
        case .microphoneAndCamera:
            if let both = stored(.microphoneAndCamera) { return both }
            let mic = stored(.microphone), cam = stored(.camera)
            if mic == .deny || cam == .deny { return .deny }
            if mic == .allow && cam == .allow { return .allow }
            return nil
        }
    }

    func setDecision(origin: String, kind: WebMediaKind, decision: WebMediaDecision) {
        table[origin, default: [:]][kind.rawValue] = decision.rawValue
        save()
    }

    func revoke(origin: String) {
        guard table.removeValue(forKey: origin) != nil else { return }
        save()
    }

    func clearAll() {
        table.removeAll()
        defaults.removeObject(forKey: key)
    }

    func grantedOrigins() -> [String] { table.keys.sorted() }
    func hasDecisions(origin: String) -> Bool { table[origin] != nil }

    private func save() { defaults.set(table, forKey: key) }
}

/// Answers each capture request exactly once: a remembered choice replies at once, otherwise the asker is shown
/// and its reply is forwarded (and remembered for "always").
enum WebMediaChoice { case always, once, deny }

struct WebMediaRequestResolver {
    let store: WebMediaPermissionStore

    /// `ask` receives a reply closure; extra calls to it are ignored, and if the asker drops it uncalled, the
    /// `abandoned` deny is delivered by `Guard` below.
    func resolve(origin: String?, kind: WebMediaKind, ask: (@escaping (WebMediaChoice) -> Void) -> Void,
                 reply: @escaping (Bool) -> Void) {
        let once = OnceReply(reply)
        guard let origin else { once.send(false); return }
        switch store.decision(origin: origin, kind: kind) {
        case .allow?: once.send(true); return
        case .deny?: once.send(false); return
        case nil: break
        }
        ask { [store] choice in
            switch choice {
            case .always: store.setDecision(origin: origin, kind: kind, decision: .allow); once.send(true)
            case .once: once.send(true)
            case .deny: once.send(false)
            }
        }
    }
}

/// Calls a reply exactly once; a deinit without a call replies deny so WebKit's handler never leaks.
final class OnceReply {
    private var handler: ((Bool) -> Void)?
    init(_ handler: @escaping (Bool) -> Void) { self.handler = handler }
    func send(_ value: Bool) {
        guard let h = handler else { return }
        handler = nil
        h(value)
    }
    deinit { send(false) }
}
