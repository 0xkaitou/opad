import Foundation

/// Lock screen state machine (Omarchy 4.6 `shell/plugins/lock`). Pure and platform-neutral: the platform shell turns
/// `LockEffect`s into a biometric prompt or a credential check and feeds the answer back. No UIKit, no LocalAuthentication.

/// Which local lock credential is stored in Keychain (or legacy config).
enum LockCredentialKind: String, Codable, Equatable, CaseIterable, Sendable {
    case none
    case pin
    case password
}

/// When OPad automatically engages the lock screen after sleeping, backgrounding, or launching.
/// Mirrors Omarchy 4.6 `omarchy-system-sleep-lock` + boot lock (with optional grace delay for quick app switches).
enum LockReopenPolicy: String, Codable, Equatable, CaseIterable, Sendable {
    case never = "never"
    case immediate = "immediate"
    case oneMinute = "1m"
    case fiveMinutes = "5m"

    var label: String {
        switch self {
        case .never: return "Never"
        case .immediate: return "Immediately"
        case .oneMinute: return "After 1 min"
        case .fiveMinutes: return "After 5 min"
        }
    }

    var graceSeconds: TimeInterval? {
        switch self {
        case .never: return nil
        case .immediate: return 0
        case .oneMinute: return 60
        case .fiveMinutes: return 300
        }
    }

    var locksOnSleep: Bool { self != .never }

    /// Whether returning to OPad (or cold launching when `leftAt == nil`) should engage the lock screen.
    func shouldLockOnReopen(leftAt: Date?, now: Date) -> Bool {
        guard let grace = graceSeconds else { return false }
        guard let leftAt else { return true }
        return now.timeIntervalSince(leftAt) >= grace
    }
}

/// Keychain payload for the stored OPad lock credential (salted PBKDF2-HMAC-SHA256, or migrated legacy SHA-256 PIN).
struct LockCredentialRecord: Codable, Equatable, Sendable {
    var kind: LockCredentialKind
    var salt: String
    var hash: String
    var pinLength: Int?
    /// PBKDF2 iteration count; nil indicates a legacy SHA-256(`salt:secret`) hash.
    var iterations: Int?
}

/// `wm.lock` in the config file. All optional; with nothing configured the lock is a quick-unlock screen (tap / any key).
struct LockConfig: Codable, Equatable {
    /// Idle minutes before auto-lock. Nil or 0 = never.
    var afterMinutes: Int?
    /// Offer Face ID / Touch ID. Default true when the device can do it and lock is configured.
    var biometric: Bool?
    /// Lock when the screensaver wakes. Default false.
    var lockOnScreensaverWake: Bool?
    /// Legacy PIN fields (migrated into Keychain at runtime by `LockController`). Kept for backwards-compatible decoding.
    var pinHash: String?
    var pinSalt: String?
    /// Digits in the PIN, so the lock can submit as soon as that many are typed (upstream has no Enter on a PIN pad).
    /// Not secret beyond what the masked dots already show. Nil for a PIN saved before this existed: Return submits.
    var pinLength: Int?
    /// Auto-lock on sleep / leaving OPad / cold launch. Nil = `.never`.
    var lockOnReopen: LockReopenPolicy?
    /// Non-secret credential metadata mirrored alongside Keychain storage so Core and status snapshots know the active mode.
    var credentialKind: LockCredentialKind?

    var effectiveCredentialKind: LockCredentialKind {
        if let credentialKind { return credentialKind }
        if !(pinHash ?? "").isEmpty && !(pinSalt ?? "").isEmpty { return .pin }
        return .none
    }

    var pinConfigured: Bool { effectiveCredentialKind == .pin }
    var passwordConfigured: Bool { effectiveCredentialKind == .password }
    var credentialConfigured: Bool { effectiveCredentialKind != .none }
}

enum LockMethod: String, Codable, Equatable { case quick, biometric, pin, password }

enum LockInputMode: Equatable { case quickOrBiometric, pin, password }

enum LockPhase: String, Codable, Equatable { case unlocked, locked, checking, failed }

enum LockEffect: Equatable {
    case none
    case requestBiometric
    case verifyPIN(String)
    case verifyPassword(String)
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
    /// Parallel Face ID / Touch ID state when a password or PIN is also required (so typing stays live while scanning).
    private(set) var biometricScanning = false
    private(set) var biometricFailed = false

