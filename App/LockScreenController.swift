import SwiftUI
import LocalAuthentication
import CryptoKit

/// Drives `LockScreenState` (Core) with LocalAuthentication, the optional salted-hash PIN, idle auto-lock, and screensaver wake.
@MainActor final class LockController: ObservableObject {
    @Published private(set) var state = LockScreenState()
    /// Bumped on each failed attempt so the view can play the 250 ms shake.
    @Published private(set) var shakeToken = 0
    weak var wm: WindowManager?
    private var ticker: Task<Void, Never>?

    var isLocked: Bool { state.isLocked }
    private var config: LockConfig? { wm?.config.lock }

    static var biometricAvailable: Bool {
        var error: NSError?
        return LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: &error)
    }

    func lock() {
        guard !state.isLocked else { return }
        state.lock(config: config, biometricAvailable: Self.biometricAvailable)
        wm?.dismiss()
        wm?.screensaver.wake()
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        hideTiles(true)
        EditMenus.dismissAll()
        EditMenus.hideSelections(for: .lock)
        WaybarPower.shared.covered(.lock, true)
    }

    /// R24n P1-10: SwiftUI hides the desktop layer from VoiceOver; the UIKit tile views (pages, terminals, canvases)
    /// are hidden too, so no page text can be read out from under the lock.
    func hideTiles(_ hidden: Bool) {
        guard let wm else { return }
        var ids = wm.desk.spaces.flatMap { $0.root?.tiles.map(\.id) ?? [] }
        if let pad = wm.desk.scratchpad { ids.append(pad.tile.id) }
        for id in ids { ShellSight.tileView(wm: wm, id)?.accessibilityElementsHidden = hidden }
    }

    func edit(_ text: String) { state.edit(text) }
    func clear() { state.clear() }
    func type(_ digit: Character) { handle(state.type(digit)) }
    func backspace() { state.backspace() }
    func press(_ key: LockKeypad.Key) {
        switch key {
        case .digit(let c): type(c)
        case .backspace: backspace()
        case .enter: submit()
        }
    }
    /// Hardware keys while locked, from `ShellWindow.intercept` (the shell key handler), never a hidden text field.
    func handleKey(_ key: LockKeyInput) {
        switch LockKeyAction.route(key, pinRequired: state.pinRequired) {
        case .digit(let c): type(c)
        case .backspace: backspace()
        case .submit: submit()
        case .clear: clear()
        case .activate: activate()
        case .ignore: break
        }
    }
    func activate() { handle(state.activate()) }
    func submit() { handle(state.submit()) }

    private func handle(_ effect: LockEffect) {
        switch effect {
        case .none, .unlocked:
            if effect == .unlocked {
                objectWillChange.send()
                hideTiles(false)
                EditMenus.restoreSelections(for: .lock)
                WaybarPower.shared.covered(.lock, false)
                wm?.screensaver.wake() // the unlock is activity: the idle saver counts from here, not from before the lock
                wm?.requestRefocus() // R24d f-1: the lock resigned every responder; the focused tile takes the keys back
            }
        case .requestBiometric:
            let context = LAContext()
            context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "Unlock OPad") { [weak self] ok, error in
                let cancelled = (error as? LAError).map { [.userCancel, .systemCancel, .appCancel].contains($0.code) } ?? false
                Task { @MainActor in
                    guard let self else { return }
                    let before = self.state.failedAttempts
                    self.handle(self.state.biometricResult(success: ok, cancelled: cancelled))
                    if self.state.failedAttempts > before { self.shakeToken += 1 }
                }
            }
        case .verifyPIN(let pin):
            let ok = Self.verify(pin: pin, config: config)
            let before = state.failedAttempts
            handle(state.pinResult(success: ok))
            if state.failedAttempts > before { shakeToken += 1 }
        }
    }

    // MARK: PIN

    static func hash(pin: String, salt: String) -> String {
        SHA256.hash(data: Data(LockPIN.message(salt: salt, pin: pin).utf8)).map { String(format: "%02x", $0) }.joined()
    }
    static func verify(pin: String, config: LockConfig?) -> Bool {
        guard let config, config.pinConfigured, let hash = config.pinHash, let salt = config.pinSalt else { return false }
        return Self.hash(pin: pin, salt: salt) == hash
    }
    /// Stores a new PIN as a salted hash; an empty PIN removes it.
    func setPIN(_ pin: String) {
        guard let wm else { return }
        wm.config.lock = Self.storing(pin: pin, in: wm.config.lock ?? LockConfig())
        try? wm.saveConfig()
    }
    /// The config with `pin` stored as a salted hash plus its length; an empty PIN clears all three. Digits only.
    static func storing(pin: String, in config: LockConfig, salt: String = UUID().uuidString) -> LockConfig {
        var lock = config
        let digits = String(pin.filter { $0.isASCII && $0.isNumber }.prefix(12))
        if digits.isEmpty { lock.pinHash = nil; lock.pinSalt = nil; lock.pinLength = nil }
        else { lock.pinSalt = salt; lock.pinHash = hash(pin: digits, salt: salt); lock.pinLength = digits.count }
        return lock
    }

    // MARK: Idle auto-lock

    func startMonitoring() {
        guard ticker == nil else { return }
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(5)) } catch { return }
                guard let self, let wm = self.wm else { return }
                if LockIdle.shouldLock(lastActivity: wm.screensaver.state.lastActivity, now: Date(),
                                       afterMinutes: wm.config.lock?.afterMinutes, alreadyLocked: self.isLocked) { self.lock() }
            }
        }
    }

    /// Called when the screensaver wakes: lock instead of returning to the desktop, when `lockOnScreensaverWake` is set.
    func screensaverWoke() { if config?.lockOnScreensaverWake == true { lock() } }
}
