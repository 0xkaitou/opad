import XCTest

/// R24h: a key that never edits can't switch the KeyOrder barrier off, held text waits for the tile a chord focused,
/// the key after an ⌥ dead-key chord is performed plain only when UIKit composed the accent into it (Return, Tab and
/// Backspace too), a page sees that key through its own events, and Tab stays in the chrome fields.
final class R24hFixTests: XCTestCase {
    // MARK: P0-1 / P1-1: KeyOrder debt

    func testStaleDebtIsWrittenOffWhenTheNextKeyIsSent() {
        var order = KeyOrder<String>()
        order.sent(at: 0) // a key that never arrives
        order.sent(at: 10) // long after: the old debt is forgotten first
        XCTAssertEqual(order.pending, 1)
        XCTAssertFalse(order.settled(at: 10.1), "the fresh key is owed from its own time, not the stale one")
        XCTAssertFalse(order.admitChord("close", at: 10.1), "the barrier holds again")
        order.arrived()
        XCTAssertEqual(order.release(at: 10.12), ["close"])
    }

    func testStaleDebtIsWrittenOffWhenAChordIsAdmitted() {
        var order = KeyOrder<String>()
        order.sent(at: 0)
        XCTAssertTrue(order.admitChord("close", at: 5))
        XCTAssertEqual(order.pending, 0, "written off, not carried")
        order.sent(at: 5.01)
        XCTAssertFalse(order.admitChord("notes", at: 5.02), "the next owed key holds the next chord")
    }

    func testOnlyKeysThatEditAreOwed() {
        let start = NSRange(location: 0, length: 0)
        XCTAssertFalse(KeyOrder<Int>.owesEdit(hid: 0x2A, alternate: false, editable: true, selection: start), "⌫ at the start")
        XCTAssertTrue(KeyOrder<Int>.owesEdit(hid: 0x2A, alternate: false, editable: true, selection: NSRange(location: 3, length: 0)))
        XCTAssertTrue(KeyOrder<Int>.owesEdit(hid: 0x2A, alternate: false, editable: true, selection: NSRange(location: 0, length: 2)), "a selection")
        XCTAssertFalse(KeyOrder<Int>.owesEdit(hid: 0x04, alternate: false, editable: false, selection: start), "read-only")
        XCTAssertFalse(KeyOrder<Int>.owesEdit(hid: 0x18, alternate: true, editable: true, selection: start), "an ⌥ key")
        for hid in [0x04, 0x1E, 0x28, 0x2B, 0x2C, 0x36] {
            XCTAssertTrue(KeyOrder<Int>.owesEdit(hid: hid, alternate: false, editable: true, selection: start), "\(hid)")
        }
    }

    func testRequeuePutsItemsAheadOfLaterKeys() {
        var order = KeyOrder<String>()
        order.requeue(["wait"])
        XCTAssertTrue(order.holding)
        XCTAssertFalse(order.admitText("x"))
        order.requeue(["a", "b"])
        XCTAssertEqual(order.release(at: 0), ["a", "b", "wait", "x"])
    }

    // MARK: P0-2: held text waits for its tile

    func testHeldReplayWaitsBoundedForTheFocusedTile() {
        XCTAssertEqual(HeldReplay.step(registers: false, claimed: false, waited: 0), .deliver, "a kind that never registers")
        XCTAssertEqual(HeldReplay.step(registers: true, claimed: true, waited: 0), .deliver)
        XCTAssertEqual(HeldReplay.step(registers: true, claimed: false, waited: 0.1), .wait)
        XCTAssertEqual(HeldReplay.step(registers: true, claimed: false, waited: HeldReplay.wait), .giveUp)
        XCTAssertLessThanOrEqual(HeldReplay.wait, 2.0)
    }

    // MARK: P0-3/4/5: the key after a dead chord

