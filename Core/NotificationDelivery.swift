import Foundation
import CoreGraphics

/// Notification urgency (freedesktop / `notify-send -u`): low, normal, critical.
enum NotificationUrgency: Int, Codable, Equatable, Sendable, Comparable {
    case low = 0, normal = 1, critical = 2
    static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
    static func parse(_ any: Any?) -> NotificationUrgency? {
        if let n = any as? Int { return NotificationUrgency(rawValue: max(0, min(2, n))) }
        switch (any as? String)?.trimmingCharacters(in: .whitespaces).lowercased() {
        case "low", "0": return .low
        case "normal", "1": return .normal
        case "critical", "high", "2": return .critical
        default: return nil
        }
    }
}

/// Who gets through Do Not Disturb and fullscreen, and how long a card stays (Omarchy 4.6 `Delivery.js` and
/// `Service.qml`).
enum NotificationDelivery {
    /// The shell's own actionable notices (`omarchy-notification-send`): always delivered.
    static let omarchyAction = "omarchy-action"
    /// `notify-send` from a script: delivered through quiet only at critical urgency.
    static let notifySend = "notify-send"

    /// Why a notification is held back, or nil to show it. An app's notification is silenced under Do Not Disturb or
    /// while a window is fullscreen, whatever urgency it claims (chat and web apps send critical too); the shell's own
    /// notices (no app) keep their old rule and are only silenced by Do Not Disturb.
    static func quietReason(_ n: ToastNotification, doNotDisturb: Bool, fullscreen: Bool) -> String? {
        if n.app == omarchyAction { return nil }
        if n.app == notifySend && n.urgency == .critical { return nil }
        if !(n.code ?? "").isEmpty { return nil }
        if doNotDisturb { return "dnd" }
        if fullscreen && n.app != nil { return "fullscreen" }
        return nil
    }

    static let lowMs = 5_000
    static let normalMs = 8_000
    static let maxMs = 30_000

    /// How long a card stays, in milliseconds; 0 waits until it is dismissed (critical or sticky).
    static func lifetimeMs(urgency: NotificationUrgency, sticky: Bool, requestedMs: Int?) -> Int {
        if urgency == .critical || sticky { return 0 }
        let base = urgency == .low ? lowMs : normalMs
        guard let requestedMs, requestedMs > 0 else { return base }
        return min(maxMs, max(base, requestedMs))
    }

    /// The same source, title and body within this many seconds is one notification.
    static let dedupeWindow: TimeInterval = 2
}

