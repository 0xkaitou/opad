import XCTest

final class WakeKeyboardQuietTests: XCTestCase {
    func testAKeyboardSeenLateAfterAWakeReloadsTheFocusedFieldOnceEvenIfTheFlagNeverChanged() {
        var quiet = WakeKeyboardQuiet()
        quiet.woke(keyboardSeen: false)
        XCTAssertTrue(quiet.awaiting)
        XCTAssertEqual(quiet.probe(at: 0.25, keyboardSeen: false), .wait)
        XCTAssertEqual(quiet.probe(at: 2, keyboardSeen: false), .believeAbsent)
        XCTAssertEqual(quiet.probe(at: 4, keyboardSeen: true), .quiet, "seen after the 2 s rule still quiets the pill")
        XCTAssertTrue(quiet.seen(flagChanged: false), "the pill drops though no connect flipped the cached flag")
        XCTAssertFalse(quiet.awaiting)
        XCTAssertFalse(quiet.seen(flagChanged: false), "one reload per wake, not per later keyboard-show")
        XCTAssertEqual(quiet.probe(at: 8, keyboardSeen: true), .done)
    }

    func testAWakeThatSeesTheKeyboardOrNoWakeReloadsOnlyOnARealChange() {
        var quiet = WakeKeyboardQuiet()
        XCTAssertFalse(quiet.seen(flagChanged: false))
        XCTAssertTrue(quiet.seen(flagChanged: true))
        quiet.woke(keyboardSeen: true)
        XCTAssertFalse(quiet.awaiting)
        XCTAssertEqual(quiet.probe(at: 0.25, keyboardSeen: true), .done)
        XCTAssertFalse(quiet.seen(flagChanged: false))
    }

    func testProbesReachPastTheAbsentRule() {
        XCTAssertTrue(WakeKeyboardQuiet.probeDelays.contains(WakeKeyboardQuiet.believeAbsentAfter))
        XCTAssertGreaterThan(WakeKeyboardQuiet.probeDelays.last ?? 0, WakeKeyboardQuiet.believeAbsentAfter)
        XCTAssertEqual(WakeKeyboardQuiet.probeDelays, WakeKeyboardQuiet.probeDelays.sorted())
    }
}
