import XCTest

final class LockScreenModelTests: XCTestCase {
    let pin = LockConfig(afterMinutes: nil, biometric: nil, lockOnScreensaverWake: nil, pinHash: "ab", pinSalt: "cd")
    let t0 = Date(timeIntervalSince1970: 1_000_000)

    func testMethodsDefaultToQuickWhenNothingConfigured() {
        XCTAssertEqual(LockScreenState.methods(config: nil, biometricAvailable: true), [.quick])
        XCTAssertEqual(LockScreenState.methods(config: nil, biometricAvailable: false), [.quick])
    }

    func testBiometricOnlyWhenAvailableAndRequested() {
        let bio = LockConfig(biometric: true)
        XCTAssertEqual(LockScreenState.methods(config: bio, biometricAvailable: true), [.biometric])
        XCTAssertEqual(LockScreenState.methods(config: bio, biometricAvailable: false), [.quick])
        XCTAssertEqual(LockScreenState.methods(config: pin, biometricAvailable: true), [.biometric, .pin])
        XCTAssertEqual(LockScreenState.methods(config: pin, biometricAvailable: false), [.pin])
        var off = pin; off.biometric = false
        XCTAssertEqual(LockScreenState.methods(config: off, biometricAvailable: true), [.pin])
    }

    func testQuickUnlock() {
        var s = LockScreenState()
        XCTAssertFalse(s.blocksInput)
        s.lock(config: nil, biometricAvailable: false)
        XCTAssertTrue(s.blocksInput)
        XCTAssertEqual(s.placeholder, "Tap to unlock")
        XCTAssertEqual(s.activate(), .unlocked)
        XCTAssertFalse(s.isLocked)
    }

    /// R22 C1: mirrors `ShellWindow.intercept` for ⌥⌃Q. Each cycle: chord down (fresh press runs `lock`), chord up while the
    /// lock is up (swallowed), tap to unlock. The old path never cleared Q while locked and dropped every second lock.
    func testLockChordLocksOnEveryPressAcross24Cycles() {
        func run(cycles: Int, fixed: Bool) -> Int {
            var lock = LockScreenState(), held = HeldChordKeys<String>(), locks = 0
            func key(_ code: String, down: Bool) {
                if fixed { held.observeLock(lock.isLocked) }
                if lock.isLocked {
                    if !down, fixed { held.release(code) }
                    return
                }
                if down {
                    if held.press(code) { lock.lock(config: nil, biometricAvailable: false); locks += 1 }
                } else {
                    held.release(code)
                }
            }
            for _ in 0..<cycles {
                key("q", down: true)
                key("q", down: false)
                if lock.isLocked { XCTAssertEqual(lock.activate(), .unlocked) }
            }
            return locks
        }
        XCTAssertEqual(run(cycles: 24, fixed: true), 24, "every ⌥⌃Q locks")
        XCTAssertEqual(run(cycles: 24, fixed: false), 12, "the pre-fix path really dropped every second press")
    }

    func testHeldChordKeysForgetEverythingWhenTheLockChanges() {
        var held = HeldChordKeys<Int>()
        XCTAssertTrue(held.press(1))
        XCTAssertFalse(held.press(1), "auto-repeat is not fresh")
        held.observeLock(false)
        XCTAssertEqual(held.keys, [1], "no change, nothing forgotten")
        held.observeLock(true)
        XCTAssertTrue(held.keys.isEmpty, "locking forgets held keys")
        XCTAssertTrue(held.press(2))
        held.observeLock(false)
        XCTAssertTrue(held.keys.isEmpty, "unlocking forgets them too")
        XCTAssertTrue(held.press(2))
        XCTAssertTrue(held.release(2))
        XCTAssertFalse(held.release(2))
    }

    func testBiometricFlow() {
        var s = LockScreenState()
        s.lock(config: LockConfig(biometric: true), biometricAvailable: true)
        XCTAssertEqual(s.activate(), .requestBiometric)
        XCTAssertEqual(s.placeholder, "Checking…")
        XCTAssertEqual(s.biometricResult(success: false, cancelled: true), .none)
        XCTAssertEqual(s.phase, .locked)
        XCTAssertEqual(s.failedAttempts, 0)
        XCTAssertEqual(s.activate(), .requestBiometric)
        XCTAssertEqual(s.biometricResult(success: false), .none)
        XCTAssertEqual(s.phase, .failed)
        XCTAssertEqual(s.failedAttempts, 1)
        XCTAssertEqual(s.activate(), .requestBiometric)
        XCTAssertEqual(s.biometricResult(success: true), .unlocked)
        XCTAssertFalse(s.isLocked)
    }