/// One-time codes in a notification ("Your verification code is 482 913"): found so the card can offer one-tap Copy.
enum OneTimeCode {
    private static let keywords = try! NSRegularExpression(
        pattern: #"\b(code|codes|verif\w*|otp|passcode|password|pin|2fa|two[- ]factor|one[- ]time|security|log ?in|sign[- ]?in|auth\w*|confirm\w*)\b"#,
        options: [.caseInsensitive])
    private static let digits = try! NSRegularExpression(pattern: #"(?<![\w.,/:-])(\d{3}[ -]\d{3}|\d{4,8})(?![\w,/:]|[.-]\d)"#)
    private static let prefixed = try! NSRegularExpression(pattern: #"\b[A-Z]-(\d{4,8})\b"#)

    /// The code in `text`, digits only, or nil. A number only counts beside a word like "code" or "verification".
    static func detect(_ text: String) -> String? {
        let range = NSRange(text.startIndex..., in: text)
        if let m = prefixed.firstMatch(in: text, range: range), let r = Range(m.range(at: 1), in: text) { return String(text[r]) }
        guard keywords.firstMatch(in: text, range: range) != nil else { return nil }
        for m in digits.matches(in: text, range: range) {
            guard let r = Range(m.range(at: 1), in: text) else { continue }
            let code = text[r].filter(\.isNumber)
            // A year or a time is not a code.
            if code.count == 4, let n = Int(code), (1900...2099).contains(n) { continue }
            return String(code)
        }
        return nil
    }

    static func detect(title: String, body: String?) -> String? {
        detect([title, body ?? ""].joined(separator: "\n"))
    }
}

/// Cards from one source collect into a deck (Omarchy 4.6 `Layout.js`): newest on top, the ones behind peeking out
/// below it until the deck is opened.
enum NotificationDeckLayout {
    static let baseWidth: CGFloat = 380
    static let minWidth: CGFloat = 160
    static let maxWidth: CGFloat = 560
    // Collapsed.
    static let peek: CGFloat = 10
    static let shrink: CGFloat = 0.035
    static let visibleBehind = 3
    static let fade: Double = 0.55
    // Expanded.
    static let gap: CGFloat = 6
    static let deckGap: CGFloat = 12
    // Motion (Omarchy 4.6 notifications/Service.qml:469-474): a card drops 24 pt into place over 250 ms
    // (`arriveDuration`, Style.easeOut) and rises 24 pt away over 200 ms (`leaveDuration`). Reduce Motion: no travel.
    static let arrivalTravel: CGFloat = 24
    static let arriveMilliseconds = 250
    static let leaveMilliseconds = 200
    static func travel(motion: Bool) -> CGFloat { motion ? arrivalTravel : 0 }

    static func width(_ requested: CGFloat? = nil) -> CGFloat { min(maxWidth, max(minWidth, requested ?? baseWidth)) }

    struct Deck: Equatable, Identifiable {
        var key: String
        var cards: [ToastNotification]
        var id: String { key }
    }

    /// Decks in order of their newest card; cards newest first (the stack keeps `visible` newest first).
    static func decks(_ visible: [ToastNotification]) -> [Deck] {
        var order: [String] = []
        var byKey: [String: [ToastNotification]] = [:]
        for card in visible {
            let key = card.deckKey
            if byKey[key] == nil { order.append(key) }
            byKey[key, default: []].append(card)
        }
        return order.map { Deck(key: $0, cards: byKey[$0] ?? []) }
    }

    struct Placement: Equatable {
        var offset: CGFloat
        var scale: CGFloat
        var opacity: Double
    }

    /// Where card `index` of a collapsed deck sits (0 is the top card). Cards past `visibleBehind` are hidden.
    static func collapsed(_ index: Int) -> Placement {
        guard index > 0 else { return Placement(offset: 0, scale: 1, opacity: 1) }
        guard index <= visibleBehind else { return Placement(offset: CGFloat(visibleBehind) * peek, scale: 1 - CGFloat(visibleBehind) * shrink, opacity: 0) }
        return Placement(offset: CGFloat(index) * peek, scale: 1 - CGFloat(index) * shrink, opacity: pow(fade, Double(index)))
    }

    /// The extra height a collapsed deck of `count` cards takes below its top card.
    static func collapsedTail(_ count: Int) -> CGFloat { CGFloat(min(max(count - 1, 0), visibleBehind)) * peek }
}

/// A countdown that can be held (hover or touch) and picks up where it stopped.
struct NotificationCountdown: Equatable {
    var total: TimeInterval
    var remaining: TimeInterval
    var resumedAt: Date?

    init(total: TimeInterval, start: Date) {
        self.total = total
        self.remaining = total
        self.resumedAt = start
    }

    var isPaused: Bool { resumedAt == nil }

    func left(at now: Date) -> TimeInterval {
        guard let resumedAt else { return remaining }
        return max(0, remaining - now.timeIntervalSince(resumedAt))
    }

    /// 1 when full, 0 when spent.
    func fraction(at now: Date) -> Double { total > 0 ? left(at: now) / total : 0 }

    mutating func pause(at now: Date) {
        guard resumedAt != nil else { return }
        remaining = left(at: now)
        resumedAt = nil
    }

    mutating func resume(at now: Date) {
        guard resumedAt == nil else { return }
        resumedAt = now
    }
}

/// Pure lifecycle event emitted by an embedded agent (e.g., Codex) for shell notification routing.
enum AgentNotificationEvent: Equatable, Sendable {
    case turnCompleted(summary: String?)
    case turnFailed(error: String)
    case needsAuth
}

/// Pure, unit-tested routing & copy rules for embedded agent notifications.
/// Suppresses redundant toasts when the user is already focused on that agent tile on the active workspace,
/// highlights the tile's workspace in the Waybar (`urgent`) when on another workspace, and strips markdown
/// noise down to a clean single-line summary.
enum AgentNotificationPolicy {
    struct Decision: Equatable, Sendable {
        var shouldNotify: Bool
        var markUrgent: Bool
        var title: String
        var body: String?
        var kind: NotificationKind
        var urgency: NotificationUrgency
    }

    static func shouldNotify(
        tileWorkspace: Int?,
        activeWorkspace: Int,
        focusedTileID: UUID?,
        tileID: UUID,
        hasActivePanel: Bool
    ) -> Bool {
        tileWorkspace != activeWorkspace || focusedTileID != tileID || hasActivePanel
    }

    static func shouldMarkUrgent(tileWorkspace: Int?, activeWorkspace: Int) -> Bool {
        guard let ws = tileWorkspace, (0..<9).contains(ws) else { return false }
        return ws != activeWorkspace
    }

    static func condenseBody(_ raw: String?, maxLength: Int = 120) -> String? {
        guard let raw else { return nil }
        var lines: [String] = []
        for rawLine in raw.components(separatedBy: .newlines) {
            var line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty { continue }
            if line.hasPrefix("```") { continue }
            while line.hasPrefix("#") { line.removeFirst() }
            while line.hasPrefix(">") { line.removeFirst() }
            if line.hasPrefix("- ") || line.hasPrefix("* ") { line.removeFirst(2) }
            line = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if !line.isEmpty { lines.append(line) }
        }
        var text = lines.joined(separator: " ")
        // Strip markdown links `[label](url)` -> `label`
        if let linkRegex = try? NSRegularExpression(pattern: #"\[([^\]]+)\]\([^\)]+\)"#) {
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            text = linkRegex.stringByReplacingMatches(in: text, range: range, withTemplate: "$1")
        }
        // Strip inline code ticks & emphasis markers
        text = text.replacingOccurrences(of: "`", with: "")
            .replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "__", with: "")
        // Collapse repeated whitespace
        let collapsed = text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        guard !collapsed.isEmpty else { return nil }
        let limit = max(8, maxLength)
        if collapsed.count <= limit { return collapsed }
        return String(collapsed.prefix(limit - 1)).trimmingCharacters(in: .whitespaces) + "…"
    }

    static func evaluate(
        agent: String,
        event: AgentNotificationEvent,
        tileWorkspace: Int?,
        activeWorkspace: Int,
        focusedTileID: UUID?,
        tileID: UUID,
        hasActivePanel: Bool,
        wasCancelled: Bool = false
    ) -> Decision {
        let title: String
        let body: String?
        let kind: NotificationKind
        switch event {
        case .turnCompleted(let summary):
            title = "\(agent) finished"
            if let clean = condenseBody(summary) {
                body = clean
            } else if let ws = tileWorkspace, (0..<9).contains(ws) {
                body = "Ready on Workspace \(ws + 1)"
            } else {
                body = "Ready"
            }
            kind = .confirmation
        case .turnFailed(let error):
            title = "\(agent) hit an error"
            body = condenseBody(error) ?? "Turn failed"
            kind = .error
        case .needsAuth:
            title = "\(agent) needs sign-in"
            body = "Open \(agent) to finish login"
            kind = .warning
        }

        guard !wasCancelled else {
            return Decision(shouldNotify: false, markUrgent: false, title: title, body: body, kind: kind, urgency: .normal)
        }
        let notify = shouldNotify(
            tileWorkspace: tileWorkspace,
            activeWorkspace: activeWorkspace,
            focusedTileID: focusedTileID,
            tileID: tileID,
            hasActivePanel: hasActivePanel
        )
        let urgent = notify && shouldMarkUrgent(tileWorkspace: tileWorkspace, activeWorkspace: activeWorkspace)
        return Decision(shouldNotify: notify, markUrgent: urgent, title: title, body: body, kind: kind, urgency: .normal)
    }
}

/// A checked `POST /v1/notify` body (the fields of `notify-send` / `omarchy-notification-send`).
struct NotifyRequest: Equatable, Sendable {
    var app: String?
    var summary: String
    var body: String?
    var urgency: NotificationUrgency = .normal
    var sticky = false
    var transient = false
    var timeoutMs: Int?
    var replacesId: String?
    var groupKey: String?
    var glyph: String?
    /// Optional 1-based workspace number (1..9) to jump to when the toast is tapped.
    var workspace: Int? = nil
    /// Optional tile UUID to reveal and focus when the toast is tapped.
    var tile: UUID? = nil

