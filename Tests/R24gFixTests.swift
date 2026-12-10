import XCTest

/// R24g: chords wait for the keys UIKit still owes the Notes editor (and keys after a waiting chord wait behind it), a
/// tile takes first responder synchronously, the key after an ⌥ dead-key chord is typed plain, and a saver started on
/// purpose ignores keys for a short start grace.
final class R24gFixTests: XCTestCase {

    // MARK: n-NEW-P0-1 / f-N4: KeyOrder

    func testChordRunsNowWhenNothingIsOwed() {
        var order = KeyOrder<String>()
        XCTAssertTrue(order.admitChord("close", at: 10))
        XCTAssertFalse(order.holding)
        XCTAssertTrue(order.admitText("a"), "with nothing waiting a key goes straight on")
    }

    func testChordWaitsForOwedKeysAndKeysAfterItWaitInOrder() {
        var order = KeyOrder<String>()
        order.sent(at: 10)
        order.sent(at: 10.01)
        XCTAssertEqual(order.pending, 2)
        XCTAssertFalse(order.admitChord("close", at: 10.02), "two keys still in UIKit's queue")
        XCTAssertFalse(order.admitChord("notes", at: 10.03), "the next chord queues behind it")
        XCTAssertFalse(order.admitText("b"), "a key after a waiting chord waits too")
        XCTAssertEqual(order.queue, ["close", "notes", "b"])
        XCTAssertEqual(order.release(at: 10.04), [], "nothing runs while keys are owed")
        order.arrived()
        XCTAssertEqual(order.release(at: 10.05), [], "one still owed")
        order.arrived()
        XCTAssertEqual(order.release(at: 10.06), ["close", "notes", "b"], "all in the order they were pressed")
        XCTAssertFalse(order.holding)
        XCTAssertTrue(order.admitChord("down", at: 10.07))
    }

    func testOwedKeyThatNeverArrivesTimesOut() {
        var order = KeyOrder<String>()
        order.sent(at: 5)
        XCTAssertFalse(order.admitChord("close", at: 5.01))
        XCTAssertFalse(order.settled(at: 5 + KeyOrder<String>.timeout - 0.01))
        XCTAssertEqual(order.release(at: 5 + KeyOrder<String>.timeout - 0.01), [])
        XCTAssertEqual(order.release(at: 5 + KeyOrder<String>.timeout), ["close"], "a key that made no edit never blocks for long")
        XCTAssertEqual(order.pending, 0, "the debt is written off")
        XCTAssertTrue(order.admitChord("notes", at: 5.3))
    }

    func testArrivedNeverGoesBelowZero() {
        var order = KeyOrder<Int>()
        order.arrived()
        XCTAssertEqual(order.pending, 0)
        XCTAssertTrue(order.settled(at: 0))
    }

    func testTextKeysAreTheTypingUsagesOnly() {
        XCTAssertTrue(KeyOrder<Int>.isTextKey(hid: 0x04, command: false, control: false), "a")
        XCTAssertTrue(KeyOrder<Int>.isTextKey(hid: 0x27, command: false, control: false), "0")
        XCTAssertTrue(KeyOrder<Int>.isTextKey(hid: 0x28, command: false, control: false), "Return")
        XCTAssertTrue(KeyOrder<Int>.isTextKey(hid: 0x2A, command: false, control: false), "Backspace")
        XCTAssertTrue(KeyOrder<Int>.isTextKey(hid: 0x2C, command: false, control: false), "Space")
        XCTAssertTrue(KeyOrder<Int>.isTextKey(hid: 0x36, command: false, control: false), ",")
        XCTAssertTrue(KeyOrder<Int>.isTextKey(hid: 0x38, command: false, control: false), "/")
        XCTAssertFalse(KeyOrder<Int>.isTextKey(hid: 0x29, command: false, control: false), "Esc")
        XCTAssertFalse(KeyOrder<Int>.isTextKey(hid: 0x39, command: false, control: false), "Caps Lock")
        XCTAssertFalse(KeyOrder<Int>.isTextKey(hid: 0x4F, command: false, control: false), "→")
        XCTAssertFalse(KeyOrder<Int>.isTextKey(hid: 0xE2, command: false, control: false), "Option")
        XCTAssertFalse(KeyOrder<Int>.isTextKey(hid: 0x04, command: true, control: false), "⌘A")
        XCTAssertFalse(KeyOrder<Int>.isTextKey(hid: 0x04, command: false, control: true), "⌃A")
    }

    // MARK: f-N4: TileResponders

    func testClaimAndFreezeGoToTheRegisteredTile() {
        let responders = TileResponders()
        let a = UUID(), b = UUID()
        var log: [String] = []
        responders.register(a, claim: { log.append("claim a"); return true }, freeze: { log.append("freeze a") })
        responders.register(b, claim: { log.append("claim b"); return false })
        XCTAssertTrue(responders.claimNow(a))
        XCTAssertFalse(responders.claimNow(b), "the view could not take it")
        XCTAssertFalse(responders.claimNow(UUID()), "no view for that tile")
        responders.freeze(a)
        responders.freeze(b) // no freeze registered: nothing happens
        XCTAssertEqual(log, ["claim a", "claim b", "freeze a"])
    }

