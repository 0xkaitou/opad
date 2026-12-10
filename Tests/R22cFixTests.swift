import XCTest

/// R22c: pure rules behind the wake-key, lock-chord and zoomed-reload fixes.
final class R22cFixTests: XCTestCase {
    // MARK: p-NEW-1: the key that wakes the screensaver holds the keyboard until it comes up

    func testOptionWWakeSwallowsTheWWhileOptionIsHeld() {
        var gate = WakeKeyGate<String>()
        gate.woke(by: ["alt"], at: 0)                      // ⌥ down wakes the saver
        XCTAssertTrue(gate.began("w", at: 0.1), "W while the waking ⌥ is held never reaches the terminal")
        XCTAssertTrue(gate.ended("w"))
        XCTAssertTrue(gate.began("w", at: 0.3), "a second W is still the wake's while ⌥ is down")
        XCTAssertTrue(gate.ended("w"))
        XCTAssertTrue(gate.ended("alt"))
        XCTAssertFalse(gate.began("w", at: 0.5), "all released: ⌥W closes windows again")
    }

    func testOptionReturnAndOptionDigitWakesAreSwallowed() {
        for key in ["return", "2"] {
            var gate = WakeKeyGate<String>()
            gate.woke(by: ["alt"], at: 0)
            XCTAssertTrue(gate.began(key, at: 0.05))
            XCTAssertTrue(gate.ended(key))
            XCTAssertTrue(gate.ended("alt"))
            XCTAssertTrue(gate.held.isEmpty)
        }
    }

    func testChordPressedTogetherWakesAsOne() {
        var gate = WakeKeyGate<String>()
        gate.woke(by: ["alt", "w"], at: 0)                 // both keys in the waking event
        XCTAssertTrue(gate.ended("w"))
        XCTAssertTrue(gate.ended("alt"))
        XCTAssertFalse(gate.began("q", at: 0.2))
    }

    func testFastPlainKeyAfterAPlainWakeLands() {
        var gate = WakeKeyGate<String>()
        gate.woke(by: ["return"], at: 0)
        XCTAssertTrue(gate.ended("return"), "the waking Return's key-up is swallowed with it")
        XCTAssertFalse(gate.began("q", at: 0.06), "a quick separate q after the wake key came up is typed")
        XCTAssertFalse(gate.ended("q"))
    }

    func testWakeGateReleasesAfterALostKeyUp() {
        var gate = WakeKeyGate<String>()
        gate.woke(by: ["alt"], at: 0)
        XCTAssertFalse(gate.began("w", at: WakeKeyGate<String>.staleAfter + 0.1), "a lost key-up cannot wedge the keyboard")
        XCTAssertTrue(gate.held.isEmpty)
    }

    func testWakeWithNoKeyDownHoldsNothing() {
        var gate = WakeKeyGate<String>()
        gate.woke(by: [], at: 0)
        XCTAssertFalse(gate.began("a", at: 0.1))
    }

    // MARK: p-NEW-2: modifiers down before the lock finish their key-up in UIKit

    func testLockChordModifierKeyUpsPassThrough() {
        var gate = LockKeyGate<String>()
        // ⌥ and ⌃ went down unlocked (reached UIKit); Q locks.
        XCTAssertFalse(gate.ended("ctrl", locked: true, isModifier: true), "⌃'s key-up completes, so iOS never offers dictation")
        XCTAssertFalse(gate.ended("alt", locked: true, isModifier: true))
        XCTAssertTrue(gate.ended("q", locked: true, isModifier: false), "a plain key-up under the lock stays the lock's")
    }

    func testModifierPressedUnderTheLockIsStillSwallowed() {
        var gate = LockKeyGate<String>()
        XCTAssertTrue(gate.began("alt", locked: true, at: 0))
        XCTAssertTrue(gate.began("w", locked: true, at: 0.05))
        XCTAssertTrue(gate.ended("w", locked: false))
        XCTAssertTrue(gate.ended("alt", locked: false, isModifier: true), "p-N1: ⌥ pressed under the lock is the lock's to the end")
        XCTAssertTrue(gate.ended("alt2", locked: true, isModifier: false))
    }

    // MARK: n-N-1: a zoomed reload keeps its scroll position

    func testZoomedReloadCapturesScroll() {
        XCTAssertTrue(WebModeReload.capturesScroll(zoom: 2, hasPage: true, pending: false))
        XCTAssertTrue(WebModeReload.capturesScroll(zoom: 1, hasPage: true, pending: false), "R22g N2: 100% reloads restore their own spot too")
        XCTAssertFalse(WebModeReload.capturesScroll(zoom: 2, hasPage: false, pending: false))
        XCTAssertFalse(WebModeReload.capturesScroll(zoom: 2, hasPage: true, pending: true), "a mode reload already set the spot")
    }

    func testScrollReadingParses() {
        let s = WebModeReload.scroll(from: ["x": NSNumber(value: 12.0), "y": NSNumber(value: 4800.5)])
        XCTAssertEqual(s?.x, 12)
        XCTAssertEqual(s?.y, 4800.5)
        XCTAssertNil(WebModeReload.scroll(from: nil), "a failed read reloads without a restore")
        XCTAssertEqual(WebModeReload.scroll(from: ["x": NSNumber(value: -3), "y": NSNumber(value: -1)])?.y, 0)
        XCTAssertEqual(WebModeReload.restoreScript(scrollX: 12, scrollY: 4800.5), "window.scrollTo(12, 4801);")
    }

    func testOnlyTheReloadKeepsThePendingRestore() {
        XCTAssertTrue(WebModeReload.keepsRestore(afterCommitting: true))
        XCTAssertFalse(WebModeReload.keepsRestore(afterCommitting: false), "a typed address or back/forward opens as usual")
    }
}