    /// Zero-based workspace index (`0..<9`) corresponding to `workspace`.
    var workspaceIndex: Int? { workspace.map { $0 - 1 } }

    static func parse(_ object: [String: Any]) -> Result<NotifyRequest, ControlAction.Bad> {
        func str(_ k: String) -> String? {
            guard let s = (object[k] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else {
                if let n = object[k] as? Int { return String(n) }
                return nil
            }
            return s
        }
        guard let summary = str("summary") ?? str("title") else { return .failure(.init(message: "summary is required")) }
        var out = NotifyRequest(summary: String(summary.prefix(200)))
        out.app = str("app").map { String($0.prefix(60)) }
        out.body = str("body").map { String($0.prefix(1000)) }
        if let rawU = object["urgency"], !(rawU is NSNull) {
            guard let u = NotificationUrgency.parse(rawU) else { return .failure(.init(message: "urgency must be low, normal or critical (0, 1, 2)")) }
            out.urgency = u
        }
        out.sticky = object["sticky"] as? Bool ?? false
        out.transient = object["transient"] as? Bool ?? false
        if let t = object["timeout"], !(t is NSNull) {
            guard let ms = (t as? Int) ?? (t as? Double).map({ Int($0) }), ms >= 0 else { return .failure(.init(message: "timeout must be milliseconds, 0 or more")) }
            out.timeoutMs = ms
        }
        out.replacesId = str("replacesId").map { String($0.prefix(100)) }
        out.groupKey = str("groupKey").map { String($0.prefix(100)) }
        if let g = str("glyph") {
            guard g.count <= 2 else { return .failure(.init(message: "glyph must be one character")) }
            out.glyph = g
        }
        if let rawWS = object["workspace"], !(rawWS is NSNull) {
            let wsNum: Int?
            if let n = rawWS as? Int {
                wsNum = n
            } else if let s = rawWS as? String, let n = Int(s.trimmingCharacters(in: .whitespacesAndNewlines)) {
                wsNum = n
            } else {
                wsNum = nil
            }
            guard let ws = wsNum, (1...9).contains(ws) else {
                return .failure(.init(message: "workspace must be 1..9"))
            }
            out.workspace = ws
        }
        if let rawTile = object["tile"], !(rawTile is NSNull) {
            guard let rawStr = (rawTile as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  let parsedTile = UUID(uuidString: rawStr) else {
                return .failure(.init(message: "tile must be a valid UUID"))
            }
            out.tile = parsedTile
        }
        return .success(out)
    }
}

/// A web page's `Notification` (or a service worker's `showNotification`), as the page shim posts it.
struct WebNotificationMessage: Equatable {
    /// `permission`: the page reads `Notification.permission`; `request`: it calls `requestPermission()`.
    enum Op: String { case show, close, permission, request }
    var op: Op
    var title: String
    var body: String?
    /// The page's `tag`: a later notification with the same tag replaces this one, and `close()` removes it.
    var tag: String?
    /// `requireInteraction`: stays until dismissed.
    var sticky = false

    static let handlerName = "opadNotify"

    static func parse(_ body: Any) -> WebNotificationMessage? {
        guard let object = body as? [String: Any], let op = (object["op"] as? String).flatMap(Op.init) else { return nil }
        func text(_ key: String, _ limit: Int) -> String? {
            guard let s = (object[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else { return nil }
            return String(s.prefix(limit))
        }
        if op == .permission || op == .request { return WebNotificationMessage(op: op, title: "") }
        let tag = text("tag", 100)
        if op == .close { return tag.map { WebNotificationMessage(op: .close, title: "", tag: $0) } }
        let title = text("title", 200)
        let body = text("body", 1000)
        guard let shown = title ?? body else { return nil }
        return WebNotificationMessage(op: .show, title: shown, body: title == nil ? nil : body, tag: tag,
                                      sticky: object["sticky"] as? Bool ?? false)
    }

    /// The app name a page's card carries: its host without `www.`.
    static func appName(host: String?) -> String {
        guard var host = host?.lowercased(), !host.isEmpty else { return "web" }
        if host.hasPrefix("www.") { host.removeFirst(4) }
        return host
    }

    /// Page-world shim: `window.Notification` (its permission, `requestPermission`, the constructor, `close`) and
    /// `ServiceWorkerRegistration.showNotification`, all posting to the `opadNotify` handler, which replies with the
    /// site's permission ("granted", "denied" or "default"; see `WebNotificationPolicy`). Nothing is granted silently.
    static var shimScript: String { shimScript(initialPermissions: [:]) }

    /// Builds the page-world notification shim with stored per-origin permission states pre-seeded synchronously,
    /// so pages checking `Notification.permission === 'granted'` during initial script execution see the stored choice immediately.
    static func shimScript(initialPermissions: [String: String]) -> String {
        let jsonData = (try? JSONSerialization.data(withJSONObject: initialPermissions, options: [.sortedKeys])) ?? Data("{}".utf8)
        let json = String(decoding: jsonData, as: UTF8.self).replacingOccurrences(of: "<", with: #"\u003c"#)
        return """
    (() => {
      if (window.__opadNotificationShim) return;
      Object.defineProperty(window, '__opadNotificationShim', { value: true });
      const initial = \(json);
      const originKey = (window.location && typeof window.location.origin === 'string') ? window.location.origin.toLowerCase() : '';
      const seeded = (originKey && Object.prototype.hasOwnProperty.call(initial, originKey)) ? initial[originKey] : 'default';
      let state = (seeded === 'granted' || seeded === 'denied') ? seeded : 'default';
      const ask = (message) => {
        try {
          const reply = window.webkit.messageHandlers.opadNotify.postMessage(message);
          return Promise.resolve(reply).then((s) => { if (s === 'granted' || s === 'denied' || s === 'default') state = s; return state; },
                                             () => state);
        } catch (error) { return Promise.resolve(state); }
      };
      ask({ op: 'permission' });
      const text = (value) => (value === undefined || value === null) ? '' : String(value).slice(0, 1000);
      const fire = (target, name) => {
        const event = new Event(name);
        target.dispatchEvent(event);
        const handler = target['on' + name];
        if (typeof handler === 'function') handler.call(target, event);
      };
      class OPadNotification extends EventTarget {
        constructor(title, options) {
          super();
          if (title === undefined) throw new TypeError("Failed to construct 'Notification': 1 argument required.");
          options = options || {};
          this.title = text(title);
          this.body = text(options.body);
          this.tag = text(options.tag);
          this.data = options.data === undefined ? null : options.data;
          this.icon = text(options.icon);
          this.silent = !!options.silent;
          this.requireInteraction = !!options.requireInteraction;
          this.onclick = null; this.onshow = null; this.onclose = null; this.onerror = null;
          if (state === 'denied') { setTimeout(() => fire(this, 'error'), 0); return; }
          ask({ op: 'show', title: this.title, body: this.body, tag: this.tag, sticky: this.requireInteraction })
            .then((s) => fire(this, s === 'granted' ? 'show' : 'error'));
        }
        close() {
          ask({ op: 'close', tag: this.tag });
          setTimeout(() => fire(this, 'close'), 0);
        }
        static get permission() { return state; }
        static get maxActions() { return 0; }
        static requestPermission(callback) {
          return ask({ op: 'request' }).then((s) => {
            if (typeof callback === 'function') callback(s);
            return s;
          });
        }
      }
      Object.defineProperty(window, 'Notification', { value: OPadNotification, writable: true, configurable: true });
      if (window.ServiceWorkerRegistration) {
        ServiceWorkerRegistration.prototype.showNotification = function (title, options) {
          options = options || {};
          return ask({ op: 'show', title: text(title), body: text(options.body), tag: text(options.tag), sticky: !!options.requireInteraction })
            .then((s) => { if (s !== 'granted') throw new TypeError('No permission to show notifications.'); });
        };
        ServiceWorkerRegistration.prototype.getNotifications = function () { return Promise.resolve([]); };
      }
      if (navigator.permissions && navigator.permissions.query) {
        const query = navigator.permissions.query.bind(navigator.permissions);
        navigator.permissions.query = (descriptor) => (descriptor && descriptor.name === 'notifications')
          ? Promise.resolve({ name: 'notifications', state: state === 'default' ? 'prompt' : state, onchange: null,
                              addEventListener() {}, removeEventListener() {}, dispatchEvent() { return false; } })
          : query(descriptor);
      }
    })();
    """
    }
}
