import Foundation

/// Lock screen state machine (Omarchy 4.6 `shell/plugins/lock`). Pure and platform-neutral: the platform shell turns
/// `LockEffect`s into a biometric prompt or a PIN check and feeds the answer back. No UIKit, no LocalAuthentication.

/// `wm.lock` in the config file. All optional; with nothing configured the lock is a quick-unlock screen (tap / any key).
struct LockConfig: Codable, Equatable {
    /// Idle minutes before auto-lock. Nil or 0 = never.
    var afterMinutes: Int?
    /// Offer Face ID / Touch ID (device passcode as its fallback). Default true when the device can do it.
    var biometric: Bool?
    /// Lock when the screensaver wakes. Default false.
    var lockOnScreensaverWake: Bool?
    /// Optional PIN, stored as salted SHA-256 hex (never the PIN itself). Both set together.
    var pinHash: String?
    var pinSalt: String?
    /// Digits in the PIN, so the lock can submit as soon as that many are typed (upstream has no Enter on a PIN pad).
    /// Not secret beyond what the masked dots already show. Nil for a PIN saved before this existed: Return submits.
    var pinLength: Int?
    var pinConfigured: Bool { !(pinHash ?? "").isEmpty && !(pinSalt ?? "").isEmpty }
}

enum LockMethod: String, Codable, Equatable { case quick, biometric, pin }

enum LockPhase: String, Codable, Equatable { case unlocked, locked, checking, failed }

enum LockEffect: Equatable {
    case none
    case requestBiometric
    case verifyPIN(String)
    case unlocked
}

struct LockScreenState: Equatable {
    /// Upstream shake: four swings that die down, 250 ms in all (x offset, duration ms).
    static let shake: [(x: Double, ms: Int)] = [(-14, 45), (12, 65), (-8, 55), (4, 45), (0, 40)]
    static let maxAttempts = 5
    static let cooldownSeconds: TimeInterval = 30

    private(set) var phase: LockPhase = .unlocked
    private(set) var text = ""
    private(set) var failedAttempts = 0
    private(set) var message = ""
    private(set) var cooldownUntil: Date?
    private(set) var methods: [LockMethod] = [.quick]
    private(set) var pinLength: Int?

    var isLocked: Bool { phase != .unlocked }
    /// True while hotkeys, gestures, control commands and keystrokes must not reach the tiles underneath.
    var blocksInput: Bool { isLocked }
    var pinRequired: Bool { methods.contains(.pin) }
    var checking: Bool { phase == .checking }

    /// Methods in the order they are offered. Biometric only when asked for and the device can do it; PIN when set;
    /// otherwise quick unlock, so nothing is gated unless the owner configured it.
    static func methods(config: LockConfig?, biometricAvailable: Bool) -> [LockMethod] {
        var out: [LockMethod] = []
        if (config?.biometric ?? true) && biometricAvailable && (config?.pinConfigured == true || config?.biometric == true) { out.append(.biometric) }
        if config?.pinConfigured == true { out.append(.pin) }
        return out.isEmpty ? [.quick] : out
    }

    /// Empty-field hint (upstream "Enter password").
    var placeholder: String {
        if phase == .checking { return "Checking…" }
        if !message.isEmpty { return message }
        if pinRequired { return "Enter PIN" }
        if methods.contains(.biometric) { return "Tap to unlock" }
        return "Tap to unlock"
    }

    mutating func lock(config: LockConfig?, biometricAvailable: Bool) {
        methods = Self.methods(config: config, biometricAvailable: biometricAvailable)
        pinLength = config?.pinConfigured == true ? config?.pinLength.flatMap { $0 > 0 ? $0 : nil } : nil
        phase = .locked
        text = ""
        message = ""
        failedAttempts = 0
        cooldownUntil = nil
    }

    /// Field edits. Clears a failure message; ignored while checking or unlocked. PIN digits only, up to 12.
    mutating func edit(_ new: String) {
        guard phase == .locked || phase == .failed else { return }
        text = String(new.filter(\.isNumber).prefix(12))
        if !text.isEmpty, phase == .failed { phase = .locked; message = "" }
    }

    /// Escape / Ctrl+U.
    mutating func clear() { if phase == .locked || phase == .failed { text = "" } }

