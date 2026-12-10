import Foundation
import CoreGraphics

enum NotificationKind: String, Codable, Equatable {
    case info
    case bell
    case osc
    case ssh
    case warning
    case error
    case confirmation
}

/// A terminal BEL (`\x07`) only marks its workspace urgent by default: "Bell · Workspace N" toasts were spam.
/// Explicit app notifications (OSC 9 / OSC 777) are a separate path and always show.
enum TerminalBellPolicy {
    static let preferenceKey = "terminal.bellNotifications"
    static func notifies(_ defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: preferenceKey) as? Bool ?? false
    }
}

struct ToastNotification: Identifiable, Equatable {
    var id = UUID()
    var title: String
    var body: String?
    var kind: NotificationKind = .info
    var workspaceIndex: Int?
    /// Notifications sharing a key replace one another instead of stacking (upstream `omarchy-notification-send -r`).
    var replaceKey: String?
    /// Leading Nerd Font glyph (upstream `-g`).
    var glyph: String?
    /// Palette action run when the toast is tapped (upstream `omarchy-notification-send --exec`), via `WindowManager.run`.
    var action: String?
    /// Critical urgency (upstream `-u critical`): never expires on its own, stays until tapped or dismissed.
    var persistent = false
    var createdAt = Date()
    /// The app that sent it (a web page's host, `notify-send`, `omarchy-action`); nil for the shell's own notices.
    var app: String? = nil
    /// The shell's own notices are low urgency (5 s); apps default to normal (8 s).
    var urgency: NotificationUrgency = .low
    /// The lifetime the sender asked for, in milliseconds (`notify-send -t`); clamped by `NotificationDelivery`.
    var timeoutMs: Int? = nil
    /// Shown but never kept in the history (`notify-send -e`).
    var transient = false
    /// Cards with the same group key (else the same source, else the same app) collect into one deck.
    var groupKey: String? = nil
    /// Where it came from (a tile's id, `api`): one source's cards deck together and duplicates are dropped per source.
    var source: String? = nil
    /// The tile that raised it: a tap on the card brings that tile into sight.
    var sourceTile: UUID? = nil
    /// Raised by a Private tile: never kept in the history and never left on screen for an agent's capture.
    var isPrivate = false
    /// A one-time code found in it, offered as a one-tap Copy.
    var code: String? = nil

    /// A tap does something (runs an action, jumps to a workspace or a tile, or dismisses an app's card). The shell's
    /// toasts that only inform let taps fall through to the windows under them (R22b A4: the layout toast used to eat
    /// taps on the top-right titlebar buttons).
    var isActionable: Bool { action != nil || workspaceIndex != nil || sourceTile != nil || code != nil || app != nil }

    /// The deck the card joins.
    var deckKey: String { groupKey ?? source ?? app ?? id.uuidString }

    /// What makes two notifications the same one for the 2 s dedupe.
    var dedupeKey: String { [source ?? app ?? "", title, body ?? ""].joined(separator: "\u{1f}") }

    var summary: String {
        if let body, !body.isEmpty {
            return "\(title) · \(body)"
        }
        return title
    }
}

/// Where the toast stack sits. Mirrors upstream Omarchy 4.6 (`notifications/Delivery.js:deckMargins` + `Style.qml:gapsOut`):
/// hangs fixed in the top-right corner, clearing only the top bar when visible, never shifting with tiling/floating/scrolling windows.
enum NotificationStackLayout {
    /// Upstream `Style.gapsOut`: half of Hyprland's `general:gaps_out` (10 -> 5).
    static let edgeGap: CGFloat = 5
    /// Fixed top inset when the top bar is visible (`bar + edgeGap`, matching `Delivery.deckMargins`).
    static var topInset: CGFloat { topInset(barOnTop: true) }
    /// Fixed trailing inset (`edgeGap`, matching `Delivery.deckMargins` for top/bottom/hidden bar).
    static let trailingInset: CGFloat = edgeGap