    func testPinFlowAndEditing() {
        var s = LockScreenState()
        s.lock(config: pin, biometricAvailable: false)
        XCTAssertEqual(s.placeholder, "Enter PIN")
        XCTAssertEqual(s.activate(), .none, "a PIN lock never quick-unlocks")
        s.edit("12a34")
        XCTAssertEqual(s.text, "1234")
        s.edit("12345678901234")
        XCTAssertEqual(s.text.count, 12)
        s.clear()
        XCTAssertEqual(s.text, "")
        XCTAssertEqual(s.submit(now: t0), .none, "empty submit does nothing")
        s.edit("1234")
        XCTAssertEqual(s.submit(now: t0), .verifyPIN("1234"))
        XCTAssertEqual(s.text, "")
        XCTAssertEqual(s.pinResult(success: false, now: t0), .none)
        XCTAssertEqual(s.message, "Wrong PIN")
        s.edit("1")
        XCTAssertEqual(s.phase, .locked, "typing clears the failure")
        s.edit("1234"); _ = s.submit(now: t0)
        XCTAssertEqual(s.pinResult(success: true), .unlocked)
    }

    func testCooldownAfterFiveFailures() {
        var s = LockScreenState()
        s.lock(config: pin, biometricAvailable: false)
        for _ in 0..<5 { s.edit("0000"); _ = s.submit(now: t0); _ = s.pinResult(success: false, now: t0) }
        XCTAssertEqual(s.failedAttempts, 5)
        s.edit("1234")
        XCTAssertEqual(s.submit(now: t0.addingTimeInterval(10)), .none)
        XCTAssertEqual(s.message, "Try again in 20s")
        s.edit("1234")
        XCTAssertEqual(s.submit(now: t0.addingTimeInterval(31)), .verifyPIN("1234"))
    }

    func testResultsIgnoredWhenNotChecking() {
        var s = LockScreenState()
        XCTAssertEqual(s.pinResult(success: true), .none)
        s.lock(config: pin, biometricAvailable: false)
        XCTAssertEqual(s.pinResult(success: true), .none)
        XCTAssertTrue(s.isLocked)
    }

    func testIdleRule() {
        XCTAssertFalse(LockIdle.shouldLock(lastActivity: t0, now: t0.addingTimeInterval(9999), afterMinutes: nil, alreadyLocked: false))
        XCTAssertFalse(LockIdle.shouldLock(lastActivity: t0, now: t0.addingTimeInterval(9999), afterMinutes: 0, alreadyLocked: false))
        XCTAssertFalse(LockIdle.shouldLock(lastActivity: t0, now: t0.addingTimeInterval(299), afterMinutes: 5, alreadyLocked: false))
        XCTAssertTrue(LockIdle.shouldLock(lastActivity: t0, now: t0.addingTimeInterval(300), afterMinutes: 5, alreadyLocked: false))
        XCTAssertFalse(LockIdle.shouldLock(lastActivity: t0, now: t0.addingTimeInterval(300), afterMinutes: 5, alreadyLocked: true))
    }

    func testShakeMatchesUpstream() {
        XCTAssertEqual(LockScreenState.shake.map(\.ms).reduce(0, +), 250)
    }

    // MARK: R20 B01/B02/B22

    private var fourDigit: LockConfig { LockConfig(pinHash: "ab", pinSalt: "cd", pinLength: 4) }

    func testPINAutoSubmitsAtConfiguredLength() {
        var s = LockScreenState()
        s.lock(config: fourDigit, biometricAvailable: false)
        XCTAssertTrue(s.showsKeypad)
        XCTAssertEqual(s.type("1", now: t0), LockEffect.none)
        XCTAssertEqual(s.type("2", now: t0), LockEffect.none)
        XCTAssertEqual(s.type("3", now: t0), LockEffect.none)
        XCTAssertEqual(s.type("4", now: t0), .verifyPIN("1234"))
    }

    func testPINWithoutStoredLengthWaitsForReturn() {
        var s = LockScreenState()
        s.lock(config: pin, biometricAvailable: false)
        for d in "123456" { XCTAssertEqual(s.type(d, now: t0), LockEffect.none) }
        XCTAssertFalse(s.shouldAutoSubmit)
        XCTAssertEqual(s.submit(now: t0), .verifyPIN("123456"))
    }