    /// One PIN digit from the keypad or a hardware key. Submits on its own once the PIN's length is reached.
    mutating func type(_ digit: Character, now: Date = Date()) -> LockEffect {
        guard pinRequired, digit.isASCII, digit.isNumber else { return .none }
        edit(text + String(digit))
        return shouldAutoSubmit ? submit(now: now) : .none
    }

    mutating func backspace() { if phase == .locked || phase == .failed, !text.isEmpty { text.removeLast() } }

    /// True when the typed PIN has the stored PIN's length.
    var shouldAutoSubmit: Bool { pinRequired && (phase == .locked || phase == .failed) && pinLength.map { text.count == $0 } == true }

    /// Quick and biometric locks never take focus or show a keypad: one tap or key unlocks (or starts Face ID).
    var showsKeypad: Bool { pinRequired }

    /// Tap or key press on the lock screen: quick unlock, or start the biometric prompt.
    mutating func activate() -> LockEffect {
        guard phase == .locked || phase == .failed else { return .none }
        if methods.contains(.biometric) { phase = .checking; return .requestBiometric }
        if methods == [.quick] { return unlock() }
        return .none
    }

    /// Return key with a PIN in the field.
    mutating func submit(now: Date = Date()) -> LockEffect {
        guard (phase == .locked || phase == .failed), pinRequired, !text.isEmpty else { return .none }
        if let until = cooldownUntil, until > now {
            message = "Try again in \(Int(until.timeIntervalSince(now).rounded(.up)))s"
            phase = .failed; text = ""
            return .none
        }
        let pin = text
        text = ""
        phase = .checking
        return .verifyPIN(pin)
    }

    /// `cancelled` (the owner dismissed the sheet) returns to the lock without counting a failure.
    mutating func biometricResult(success: Bool, cancelled: Bool = false) -> LockEffect {
        guard phase == .checking else { return .none }
        if success { return unlock() }
        if cancelled { phase = .locked; return .none }
        return fail(message: "Not recognised", now: Date())
    }

    mutating func pinResult(success: Bool, now: Date = Date()) -> LockEffect {
        guard phase == .checking else { return .none }
        return success ? unlock() : fail(message: "Wrong PIN", now: now)
    }

    private mutating func unlock() -> LockEffect {
        phase = .unlocked; text = ""; message = ""; failedAttempts = 0; cooldownUntil = nil
        return .unlocked
    }

    private mutating func fail(message: String, now: Date) -> LockEffect {
        failedAttempts += 1
        phase = .failed
        self.message = message
        if failedAttempts % Self.maxAttempts == 0 { cooldownUntil = now.addingTimeInterval(Self.cooldownSeconds) }
        return .none
    }
}

/// A hardware key while locked, reduced to what the lock cares about.
enum LockKeyInput: Equatable {
    case returnKey, escape, backspace
    case character(String, control: Bool)
    case other
}

/// What the lock does with a hardware key, routed by the shell key handler (not a hidden text field).
enum LockKeyAction: Equatable {
    case digit(Character), backspace, submit, clear, activate, ignore

    static func route(_ key: LockKeyInput, pinRequired: Bool) -> LockKeyAction {
        guard pinRequired else {
            // Quick / biometric: any key unlocks or starts the prompt, like a tap.
            return .activate
        }
        switch key {
        case .returnKey: return .submit
        case .escape: return .clear
        case .backspace: return .backspace
        case let .character(text, control):
            if control { return text.lowercased() == "u" ? .clear : .ignore }
            if text.count == 1, let c = text.first, c.isASCII, c.isNumber { return .digit(c) }
            return .ignore
        case .other: return .ignore
        }
    }
}

/// The touch PIN pad: a 3x4 grid of digits with backspace and enter (sharp 0 px, theme colours).
enum LockKeypad {
    enum Key: Equatable, Hashable { case digit(Character), backspace, enter }
    static let rows: [[Key]] = [
        [.digit("1"), .digit("2"), .digit("3")],
        [.digit("4"), .digit("5"), .digit("6")],
        [.digit("7"), .digit("8"), .digit("9")],
        [.backspace, .digit("0"), .enter],
    ]
    /// nf-md-backspace_outline, nf-md-keyboard_return.
    static let backspaceGlyph = "\u{F0B5C}", enterGlyph = "\u{F0311}"
    static let keySize: CGFloat = 72, spacing: CGFloat = 8
}