    /// Upstream `Delivery.deckMargins`: clears the top bar only when it is visible on the top edge.
    static func topInset(barOnTop: Bool) -> CGFloat {
        (barOnTop ? ShellGeometry.waybarHeight : 0) + edgeGap
    }

    /// Notifications stay pinned in the top-right corner regardless of active tile geometry or layout mode.
    static func trailingInset(screenWidth: CGFloat, tiles: [CGRect]) -> CGFloat {
        trailingInset
    }
}

struct NotificationStackState: Equatable {
    static let maxVisible = 3
    static let maxHistory = 10
    static let defaultLifetime: TimeInterval = 5.0
    static let dndPreferenceKey = "notifications.dnd"

    private(set) var visible: [ToastNotification] = []
    private(set) var history: [ToastNotification] = []
    private(set) var replayQueue: [ToastNotification] = []
    var doNotDisturb = false

    init(doNotDisturb: Bool = false) {
        self.doNotDisturb = doNotDisturb
    }

    /// What happened to a posted notification.
    enum Outcome: Equatable {
        case shown(UUID)
        /// A card with the same replace key was updated in place (it keeps its id and its spot).
        case replaced(UUID)
        /// Held back (Do Not Disturb or fullscreen); still in the history.
        case quiet(String)
        /// The same source, title and body within `NotificationDelivery.dedupeWindow`.
        case duplicate

        var shownID: UUID? {
            switch self {
            case let .shown(id), let .replaced(id): return id
            case .quiet, .duplicate: return nil
            }
        }
    }

    /// When each notification was last seen, for the dedupe.
    private var recent: [String: Date] = [:]

    @discardableResult
    mutating func post(_ notification: ToastNotification, fullscreen: Bool = false) -> Bool {
        deliver(notification, fullscreen: fullscreen).shownID != nil
    }

    mutating func deliver(_ notification: ToastNotification, fullscreen: Bool = false) -> Outcome {
        let now = notification.createdAt
        recent = recent.filter { now.timeIntervalSince($0.value) < NotificationDelivery.dedupeWindow }
        if notification.replaceKey == nil, recent[notification.dedupeKey] != nil { return .duplicate }
        recent[notification.dedupeKey] = now

        var placed: UUID?
        if let key = notification.replaceKey {
            if let index = visible.firstIndex(where: { $0.replaceKey == key }) {
                var updated = notification
                updated.id = visible[index].id
                visible[index] = updated
                placed = updated.id
                visible.removeAll { $0.replaceKey == key && $0.id != updated.id }
            } else {
                visible.removeAll { $0.replaceKey == key }
            }
            history.removeAll { $0.replaceKey == key }
            replayQueue.removeAll { $0.replaceKey == key }
        }
        if !notification.transient && !notification.isPrivate {
            var kept = notification
            if let placed { kept.id = placed }
            history.insert(kept, at: 0)
            if history.count > Self.maxHistory {
                history = Array(history.prefix(Self.maxHistory))
            }
        }
        if let placed { return .replaced(placed) }
        if let reason = NotificationDelivery.quietReason(notification, doNotDisturb: doNotDisturb, fullscreen: fullscreen) {
            return .quiet(reason)
        }
        insertVisible(notification)
        return visible.contains { $0.id == notification.id } ? .shown(notification.id) : .duplicate
    }

    /// The visible card a sender's replace key points at (a page closing its `Notification`).
    func visibleID(replaceKey: String) -> UUID? { visible.first { $0.replaceKey == replaceKey }?.id }

    mutating func dismiss(id: UUID) {
        visible.removeAll { $0.id == id }
        drainReplayQueue()
    }

    mutating func dismissAll() {
        visible.removeAll()
        replayQueue.removeAll()
    }

    @discardableResult
    mutating func toggleDND() -> Bool {
        doNotDisturb.toggle()
        if doNotDisturb {
            visible.removeAll()
            replayQueue.removeAll()
        }
        return doNotDisturb
    }