    func testBackspaceAndClearEditPIN() {
        var s = LockScreenState()
        s.lock(config: fourDigit, biometricAvailable: false)
        _ = s.type("9", now: t0); _ = s.type("8", now: t0)
        s.backspace()
        XCTAssertEqual(s.text, "9")
        s.clear()
        XCTAssertEqual(s.text, "")
    }

    func testQuickModeShowsNoKeypadAndAnyKeyActivates() {
        var s = LockScreenState()
        s.lock(config: nil, biometricAvailable: false)
        XCTAssertFalse(s.showsKeypad)
        XCTAssertEqual(LockKeyAction.route(.character("5", control: false), pinRequired: false), .activate)
        XCTAssertEqual(LockKeyAction.route(.returnKey, pinRequired: false), .activate)
        XCTAssertEqual(s.activate(), .unlocked)
    }

    func testHardwareKeysRouteToPINActions() {
        XCTAssertEqual(LockKeyAction.route(.returnKey, pinRequired: true), .submit)
        XCTAssertEqual(LockKeyAction.route(.escape, pinRequired: true), .clear)
        XCTAssertEqual(LockKeyAction.route(.backspace, pinRequired: true), .backspace)
        XCTAssertEqual(LockKeyAction.route(.character("7", control: false), pinRequired: true), .digit("7"))
        XCTAssertEqual(LockKeyAction.route(.character("u", control: true), pinRequired: true), .clear)
        XCTAssertEqual(LockKeyAction.route(.character("c", control: true), pinRequired: true), .ignore)
        XCTAssertEqual(LockKeyAction.route(.character("a", control: false), pinRequired: true), .ignore)
        XCTAssertEqual(LockKeyAction.route(.other, pinRequired: true), .ignore)
    }

    func testKeypadIsPhoneLayout() {
        XCTAssertEqual(LockKeypad.rows.count, 4)
        XCTAssertEqual(LockKeypad.rows[0], [.digit("1"), .digit("2"), .digit("3")])
        XCTAssertEqual(LockKeypad.rows[3], [.backspace, .digit("0"), .enter])
    }

    func testPINPolicy() {
        XCTAssertEqual(LockPINPolicy.problem(pin: "12a4", confirm: "12a4"), "PIN must be digits only")
        XCTAssertEqual(LockPINPolicy.problem(pin: "123", confirm: "123"), "PIN must be 4-12 digits")
        XCTAssertEqual(LockPINPolicy.problem(pin: String(repeating: "1", count: 13), confirm: String(repeating: "1", count: 13)), "PIN must be 4-12 digits")
        XCTAssertEqual(LockPINPolicy.problem(pin: "1234", confirm: "1243"), "PINs do not match")
        XCTAssertNil(LockPINPolicy.problem(pin: "1234", confirm: "1234"))
        XCTAssertEqual(LockPINPolicy.status(nil), "No PIN · tap or any key unlocks")
        XCTAssertEqual(LockPINPolicy.status(fourDigit), "4-digit PIN set")
    }

    // MARK: Password, Parallel Face ID, and Sleep/Reopen Auto-Lock

    func testPasswordModeAcceptsFullPrintableTextAndWaitsForReturn() {
        var cfg = LockConfig(biometric: true)
        cfg.credentialKind = .password
        var s = LockScreenState()
        s.lock(config: cfg, biometricAvailable: true)
        XCTAssertEqual(s.methods, [.biometric, .password])
        XCTAssertTrue(s.passwordRequired)
        XCTAssertTrue(s.credentialRequired)
        XCTAssertTrue(s.biometricUsesBiometricsOnly)
        XCTAssertTrue(s.shouldAutoTriggerBiometric)
        XCTAssertFalse(s.showsKeypad)
        XCTAssertEqual(s.placeholder, "Enter password")

        // Parallel Face ID runs without blocking password typing
        XCTAssertEqual(s.activate(), .requestBiometric)
        XCTAssertTrue(s.biometricScanning)
        XCTAssertEqual(s.phase, .locked)

        // User can type uppercase, symbols, and spaces while Face ID is scanning
        for ch in "Omarchy! 42" {
            XCTAssertEqual(s.type(ch, now: t0), LockEffect.none)
        }
        XCTAssertEqual(s.text, "Omarchy! 42")

        // Biometric miss leaves password text intact and does not count as a password failure
        XCTAssertEqual(s.biometricResult(success: false, cancelled: false), LockEffect.none)
        XCTAssertFalse(s.biometricScanning)
        XCTAssertTrue(s.biometricFailed)
        XCTAssertEqual(s.failedAttempts, 0)
        XCTAssertEqual(s.text, "Omarchy! 42")

        XCTAssertEqual(s.submit(now: t0), .verifyPassword("Omarchy! 42"))
        XCTAssertEqual(s.passwordResult(success: false, now: t0), LockEffect.none)
        XCTAssertEqual(s.message, "Wrong password")
        XCTAssertEqual(s.failedAttempts, 1)

        s.edit("RightPass!")
        XCTAssertEqual(s.phase, .locked)
        XCTAssertEqual(s.submit(now: t0), .verifyPassword("RightPass!"))
        XCTAssertEqual(s.passwordResult(success: true, now: t0), .unlocked)
        XCTAssertFalse(s.isLocked)
    }

