import XCTest

/// R24i: the ⌥W barrier's timeout runs from the last key sent or edit arrived, Notes restyles only the lines an edit
/// touched, ⌫ after a dead chord in the terminal is the shell's own, the page's emulated Tab/Return behave like real
/// ones, held keys wait behind page keys still replaying, and the first-run tips go on the first typed key.
final class R24iFixTests: XCTestCase {

    // MARK: n-NEW-P0-1: KeyOrder timeout from the last arrival

    func testABacklogStillDrainingIsNeverWrittenOff() {
        var order = KeyOrder<Int>()
        for _ in 0..<6 { order.sent(at: 0) }
        XCTAssertFalse(order.admitChord(99, at: 0.01), "⌥W waits for six owed keys")
        // The editor falls behind but keeps taking keys: one every 0.2 s (each under the timeout, the total far over).
        var now = 0.0
        for _ in 0..<5 {
            now += 0.2
            XCTAssertTrue(order.release(at: now).isEmpty, "still draining at \(now): the chord keeps waiting")
            order.arrived(at: now)
            order.writeOffStale(at: now)
            XCTAssertGreaterThan(order.pending, 0, "never written off while keys arrive")
        }
        XCTAssertEqual(order.pending, 1)
        now += 0.2
        order.arrived(at: now)
        XCTAssertEqual(order.release(at: now), [99], "the last key landed: the chord runs, after all six")
    }

    func testADebtWithNothingMovingIsStillWrittenOff() {
        var order = KeyOrder<Int>()
        order.sent(at: 0)
        order.sent(at: 0.1)
        XCTAssertFalse(order.settled(at: 0.3), "0.2 s since the last key")
        XCTAssertTrue(order.settled(at: 0.36), "nothing moved for the timeout")
        order.sent(at: 0.4)
        XCTAssertEqual(order.pending, 1, "the stale debt went before the new key counted")
    }

    func testHoldQueuesBehindWhatIsHeld() {
        var order = KeyOrder<Int>()
        order.hold(1)
        XCTAssertTrue(order.holding)
        XCTAssertFalse(order.admitText(2), "later keys follow it")
        XCTAssertFalse(order.admitChord(3, at: 0))
        XCTAssertEqual(order.release(at: 0), [1, 2, 3])
    }

    // MARK: n-NEW-P0-1: incremental Notes highlighting

    private func lines(_ n: Int) -> String {
        (0..<n).map { i in
            switch i % 7 {
            case 0: "# Heading \(i)"
            case 1: "- bullet \(i)"
            case 2: "- [ ] todo \(i)"
            case 3: "> quote \(i)"
            case 4: "plain text line number \(i) with some words in it"
            case 5: "1. numbered \(i)"
            default: "---"
            }
        }.joined(separator: "\n")
    }

    private func edit(_ text: inout NSMutableString, _ cache: inout NotesLineCache, at location: Int, delete: Int = 0,
                      insert: String) -> Range<Int>? {
        let range = NSRange(location: location, length: delete)
        text.replaceCharacters(in: range, with: insert)
        return cache.apply(range: range, replacementLength: (insert as NSString).length, to: text)
    }

    func testTypingRestylesOnlyTheTouchedLineAndMatchesAFullPass() {
        var text = NSMutableString(string: lines(5000))
        var cache = NotesLineCache(text: text)
        var rng = SystemRandomNumberGenerator()
        for step in 0..<300 {
            let location = Int.random(in: 0...text.length, using: &rng)
            let insert = ["a", "b", " ", "#", "-", "\n", "x\ny"][step % 7]
            let touched = edit(&text, &cache, at: location, insert: insert)
            let range = try? XCTUnwrap(touched, "plain typing never needs a full pass (step \(step))")
            XCTAssertLessThanOrEqual(range?.count ?? 99, 2, "one line, or two after a newline")
            if step % 50 == 0 { XCTAssertEqual(cache, NotesLineCache(text: text), "step \(step)") }
        }
        // Backspaces, including across line ends.
        for _ in 0..<100 {
            let location = Int.random(in: 1...text.length, using: &rng)
            XCTAssertNotNil(edit(&text, &cache, at: location - 1, delete: 1, insert: ""))
        }
        XCTAssertEqual(cache, NotesLineCache(text: text))
    }