    func testStaleTokenNeverUnregistersTheNewerView() {
        let responders = TileResponders()
        let tile = UUID()
        var claimed = ""
        let old = responders.register(tile, claim: { claimed = "old"; return true })
        let new = responders.register(tile, claim: { claimed = "new"; return true })
        responders.unregister(tile, token: old) // SwiftUI dismantles the old view after the new one was made
        XCTAssertTrue(responders.claimNow(tile))
        XCTAssertEqual(claimed, "new")
        responders.unregister(tile, token: new)
        XCTAssertFalse(responders.claimNow(tile))
        XCTAssertTrue(responders.entries.isEmpty)
    }

    // MARK: f-N1: dead-key text

    func testComposedAccentIsTakenOff() {
        XCTAssertEqual(DeadKeyText.plain("ô", ignoringModifiers: "o"), "o", "⌥I, o")
        XCTAssertEqual(DeadKeyText.plain("ö", ignoringModifiers: "o"), "o", "⌥U, o")
        XCTAssertEqual(DeadKeyText.plain("é", ignoringModifiers: "e"), "e", "⌥E, e")
        XCTAssertEqual(DeadKeyText.plain("ñ", ignoringModifiers: "n"), "n", "⌥N, n")
        XCTAssertEqual(DeadKeyText.plain("Ö", ignoringModifiers: "o"), "O", "the shifted letter keeps its case")
    }

    func testAccentThatCannotComposeIsDropped() {
        XCTAssertEqual(DeadKeyText.plain("ˆf", ignoringModifiers: "f"), "f", "⌥I, f")
        XCTAssertEqual(DeadKeyText.plain("¨f", ignoringModifiers: "f"), "f", "⌥U, f")
        XCTAssertEqual(DeadKeyText.plain("¨", ignoringModifiers: "f"), "f", "only the accent: the key's own letter")
        XCTAssertEqual(DeadKeyText.plain("f", ignoringModifiers: "f"), "f")
        XCTAssertEqual(DeadKeyText.plain("1", ignoringModifiers: "1"), "1")
        XCTAssertEqual(DeadKeyText.plain(" ", ignoringModifiers: " "), " ")
        XCTAssertNil(DeadKeyText.plain("", ignoringModifiers: ""))
    }

    // MARK: t-N1: start grace

    func testSaverStartedOnPurposeIgnoresKeysForItsGrace() {
        let t = Date(timeIntervalSince1970: 1_000)
        var saver = ScreensaverState(idleSeconds: 150, now: t)
        XCTAssertTrue(saver.triggerNow(suppressed: false, at: t))
        XCTAssertTrue(saver.keyGraceHolds(at: t.addingTimeInterval(0.1)))
        XCTAssertFalse(saver.recordKeyActivity(at: t.addingTimeInterval(0.05)), "the Return that started it (its GC echo)")
        XCTAssertFalse(saver.recordKeyPress(at: t.addingTimeInterval(0.1)), "its UIKit press or repeat")
        XCTAssertTrue(saver.isActive, "the saver stays up")
        XCTAssertFalse(saver.takeWakeKey(at: t.addingTimeInterval(0.1)), "no wake mark either")
        XCTAssertFalse(saver.keyGraceHolds(at: t.addingTimeInterval(ScreensaverState.startGrace)))
        XCTAssertTrue(saver.recordKeyActivity(at: t.addingTimeInterval(0.6)), "a key after the grace wakes it")
        XCTAssertFalse(saver.isActive)
    }

    func testPressAfterGraceWakesAndIdleSaverHasNoGrace() {
        let t = Date(timeIntervalSince1970: 2_000)
        var saver = ScreensaverState(idleSeconds: 60, now: t)
        saver.triggerNow(suppressed: false, at: t)
        XCTAssertTrue(saver.recordKeyPress(at: t.addingTimeInterval(0.6)))
        XCTAssertFalse(saver.isActive)

        let idle = t.addingTimeInterval(100)
        XCTAssertTrue(saver.evaluate(at: idle, suppressed: false))
        XCTAssertFalse(saver.keyGraceHolds(at: idle), "an idle saver wakes on the first key")
        XCTAssertTrue(saver.recordKeyActivity(at: idle.addingTimeInterval(0.01)))
    }

    func testSuppressedTriggerStartsNoGrace() {
        let t = Date(timeIntervalSince1970: 3_000)
        var saver = ScreensaverState(idleSeconds: 60, now: t)
        XCTAssertFalse(saver.triggerNow(suppressed: true, at: t))
        XCTAssertFalse(saver.keyGraceHolds(at: t.addingTimeInterval(0.1)))
    }
}