    var isLocked: Bool { phase != .unlocked }
    /// True while hotkeys, gestures, control commands and keystrokes must not reach the tiles underneath.
    var blocksInput: Bool { isLocked }
    var pinRequired: Bool { methods.contains(.pin) }
    var passwordRequired: Bool { methods.contains(.password) }
    var credentialRequired: Bool { pinRequired || passwordRequired }
    var checking: Bool { phase == .checking }

    var inputMode: LockInputMode {
        if passwordRequired { return .password }
        if pinRequired { return .pin }
        return .quickOrBiometric
    }

    /// When a custom OPad password or PIN is configured, Face ID uses biometrics-only so dismissing/failing
    /// drops cleanly into OPad's own Omarchy lock field instead of popping Apple's system passcode sheet.
    var biometricUsesBiometricsOnly: Bool { credentialRequired }

    /// Face ID / Touch ID runs automatically on wake/active whenever offered — in parallel with password/PIN,
    /// matching Omarchy 4.6's fingerprint-alongside-password lock screen.
    var shouldAutoTriggerBiometric: Bool { methods.contains(.biometric) }

    /// Methods in the order they are offered. Biometric only when asked for and the device can do it; PIN/password
    /// when set; otherwise quick unlock, so nothing is gated unless the owner configured it.
    static func methods(config: LockConfig?, biometricAvailable: Bool, credentialKind: LockCredentialKind? = nil) -> [LockMethod] {
        let kind = credentialKind ?? config?.effectiveCredentialKind ?? .none
        let hasCred = kind != .none
        var out: [LockMethod] = []
        if (config?.biometric ?? true) && biometricAvailable && (hasCred || config?.biometric == true) {
            out.append(.biometric)
        }
        switch kind {
        case .pin: out.append(.pin)
        case .password: out.append(.password)
        case .none: break
        }
        return out.isEmpty ? [.quick] : out
    }

    /// Empty-field hint (upstream "Enter password").
    var placeholder: String {
        if phase == .checking { return "Checking…" }
        if !message.isEmpty { return message }
        if passwordRequired { return "Enter password" }
        if pinRequired { return "Enter PIN" }
        if methods.contains(.biometric) { return "Tap to unlock" }
        return "Tap to unlock"
    }

    mutating func lock(config: LockConfig?, biometricAvailable: Bool, credentialKind: LockCredentialKind? = nil, storedPinLength: Int? = nil) {
        let kind = credentialKind ?? config?.effectiveCredentialKind ?? .none
        methods = Self.methods(config: config, biometricAvailable: biometricAvailable, credentialKind: kind)
        let rawLen = storedPinLength ?? config?.pinLength
        pinLength = kind == .pin ? rawLen.flatMap { $0 > 0 ? $0 : nil } : nil
        phase = .locked
        text = ""
        message = ""
        failedAttempts = 0
        cooldownUntil = nil
        biometricScanning = false
        biometricFailed = false
    }

    /// Field edits. Clears a failure message; ignored while checking or unlocked.
    /// PIN mode keeps digits only (up to 12); password mode keeps printable characters (up to 128).
    mutating func edit(_ new: String) {
        guard phase == .locked || phase == .failed else { return }
        if passwordRequired {
            let clean = new.filter { !$0.isNewline && !($0.unicodeScalars.first.map { CharacterSet.controlCharacters.contains($0) } ?? true) }
            text = String(clean.prefix(LockPasswordPolicy.maxLength))
        } else {
            text = String(new.filter(\.isNumber).prefix(LockPINPolicy.maxLength))
        }
        if !text.isEmpty, phase == .failed { phase = .locked; message = "" }
    }

    /// Escape / Ctrl+U.
    mutating func clear() { if phase == .locked || phase == .failed { text = "" } }

    /// One character from the keypad or a hardware key.
    /// PIN mode accepts ASCII digits and auto-submits at the stored PIN length.
    /// Password mode accepts any printable character and waits for Return.
    mutating func type(_ ch: Character, now: Date = Date()) -> LockEffect {
        if passwordRequired {
            guard !ch.isNewline, !(ch.unicodeScalars.first.map { CharacterSet.controlCharacters.contains($0) } ?? true) else { return .none }
            edit(text + String(ch))
            return .none
        }
        guard pinRequired, ch.isASCII, ch.isNumber else { return .none }
        edit(text + String(ch))
        return shouldAutoSubmit ? submit(now: now) : .none
    }

    mutating func backspace() { if phase == .locked || phase == .failed, !text.isEmpty { text.removeLast() } }

    /// True when the typed PIN has the stored PIN's length.
    var shouldAutoSubmit: Bool { pinRequired && (phase == .locked || phase == .failed) && pinLength.map { text.count == $0 } == true }