    func testParallelBiometricUnlocksPasswordLockDirectly() {
        var cfg = LockConfig(biometric: true)
        cfg.credentialKind = .password
        var s = LockScreenState()
        s.lock(config: cfg, biometricAvailable: true)
        XCTAssertEqual(s.activate(), .requestBiometric)
        // Duplicate activate while scanning is a no-op
        XCTAssertEqual(s.activate(), LockEffect.none)
        XCTAssertEqual(s.biometricResult(success: true), .unlocked)
        XCTAssertFalse(s.isLocked)
    }

    func testHardwareKeyRoutingInPasswordMode() {
        XCTAssertEqual(LockKeyAction.route(.character("A", control: false), mode: .password), .character("A"))
        XCTAssertEqual(LockKeyAction.route(.character("!", control: false), mode: .password), .character("!"))
        XCTAssertEqual(LockKeyAction.route(.character(" ", control: false), mode: .password), .character(" "))
        XCTAssertEqual(LockKeyAction.route(.character("u", control: true), mode: .password), .clear)
        XCTAssertEqual(LockKeyAction.route(.character("c", control: true), mode: .password), .ignore)
        XCTAssertEqual(LockKeyAction.route(.returnKey, mode: .password), .submit)
        XCTAssertEqual(LockKeyAction.route(.backspace, mode: .password), .backspace)
        XCTAssertEqual(LockKeyAction.route(.escape, mode: .password), .clear)
    }

    func testLockReopenPolicyGraceWindowsAndColdLaunch() {
        XCTAssertFalse(LockReopenPolicy.never.locksOnSleep)
        XCTAssertFalse(LockReopenPolicy.never.shouldLockOnReopen(leftAt: nil, now: t0))
        XCTAssertFalse(LockReopenPolicy.never.shouldLockOnReopen(leftAt: t0, now: t0.addingTimeInterval(9999)))

        XCTAssertTrue(LockReopenPolicy.immediate.locksOnSleep)
        XCTAssertTrue(LockReopenPolicy.immediate.shouldLockOnReopen(leftAt: nil, now: t0))
        XCTAssertTrue(LockReopenPolicy.immediate.shouldLockOnReopen(leftAt: t0, now: t0))

        XCTAssertTrue(LockReopenPolicy.oneMinute.shouldLockOnReopen(leftAt: nil, now: t0))
        XCTAssertFalse(LockReopenPolicy.oneMinute.shouldLockOnReopen(leftAt: t0, now: t0.addingTimeInterval(59)))
        XCTAssertTrue(LockReopenPolicy.oneMinute.shouldLockOnReopen(leftAt: t0, now: t0.addingTimeInterval(60)))

        XCTAssertFalse(LockReopenPolicy.fiveMinutes.shouldLockOnReopen(leftAt: t0, now: t0.addingTimeInterval(299)))
        XCTAssertTrue(LockReopenPolicy.fiveMinutes.shouldLockOnReopen(leftAt: t0, now: t0.addingTimeInterval(300)))
    }

    func testPasswordPolicyValidation() {
        XCTAssertNotNil(LockPasswordPolicy.problem(password: "abc", confirm: "abc"))
        XCTAssertNotNil(LockPasswordPolicy.problem(password: "abcd", confirm: "abce"))
        XCTAssertNotNil(LockPasswordPolicy.problem(password: "ab\ncd", confirm: "ab\ncd"))
        XCTAssertNil(LockPasswordPolicy.problem(password: "Omarchy!42", confirm: "Omarchy!42"))
    }
}