    /// Replays up to the last 10 recorded notifications as a visible stack (up to 3 at a time),
    /// queuing the rest so each appears in order.
    @discardableResult
    mutating func replayLast(at now: Date = Date()) -> [ToastNotification] {
        guard !history.isEmpty else { return [] }
        let items = history.prefix(Self.maxHistory).map { original in
            ToastNotification(
                id: UUID(),
                title: original.title,
                body: original.body,
                kind: original.kind,
                workspaceIndex: original.workspaceIndex,
                createdAt: now,
                app: original.app,
                urgency: original.urgency,
                groupKey: original.groupKey,
                source: original.source,
                sourceTile: original.sourceTile,
                code: original.code
            )
        }
        visible = Array(items.prefix(Self.maxVisible))
        replayQueue = Array(items.dropFirst(Self.maxVisible))
        return visible
    }

    mutating func expire(olderThan cutoff: Date) -> [UUID] {
        let expired = visible.filter { !$0.persistent && $0.createdAt <= cutoff }.map(\.id)
        if !expired.isEmpty {
            visible.removeAll { expired.contains($0.id) }
            drainReplayQueue(at: Date())
        }
        return expired
    }

    /// Newest on top; at most `maxVisible` decks on screen (the shell's own notices are a deck each, so three cards),
    /// each holding at most `maxHistory` cards.
    private mutating func insertVisible(_ notification: ToastNotification) {
        visible.insert(notification, at: 0)
        var decks: [String: Int] = [:]
        visible = visible.filter { card in
            let key = card.deckKey
            if decks[key] == nil {
                guard decks.count < Self.maxVisible else { return false }
                decks[key] = 0
            }
            decks[key, default: 0] += 1
            return decks[key]! <= Self.maxHistory
        }
    }

    private mutating func drainReplayQueue(at now: Date = Date()) {
        while visible.count < Self.maxVisible, !replayQueue.isEmpty {
            var next = replayQueue.removeFirst()
            next.createdAt = now
            visible.append(next)
        }
    }
}

/// One desktop notification a terminal program asked for.
struct TerminalNotificationEvent: Equatable {
    var title: String
    var body: String?
    /// OSC 99 `u=` (0 low, 1 normal, 2 critical).
    var urgency: NotificationUrgency? = nil
    /// OSC 99 `i=`: a later notification with the same id replaces this one.
    var id: String? = nil
}

/// Streaming scanner for terminal OSC 9, OSC 777 and OSC 99 (kitty) desktop notification sequences.
/// Handles arbitrarily chunked SSH byte streams with BEL (`0x07`) or ST (`ESC \`) terminators.
struct TerminalNotificationScanner {
    private enum State {
        case ground
        case escape
        case osc
        case oscEscape
    }

    static let maxPayloadBytes = 4096

    private var state: State = .ground
    private var buffer: [UInt8] = []
    private var overflowed = false
    /// OSC 99 chunks (`d=0`) waiting for the one that completes them, by id.
    private var pending: [String: TerminalNotificationEvent] = [:]
    static let maxPending = 8

    mutating func feed(_ bytes: [UInt8]) -> [TerminalNotificationEvent] {
        var events: [TerminalNotificationEvent] = []
        for byte in bytes {
            switch state {
            case .ground:
                if byte == 0x1b { state = .escape }
            case .escape:
                if byte == 0x5d { // ']'
                    state = .osc
                    buffer.removeAll(keepingCapacity: true)
                    overflowed = false
                } else if byte == 0x1b {
                    state = .escape
                } else {
                    state = .ground
                }
            case .osc:
                if byte == 0x07 { // BEL
                    if !overflowed, let parsed = parse(buffer) { events.append(parsed) }
                    state = .ground
                    buffer.removeAll(keepingCapacity: true)
                } else if byte == 0x1b {
                    state = .oscEscape
                } else if buffer.count < Self.maxPayloadBytes {
                    buffer.append(byte)
                } else {
                    overflowed = true
                }
            case .oscEscape:
                if byte == 0x5c { // '\' -> ST
                    if !overflowed, let parsed = parse(buffer) { events.append(parsed) }
                    state = .ground
                    buffer.removeAll(keepingCapacity: true)
                } else if byte == 0x5d {
                    // New OSC sequence started without terminating previous one.
                    state = .osc
                    buffer.removeAll(keepingCapacity: true)
                    overflowed = false
                } else {
                    state = .ground
                    buffer.removeAll(keepingCapacity: true)
                }
            }
        }
        return events
    }