    /// Quick, biometric-only, and password locks never show the 0-9 touch PIN pad.
    var showsKeypad: Bool { pinRequired }

    /// Tap or key press on the lock screen (or automatic Face ID on wake): quick unlock, or start biometric auth.
    /// When a password/PIN is also required, biometric runs in parallel (`biometricScanning = true`) so the user can
    /// start typing right away without waiting for Face ID to time out.
    mutating func resetBiometricScanning() {
        biometricScanning = false
        if !credentialRequired && phase == .checking { phase = .locked }
    }

    mutating func activate() -> LockEffect {
        guard phase == .locked || phase == .failed else { return .none }
        if methods.contains(.biometric) {
            if credentialRequired {
                guard !biometricScanning else { return .none }
                biometricScanning = true
                biometricFailed = false
                return .requestBiometric
            }
            phase = .checking
            biometricScanning = true
            biometricFailed = false
            return .requestBiometric
        }
        if methods == [.quick] { return unlock() }
        return .none
    }

    /// Return key with a PIN or password in the field.
    mutating func submit(now: Date = Date()) -> LockEffect {
        guard (phase == .locked || phase == .failed), credentialRequired, !text.isEmpty else { return .none }
        if let until = cooldownUntil, until > now {
            message = "Try again in \(Int(until.timeIntervalSince(now).rounded(.up)))s"
            phase = .failed; text = ""
            return .none
        }
        let secret = text
        text = ""
        phase = .checking
        return passwordRequired ? .verifyPassword(secret) : .verifyPIN(secret)
    }

    /// `cancelled` (the owner dismissed the sheet) returns to the lock without counting a failure.
    mutating func biometricResult(success: Bool, cancelled: Bool = false) -> LockEffect {
        guard phase == .checking || biometricScanning else { return .none }
        biometricScanning = false
        if success { return unlock() }
        if cancelled {
            if phase == .checking { phase = .locked }
            return .none
        }
        if credentialRequired {
            biometricFailed = true
            if text.isEmpty && phase == .locked { message = "Face ID not recognised" }
            return .none
        }
        return fail(message: "Not recognised", now: Date())
    }

    mutating func pinResult(success: Bool, now: Date = Date()) -> LockEffect {
        guard phase == .checking else { return .none }
        return success ? unlock() : fail(message: "Wrong PIN", now: now)
    }

    mutating func passwordResult(success: Bool, now: Date = Date()) -> LockEffect {
        guard phase == .checking else { return .none }
        return success ? unlock() : fail(message: "Wrong password", now: now)
    }

    private mutating func unlock() -> LockEffect {
        phase = .unlocked; text = ""; message = ""; failedAttempts = 0; cooldownUntil = nil
        biometricScanning = false; biometricFailed = false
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
    case digit(Character), character(Character), backspace, submit, clear, activate, ignore

    static func route(_ key: LockKeyInput, pinRequired: Bool) -> LockKeyAction {
        route(key, mode: pinRequired ? .pin : .quickOrBiometric)
    }

    static func route(_ key: LockKeyInput, mode: LockInputMode) -> LockKeyAction {
        switch mode {
        case .quickOrBiometric:
            // Quick / biometric: any key unlocks or starts the prompt, like a tap.
            return .activate
        case .pin:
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
        case .password:
            switch key {
            case .returnKey: return .submit
            case .escape: return .clear
            case .backspace: return .backspace
            case let .character(text, control):
                if control { return text.lowercased() == "u" ? .clear : .ignore }
                if text.count == 1, let c = text.first, !c.isNewline,
                   !(c.unicodeScalars.first.map { CharacterSet.controlCharacters.contains($0) } ?? true) {
                    return .character(c)
                }
                return .ignore
            case .other: return .ignore
            }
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

/// Settings password rules: 4 to 128 characters, typed twice.
enum LockPasswordPolicy {
    static let minLength = 4, maxLength = 128
    static func problem(password: String, confirm: String) -> String? {
        guard password.count >= minLength && password.count <= maxLength else {
            return "Password must be \(minLength)-\(maxLength) characters"
        }
        guard !password.contains(where: \.isNewline) else { return "Password cannot contain newlines" }
        guard password == confirm else { return "Passwords do not match" }
        return nil
    }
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
        guard let config else { return "No PIN · tap or any key unlocks" }
        switch config.effectiveCredentialKind {
        case .password:
            return "Password set"
        case .pin:
            return config.pinLength.map { "\($0)-digit PIN set" } ?? "PIN set"
        case .none:
            return "No PIN · tap or any key unlocks"
        }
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
