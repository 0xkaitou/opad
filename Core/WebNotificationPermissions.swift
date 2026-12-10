import Foundation

/// Per-origin web notification choices: Allow or Block, remembered across reloads and relaunches like the mic and camera
/// (`WebMediaPermissionStore`). A site with no choice yet is asked; nothing is granted without asking.
final class WebNotificationPermissionStore {
    static let defaultsKey = "opad.webNotificationPermissions.v1"
    static let shared = WebNotificationPermissionStore()

    private let defaults: UserDefaults
    private let key: String
    /// origin -> "allow" | "deny"
    private var table: [String: String]

    init(defaults: UserDefaults = .standard, key: String = WebNotificationPermissionStore.defaultsKey) {
        self.defaults = defaults
        self.key = key
        table = (defaults.dictionary(forKey: key) as? [String: String]) ?? [:]
    }

    func decision(origin: String) -> WebMediaDecision? { table[origin].flatMap(WebMediaDecision.init(rawValue:)) }

    func setDecision(origin: String, decision: WebMediaDecision) {
        table[origin] = decision.rawValue
        defaults.set(table, forKey: key)
    }

    func clearAll() {
        table.removeAll()
        defaults.removeObject(forKey: key)
    }

    func origins() -> [String] { table.keys.sorted() }

    /// Map of origin -> page permission ("granted" | "denied") for synchronous `Notification.permission` pre-seeding at document start.
    func initialPageStates() -> [String: String] {
        var out: [String: String] = [:]
        for (origin, raw) in table {
            if let decision = WebMediaDecision(rawValue: raw) {
                out[origin] = WebNotificationPolicy.pageState(decision)
            }
        }
        return out
    }
}

/// What happens to each message from a page's notification shim (`WebNotificationMessage.shimScript`).
enum WebNotificationPolicy {
    enum Verdict: Equatable {
        /// Show it (or close it, or answer the page) now.
        case deliver
        /// Ignore it: a subframe (an ad or embed), an origin with no host, or a site the user blocked.
        case drop
        /// Ask the user to Allow or Block the site first.
        case ask
    }

    /// Only the top-level page of a tile may notify or ask; a frame inside it never can.
    static func verdict(for op: WebNotificationMessage.Op, isMainFrame: Bool, origin: String?,
                        stored: WebMediaDecision?) -> Verdict {
        guard isMainFrame, origin != nil else { return .drop }
        switch op {
        case .permission: return .deliver
        case .close: return stored == .allow ? .deliver : .drop
        case .show, .request:
            switch stored {
            case .allow?: return .deliver
            case .deny?: return .drop
            case nil: return .ask
            }
        }
    }

    /// `Notification.permission` as the page sees it.
    static func pageState(_ stored: WebMediaDecision?) -> String {
        switch stored {
        case .allow?: return "granted"
        case .deny?: return "denied"
        case nil: return "default"
        }
    }
}