    private mutating func parse(_ payload: [UInt8]) -> TerminalNotificationEvent? {
        guard let raw = String(bytes: payload, encoding: .utf8) else { return nil }
        if raw.hasPrefix("9;") {
            let content = String(raw.dropFirst(2))
            // Ignore ConEmu/Windows Terminal progress sequences (OSC 9;4;...).
            if content.hasPrefix("4;") || content == "4" { return nil }
            let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            return TerminalNotificationEvent(title: trimmed)
        }
        if raw.hasPrefix("777;") {
            let rest = String(raw.dropFirst(4))
            let parts = rest.split(separator: ";", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
            guard parts.count >= 2, parts[0] == "notify" else { return nil }
            let title = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
            let body = parts.count >= 3 ? parts[2].trimmingCharacters(in: .whitespacesAndNewlines) : nil
            if title.isEmpty, (body ?? "").isEmpty { return nil }
            if title.isEmpty, let body { return TerminalNotificationEvent(title: body) }
            return TerminalNotificationEvent(title: title, body: (body?.isEmpty == false) ? body : nil)
        }
        if raw.hasPrefix("99;") { return parseKitty(String(raw.dropFirst(3))) }
        return nil
    }

    /// kitty's desktop notification protocol: `OSC 99 ; key=value:key=value ; payload`. `p=` says whether the payload
    /// is the title (the default) or the body, `e=1` that it is base64, `d=0` that more chunks follow under the same
    /// `i=` id, and `u=` the urgency. Other payload kinds (icons, buttons, queries, close) are ignored.
    private mutating func parseKitty(_ rest: String) -> TerminalNotificationEvent? {
        let parts = rest.split(separator: ";", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        var meta: [String: String] = [:]
        for pair in (parts.first ?? "").split(separator: ":") {
            let kv = pair.split(separator: "=", maxSplits: 1).map(String.init)
            if kv.count == 2 { meta[kv[0]] = kv[1] }
        }
        var payload = parts.count > 1 ? parts[1] : ""
        if meta["e"] == "1" {
            guard let data = Data(base64Encoded: payload), let decoded = String(data: data, encoding: .utf8) else { return nil }
            payload = decoded
        }
        let id = meta["i"] ?? ""
        var event = pending.removeValue(forKey: id) ?? TerminalNotificationEvent(title: "", id: id.isEmpty ? nil : id)
        switch meta["p"] ?? "title" {
        case "title": event.title += payload
        case "body": event.body = (event.body ?? "") + payload
        default: break
        }
        if let u = meta["u"].flatMap(Int.init) { event.urgency = NotificationUrgency(rawValue: max(0, min(2, u))) }
        if meta["d"] == "0" {
            if pending.count < Self.maxPending, event.title.utf8.count + (event.body?.utf8.count ?? 0) <= Self.maxPayloadBytes {
                pending[id] = event
            }
            return nil
        }
        event.title = event.title.trimmingCharacters(in: .whitespacesAndNewlines)
        event.body = event.body?.trimmingCharacters(in: .whitespacesAndNewlines)
        if event.body?.isEmpty == true { event.body = nil }
        if event.title.isEmpty {
            guard let body = event.body else { return nil }
            event.title = body
            event.body = nil
        }
        return event
    }
}
