import JavaScriptCore
import XCTest

/// r24o: Find's highlights move with an edit instead of a whole-note re-search; the Find count needs no range list;
/// keys owed to a big note are waited on longer before a chord (⌥W) runs; any drag over 12 pt is the user's scroll.
final class R24oFixTests: XCTestCase {
    private func r(_ location: Int, _ length: Int) -> NSRange { NSRange(location: location, length: length) }

    // MARK: P0-2

    func testHighlightsBeforeTheEditedLinesStayAndThoseAfterMove() {
        // Lines 10..<30 were restyled; 4 characters were typed in them, so the span is 24 long now.
        let old = [r(2, 3), r(12, 3), r(28, 3), r(40, 3), r(90, 3)]
        let fresh = [r(14, 3), r(20, 3)]
        let shifted = NotesStore.shiftedSearchRanges(old, span: r(10, 24), delta: 4, fresh: fresh)
        XCTAssertEqual(shifted, [r(2, 3), r(14, 3), r(20, 3), r(44, 3), r(94, 3)])
    }

    func testADeletionMovesLaterHighlightsBack() {
        let old = [r(0, 2), r(15, 5), r(50, 2)]
        // 10 characters deleted inside lines that now span 10..<20 (were 10..<30).
        let shifted = NotesStore.shiftedSearchRanges(old, span: r(10, 10), delta: -10, fresh: [])
        XCTAssertEqual(shifted, [r(0, 2), r(40, 2)])
    }

    func testTheCountMatchesTheRangesWithoutKeepingThem() {
        let text = "Plain plain PLAIN plai n" as NSString
        XCTAssertEqual(NotesStore.countMatches(query: " plain ", in: text), 3)
        XCTAssertEqual(NotesStore.countMatches(query: "plain", in: text), NotesStore.searchRanges(query: "plain", in: text).count)
        XCTAssertEqual(NotesStore.countMatches(query: "  ", in: text), 0)
    }

    // MARK: P0-3

    func testKeysForABigNoteAreWaitedOnLonger() {
        var order = KeyOrder<String>()
        order.sent(at: 10, patience: KeyOrder<String>.bigNoteTimeout)
        XCTAssertFalse(order.admitChord("close", at: 10.01))
        XCTAssertEqual(order.release(at: 10 + KeyOrder<String>.timeout + 0.05), [], "not written off at 0.25 s")
        XCTAssertEqual(order.pending, 1)
        order.arrived(at: 10.6)
        XCTAssertEqual(order.release(at: 10.6), ["close"], "runs the moment the key lands")
    }

    func testABigNoteDebtStillEndsAtItsTimeout() {
        var order = KeyOrder<String>()
        order.sent(at: 0, patience: KeyOrder<String>.bigNoteTimeout)
        XCTAssertFalse(order.admitChord("close", at: 0.01))
        XCTAssertEqual(order.release(at: KeyOrder<String>.bigNoteTimeout - 0.01), [])
        XCTAssertEqual(order.release(at: KeyOrder<String>.bigNoteTimeout), ["close"])
        // A small note's key afterwards is back to the short wait.
        order.sent(at: 5)
        XCTAssertEqual(order.patience, KeyOrder<String>.timeout)
    }

    func testASmallNoteKeyDoesNotShortenABigNoteDebt() {
        var order = KeyOrder<String>()
        order.sent(at: 0, patience: KeyOrder<String>.bigNoteTimeout)
        order.sent(at: 0.01)
        XCTAssertEqual(order.patience, KeyOrder<String>.bigNoteTimeout)
    }

    // MARK: P1-a

    private func page() -> JSContext {
        let js = JSContext()!
        js.evaluateScript("""
        var window = this, handlers = {}, scrollX = 0, scrollY = 0, now = 0;
        var location = { pathname: '/', search: '', hash: '' };
        var sessionStorage = { getItem() { return null; }, setItem() {}, removeItem() {} };
        function History() {} var stored = 'auto';
        Object.defineProperty(History.prototype, 'scrollRestoration', { configurable: true,
          get() { return stored; }, set(v) { stored = v; } });
        var history = new History();
        var document = { addEventListener() {} };
        Date.now = () => now;
        function addEventListener(type, fn) { (handlers[type] = handlers[type] || []).push(fn); }
        function removeEventListener() {}
        function scrollTo(x, y) { scrollX = x; scrollY = y; }
        function fire(type, e) { (handlers[type] || []).forEach(f => f(e || {})); }
        function touch(type, x, y, t) { now = t; fire(type, { timeStamp: t, touches: type === 'touchend' ? [] : [{ clientX: x, clientY: y }] }); }
        function scrollBy(dy, t) { now = t; scrollY += dy; fire('scroll'); }
        """)
        js.evaluateScript(WebModeReload.manualRestoreScript(scrollX: 0, scrollY: 2400))
        return js
    }

    private func touched(_ js: JSContext) -> Bool { js.evaluateScript("window.\(WebModeReload.manualTouchedFlag)")?.toBool() ?? false }

    func testASlowTwentyPointDragWithTheFingerDownIsTheUsers() {
        let js = page()
        // 20 pt over 150 ms (0.13 pt/ms, under the flick speed); the page follows 20 px, under the slop; no lift.
        js.evaluateScript("touch('touchstart', 100, 300, 0); for (let i = 1; i <= 10; i++) { touch('touchmove', 100, 300 - 2 * i, 15 * i); scrollBy(2, 15 * i); }")
        XCTAssertTrue(touched(js), "a slow drag over 12 pt is the user's")
    }

    func testAThirteenPointDragIsTheUsersAndTenPointJitterIsNot() {
        let drag = page()
        drag.evaluateScript("touch('touchstart', 100, 300, 0); touch('touchmove', 100, 287, 200);")
        XCTAssertTrue(touched(drag))
        let jitter = page()
        jitter.evaluateScript("touch('touchstart', 100, 300, 0); touch('touchmove', 104, 309, 200); touch('touchend', 0, 0, 220);")
        XCTAssertFalse(touched(jitter), "a tap's jitter stays a tap")
    }
}