enum LockIdle {
    /// Auto-lock after `afterMinutes` idle (nil / 0 = off). Never fires while already locked.
    static func shouldLock(lastActivity: Date, now: Date, afterMinutes: Int?, alreadyLocked: Bool) -> Bool {
        guard !alreadyLocked, let m = afterMinutes, m > 0 else { return false }
        return now.timeIntervalSince(lastActivity) >= TimeInterval(m * 60)
    }
}

/// PIN hashing contract (implemented per platform): `hex(SHA256(salt + ":" + pin))`.
enum LockPIN {
    static func message(salt: String, pin: String) -> String { salt + ":" + pin }
}

/// Settings PIN rules: 4 to 12 ASCII digits, typed twice. Returns the problem to show, or nil when the PIN can be saved.
enum LockPINPolicy {
    static let minLength = 4, maxLength = 12
    static func problem(pin: String, confirm: String) -> String? {
        guard !pin.isEmpty, pin.allSatisfy({ $0.isASCII && $0.isNumber }) else { return "PIN must be digits only" }
        guard (minLength...maxLength).contains(pin.count) else { return "PIN must be \(minLength)-\(maxLength) digits" }
        guard pin == confirm else { return "PINs do not match" }
        return nil
    }
    static func status(_ config: LockConfig?) -> String {
        guard let config, config.pinConfigured else { return "No PIN · tap or any key unlocks" }
        return config.pinLength.map { "\($0)-digit PIN set" } ?? "PIN set"
    }
}

/// The window's set of keys whose down-press it already acted on (so auto-repeat and the matching key-up are swallowed).
/// R22 C1: while the lock is up it owns every press, so the lock chord's own key-up used to be eaten before it could clear
/// its key here; the next ⌥⌃Q then looked like a repeat and was skipped (every second lock dropped). The set is now
/// emptied whenever the lock goes up or down, and key-ups always clear their key, locked or not.
struct HeldChordKeys<Key: Hashable> {
    private(set) var keys = Set<Key>()
    private var lastSeenLocked = false

    /// Call at the top of every key event with the lock's current state; a change either way forgets every held key.
    mutating func observeLock(_ locked: Bool) {
        guard locked != lastSeenLocked else { return }
        lastSeenLocked = locked
        keys.removeAll()
    }

    /// True the first time `key` goes down (the press is fresh); false for auto-repeat while it stays held.
    @discardableResult
    mutating func press(_ key: Key) -> Bool { keys.insert(key).inserted }

    /// The key came up (or was cancelled). True when it had been taken by a press.
    @discardableResult
    mutating func release(_ key: Key) -> Bool { keys.remove(key) != nil }

    mutating func removeAll() { keys.removeAll() }
}

/// R22b p-N1/p-N2: the lock owns the keyboard until every key pressed while it was up has come back up. A quick unlock
/// by ⌥W used to unlock on ⌥'s key-down and hand the W that followed to the desktop (closing a window). Now every press
/// made under the lock, and every new press while one of those is still held, is swallowed along with its key-up. A
/// lost key-up cannot wedge the keyboard: the gate gives up `staleAfter` seconds after the lock came down.
struct LockKeyGate<Key: Hashable> {
    static var staleAfter: TimeInterval { 3 }
    private(set) var held = Set<Key>()
    private var unlockedAt: TimeInterval?

    /// A key went down. True when the press belongs to the lock and must not reach the desktop.
    mutating func began(_ key: Key, locked: Bool, at now: TimeInterval) -> Bool {
        if locked { unlockedAt = nil; held.insert(key); return true }
        guard !held.isEmpty else { return false }
        if unlockedAt == nil { unlockedAt = now }
        if let unlockedAt, now - unlockedAt > Self.staleAfter { held.removeAll(); self.unlockedAt = nil; return false }
        held.insert(key)
        return true
    }

    /// A key came up (or was cancelled). True when its key-up must be swallowed: its press was swallowed for the lock, or
    /// the lock is up and the key is not a modifier. R22c p-NEW-2: a modifier that went down before the lock came (the ⌃
    /// of ⌥⌃Q) must finish its key-up in UIKit, or iOS is left with ⌃ held and offers "Enable Dictation?".
    mutating func ended(_ key: Key, locked: Bool, isModifier: Bool = false) -> Bool {
        let wasHeld = held.remove(key) != nil
        if held.isEmpty { unlockedAt = nil }
        return wasHeld || (locked && !isModifier)
    }