    func testComposedKeysArePerformedPlainAndPlainKeysPassThrough() {
        XCTAssertEqual(DeadKeyFollow.action(hid: 0x12, characters: "ö", ignoringModifiers: "o"), .text("o"))
        XCTAssertEqual(DeadKeyFollow.action(hid: 0x09, characters: "ˆf", ignoringModifiers: "f"), .text("f"))
        XCTAssertEqual(DeadKeyFollow.action(hid: 0x04, characters: "à", ignoringModifiers: "a"), .text("a"))
        XCTAssertEqual(DeadKeyFollow.action(hid: 0x08, characters: "É", ignoringModifiers: "e"), .text("E"))
        XCTAssertEqual(DeadKeyFollow.action(hid: 0x28, characters: "¨\r", ignoringModifiers: "\r"), .newline)
        XCTAssertEqual(DeadKeyFollow.action(hid: 0x28, characters: "\u{308}\r", ignoringModifiers: "\r"), .newline)
        XCTAssertEqual(DeadKeyFollow.action(hid: 0x28, characters: "`\r", ignoringModifiers: "\r"), .newline)
        XCTAssertEqual(DeadKeyFollow.action(hid: 0x2B, characters: "¨\t", ignoringModifiers: "\t"), .tab)
        XCTAssertEqual(DeadKeyFollow.action(hid: 0x2A, characters: "¨\u{8}", ignoringModifiers: "\u{8}"), .backspace)
        // No accent came through (it was spent, or never armed): UIKit types it with the page's own keydown.
        XCTAssertEqual(DeadKeyFollow.action(hid: 0x12, characters: "o", ignoringModifiers: "o"), .passThrough)
        XCTAssertEqual(DeadKeyFollow.action(hid: 0x28, characters: "\r", ignoringModifiers: "\r"), .passThrough)
        XCTAssertEqual(DeadKeyFollow.action(hid: 0x2A, characters: "\u{8}", ignoringModifiers: "\u{8}"), .passThrough)
        XCTAssertEqual(DeadKeyFollow.action(hid: 0x29, characters: "¨\u{1b}", ignoringModifiers: "\u{1b}"), .passThrough, "Esc")
        XCTAssertEqual(DeadKeyFollow.action(hid: 0x50, characters: "¨", ignoringModifiers: ""), .passThrough, "an arrow")
    }

    func testComposedDetection() {
        for text in ["ö", "é", "ˆf", "¨\r", "`a", "\u{308}"] { XCTAssertTrue(DeadKeyText.composed(text), text.debugDescription) }
        for text in ["o", "\r", "\t", "`", "¨", "ab", "1", " "] { XCTAssertFalse(DeadKeyText.composed(text), text.debugDescription) }
    }

    // MARK: P0-8: Tab trap

    func testTabAndShiftTabAreTrapped() {
        XCTAssertTrue(ChromeTabTrap.traps(hid: 0x2B, command: false, control: false, alternate: false))
        XCTAssertFalse(ChromeTabTrap.traps(hid: 0x2B, command: true, control: false, alternate: false), "⌘Tab")
        XCTAssertFalse(ChromeTabTrap.traps(hid: 0x2B, command: false, control: true, alternate: false), "⌃Tab")
        XCTAssertFalse(ChromeTabTrap.traps(hid: 0x2B, command: false, control: false, alternate: true), "⌥Tab is a chord")
        XCTAssertFalse(ChromeTabTrap.traps(hid: 0x04, command: false, control: false, alternate: false))
    }

    // MARK: P0-4: web key script

    func testWebKeyScriptFiresThePagesOwnKeyEvents() {
        let o = WebKeyEmulation.script(.text("o"))
        XCTAssertTrue(o.contains("const key = \"o\", code = \"KeyO\", kind = \"text\", shift = false, keyCode = 79;"))
        for part in ["fire('keydown', true)", "fire('keypress', true)", "execCommand('insertText', false, key)", "fire('keyup', false)"] {
            XCTAssertTrue(o.contains(part), part)
        }
        XCTAssertTrue(WebKeyEmulation.script(.enter).contains("requestSubmit"))
        XCTAssertTrue(WebKeyEmulation.script(.backspace).contains("execCommand('delete', false)"))
        XCTAssertTrue(WebKeyEmulation.script(.text("\"")).contains("const key = \"\\\"\""), "quotes are escaped")
        XCTAssertTrue(WebKeyEmulation.script(.text("3")).contains("code = \"Digit3\""))
    }
}