    func testTypingAFenceAsksForAFullPass() {
        var text = NSMutableString(string: "a\n``\nb\nc")
        var cache = NotesLineCache(text: text)
        XCTAssertNil(edit(&text, &cache, at: 4, insert: "`"), "``` opens a fence: every line after it changes")
        cache = NotesLineCache(text: text)
        XCTAssertEqual(cache.kinds, [.body, .codeFence, .codeBody, .codeBody])
        XCTAssertEqual(edit(&text, &cache, at: text.length, insert: "d"), 3..<4, "inside the fence: one line")
        XCTAssertEqual(cache.kinds[3], .codeBody)
        XCTAssertEqual(cache, NotesLineCache(text: text))
    }

    func testAnEditThatDoesNotMatchTheCacheAsksForAFullPass() {
        var cache = NotesLineCache(text: "abc")
        XCTAssertNil(cache.apply(range: NSRange(location: 1, length: 0), replacementLength: 1, to: "abc"), "length is off")
        XCTAssertNil(cache.apply(range: NSRange(location: 9, length: 0), replacementLength: 1, to: "abcd"))
    }

    func testIncrementalWorkDoesNotGrowWithTheNote() {
        func timePerKey(_ n: Int) -> TimeInterval {
            var text = NSMutableString(string: lines(n))
            var cache = NotesLineCache(text: text)
            let start = CFAbsoluteTimeGetCurrent()
            for i in 0..<200 { _ = edit(&text, &cache, at: text.length / 2 + i, insert: "k") }
            return (CFAbsoluteTimeGetCurrent() - start) / 200
        }
        let large = timePerKey(20000)
        let text = lines(20000) as NSString
        let start = CFAbsoluteTimeGetCurrent()
        _ = NotesLineCache(text: text)
        let fullPass = CFAbsoluteTimeGetCurrent() - start
        // The integer shift of later line starts is the only O(lines) part (slow-ish only in a debug build).
        XCTAssertLessThan(large, 0.004, "a 20 000-line note: \(large * 1000) ms per key")
        XCTAssertLessThan(large * 10, fullPass, "per key \(large * 1000) ms vs a full classify pass \(fullPass * 1000) ms")
    }

    // MARK: f-P0-1: ⌫ after a dead chord in the terminal

    func testTerminalBackspaceAfterADeadChordIsTheShells() {
        XCTAssertEqual(DeadKeyFollow.action(hid: 0x2A, characters: "\u{8}", ignoringModifiers: "\u{8}", terminal: true), .backspace)
        XCTAssertEqual(DeadKeyFollow.action(hid: 0x2A, characters: "\u{8}", ignoringModifiers: "\u{8}"), .passThrough,
                       "elsewhere a plain ⌫ stays UIKit's")
        XCTAssertEqual(DeadKeyFollow.action(hid: 0x04, characters: "a", ignoringModifiers: "a", terminal: true), .passThrough)
    }

    // MARK: f-P0-2 / f-P0-3 / f-P2-1: the page's emulated Tab and Return

    func testEmulatedTabUsesTheRealOrder() {
        let script = WebKeyEmulation.script(.tab)
        XCTAssertTrue(script.contains("[contenteditable]:not([contenteditable=\"false\"])"), "contenteditable is a stop")
        XCTAssertTrue(script.contains("found.filter(n => rank(n) > 0).sort((a, b) => rank(a) - rank(b)).concat(found.filter(n => rank(n) === 0))"),
                      "positive tabindex first")
        XCTAssertTrue(script.contains("n.disabled ||"))
        XCTAssertTrue(script.contains("st.visibility !== 'hidden'"))
        XCTAssertFalse(script.contains("n.tabIndex >= 0"), "WebKit reports -1 for a contenteditable div")
        XCTAssertTrue(script.contains("el = document.activeElement || el;"), "keyup goes to the element Tab landed on")
    }

    func testEmulatedReturnActivatesButtonsAndLinks() {
        let script = WebKeyEmulation.script(.enter)
        XCTAssertTrue(script.contains("el.matches('button,a[href],input[type=submit]"))
        XCTAssertTrue(script.contains("el.click();"))
        let click = script.range(of: "el.click();")!.lowerBound
        let keypress = script.range(of: "!fire('keypress', true)")!.lowerBound
        XCTAssertLessThan(keypress, click, "only when keydown and keypress were not prevented")
    }

    // MARK: n P1-2: first-run tips go on the first typed key

    func testFirstRunTipsAreDismissedByTyping() {
        let tips = FirstRunToasts.all.map { ToastNotification(title: $0.title, replaceKey: $0.key, persistent: true) }
        let other = ToastNotification(title: "Layout: tiled", replaceKey: "layout")
        let ids = FirstRunToasts.dismissedByTyping(tips + [other])
        XCTAssertEqual(Set(ids), Set(tips.map(\.id)))
        XCTAssertFalse(ids.contains(other.id))
    }
}