    mutating func reset() { held.removeAll(); unlockedAt = nil }
}

/// R22c p-NEW-1: the key that wakes the screensaver owns the keyboard until it comes back up. ⌥W used to wake on ⌥'s
/// key-down (the one swallowed press) and hand the W that followed to the desktop, closing the focused terminal. Every
/// key going down in the waking event is held; any new press while one of them is still down is swallowed with its
/// key-up. A plain key that wakes lets go on its own key-up, so a quick second key after it still lands. A lost key-up
/// cannot wedge the keyboard: the gate gives up `staleAfter` seconds after the wake.
struct WakeKeyGate<Key: Hashable> {
    static var staleAfter: TimeInterval { 3 }
    private(set) var held = Set<Key>()
    private var wokeAt: TimeInterval?

    /// The saver just woke on these key-downs: hold them.
    mutating func woke(by keys: some Sequence<Key>, at now: TimeInterval) {
        held.formUnion(keys)
        wokeAt = held.isEmpty ? nil : now
    }

    /// A key went down while awake. True when it must be swallowed because a waking key is still held.
    mutating func began(_ key: Key, at now: TimeInterval) -> Bool {
        guard !held.isEmpty else { return false }
        if let wokeAt, now - wokeAt > Self.staleAfter { reset(); return false }
        held.insert(key)
        return true
    }

    /// A key came up (or was cancelled). True when its press had been swallowed for the wake.
    mutating func ended(_ key: Key) -> Bool {
        let wasHeld = held.remove(key) != nil
        if held.isEmpty { wokeAt = nil }
        return wasHeld
    }

    mutating func reset() { held.removeAll(); wokeAt = nil }

    /// R22d p-R22d-1: the one binding that goes through the wake gate. Locking over the saver is what someone leaving
    /// the iPad means; Omarchy's lock binding works whatever is on screen. Everything else stays swallowed.
    static func passesThrough(action: String?) -> Bool { action == "lock" }

    /// Gives up every held key (to the lock's gate, which then swallows their key-ups) and opens.
    mutating func handOff() -> Set<Key> {
        defer { reset() }
        return held
    }
}

/// R24d f-2: GCKeyboard can report ⌥ (or ⌃, ⇧) still down for ~0.1 s after UIKit delivered its key-up, so a plain key
/// typed right after an ⌥ chord ran as a shortcut. Once UIKit has seen a modifier come up, GCKeyboard's "pressed" for
/// that same key is ignored until UIKit sees it go down again, or GCKeyboard catches up and reports it up. A modifier
/// UIKit never saw (one the GCKeyboard monitor swallowed) is still trusted, so left/right ⌥ leaders keep working.
struct StaleModifierGuard<Key: Hashable> {
    private(set) var releasedByUIKit = Set<Key>()
    /// Modifiers UIKit saw go down and not yet come up.
    private(set) var downByUIKit = Set<Key>()

    mutating func uikit(_ key: Key, down: Bool) {
        if down { releasedByUIKit.remove(key); downByUIKit.insert(key) } else { releasedByUIKit.insert(key); downByUIKit.remove(key) }
    }

    /// R24e f-N4: UIKit delivered a plain key whose own modifier flags say `keys` (one modifier, left and right) are up.
    /// In a zero-gap chord storm the ⌥ key-up can still be in flight, so GCKeyboard's ⌥ was trusted and a digit ran as
    /// ⌥2. A key UIKit saw go down that its flags now call up is released. A modifier UIKit never saw go down (a leader
    /// the GCKeyboard monitor swallowed) is left alone, and a held ⌥ chord keeps .alternate in UIKit's flags.
    mutating func uikitPress(flagsLack keys: [Key]) {
        for key in keys where downByUIKit.contains(key) {
            downByUIKit.remove(key)
            releasedByUIKit.insert(key)
        }
    }

    /// Whether GCKeyboard's report for `key` counts as held.
    mutating func trusts(_ key: Key, gcPressed: Bool) -> Bool {
        guard gcPressed else { releasedByUIKit.remove(key); return false }
        return !releasedByUIKit.contains(key)
    }
}
