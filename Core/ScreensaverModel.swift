import Foundation

struct ScreensaverState: Equatable {
    static let preferenceKey = "screensaver.idleSeconds"
    /// Omarchy 4.6 `idle.screensaver` default (`shell/plugins/services/idle/Service.qml`).
    static let defaultIdleSeconds = 150
    /// Settings' "Idle screensaver" choices. Holds the 150 s default so a fresh install shows a selected segment (R22 C7).
    static let idleChoices: [(label: String, value: Int)] = [
        ("Off", 0), ("1 min", 60), ("2.5 min", 150), ("5 min", 300), ("10 min", 600), ("15 min", 900)
    ]

    /// Omarchy `logo.txt` / `branding/screensaver.txt`, verbatim (`omarchy-screensaver` renders it centred, no hint text).
    static let asciiLogo: [String] = [
        "                 ▄▄▄",
        " ▄█████▄    ▄███████████▄    ▄███████   ▄███████   ▄███████   ▄█   █▄    ▄█   █▄",
        "███   ███  ███   ███   ███  ███   ███  ███   ███  ███   ███  ███   ███  ███   ███",
        "███   ███  ███   ███   ███  ███   ███  ███   ███  ███   █▀   ███   ███  ███   ███",
        "███   ███  ███   ███   ███ ▄███▄▄▄███ ▄███▄▄▄██▀  ███       ▄███▄▄▄███▄ ███▄▄▄███",
        "███   ███  ███   ███   ███ ▀███▀▀▀███ ▀███▀▀▀▀    ███      ▀▀███▀▀▀███  ▀▀▀▀▀▀███",
        "███   ███  ███   ███   ███  ███   ███ ██████████  ███   █▄   ███   ███  ▄██   ███",
        "███   ███  ███   ███   ███  ███   ███  ███   ███  ███   ███  ███   ███  ███   ███",
        " ▀█████▀    ▀█   ███   █▀   ███   █▀   ███   ███  ███████▀   ███   █▀    ▀█████▀",
        "                                       ███   █▀"
    ]

    var idleSeconds: Int
    private(set) var isActive = false
    private(set) var lastActivity: Date

    init(idleSeconds: Int = Self.defaultIdleSeconds, now: Date = Date()) {
        self.idleSeconds = max(0, idleSeconds)
        self.lastActivity = now
    }

    @discardableResult
    mutating func recordActivity(at now: Date = Date()) -> Bool {
        lastActivity = now
        guard isActive else { return false }
        isActive = false
        return true
    }

    /// How long after a key wakes the saver (seen by the GCKeyboard monitor) its UIKit press is still taken as that key.
    static let wakeKeyWindow: TimeInterval = 0.5
    private(set) var wakeKeyAt: Date?

    /// A key went down, seen before the shell's key handler: wakes the saver like any activity and remembers the wake, so
    /// the same key's press can be swallowed when it reaches the handler (R22b p-N3).
    @discardableResult
    mutating func recordKeyActivity(at now: Date = Date()) -> Bool {
        if keyGraceHolds(at: now) { lastActivity = now; return false }
        let woke = recordActivity(at: now)
        if woke { wakeKeyAt = now }
        return woke
    }

    /// True once for the press of the key that just woke the saver; the mark is cleared either way.
    mutating func takeWakeKey(at now: Date = Date()) -> Bool {
        defer { wakeKeyAt = nil }
        guard let at = wakeKeyAt else { return false }
        return now.timeIntervalSince(at) >= 0 && now.timeIntervalSince(at) <= Self.wakeKeyWindow
    }

    /// R24g t-N1: a saver started on purpose (the Menu's Return, a palette pick) ignores key activity this long, so the
    /// very key that started it (its GCKeyboard echo, its repeat) never wakes it again a moment later.
    static let startGrace: TimeInterval = 0.5
    private(set) var startedAt: Date?

    /// True while a saver started on purpose is in its start grace: keys neither wake it nor reach the desk.
    func keyGraceHolds(at now: Date = Date()) -> Bool {
        guard isActive, let startedAt else { return false }
        let since = now.timeIntervalSince(startedAt)
        return since >= 0 && since < Self.startGrace
    }

    /// A key press reached the shell (UIKit): wakes like any activity, except inside the start grace.
    @discardableResult
    mutating func recordKeyPress(at now: Date = Date()) -> Bool {
        if keyGraceHolds(at: now) { lastActivity = now; return false }
        return recordActivity(at: now)
    }

    @discardableResult
    mutating func triggerNow(suppressed: Bool, at now: Date = Date()) -> Bool {
        guard !suppressed else { return false }
        isActive = true
        wakeKeyAt = nil
        startedAt = now
        return true
    }

    @discardableResult
    mutating func wake(at now: Date = Date()) -> Bool {
        recordActivity(at: now)
    }

    /// Evaluates the idle timeout.
    /// Returns true if the screensaver is active after evaluation.
    @discardableResult
    mutating func evaluate(at now: Date = Date(), suppressed: Bool) -> Bool {
        if isActive { return true }
        guard !suppressed, idleSeconds > 0 else { return false }
        if now.timeIntervalSince(lastActivity) >= TimeInterval(idleSeconds) {
            isActive = true
            wakeKeyAt = nil
            startedAt = nil
            return true
        }
        return false
    }
}
