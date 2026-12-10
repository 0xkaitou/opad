import JavaScriptCore
import XCTest

/// R24m: a main-thread stall (a big note's editor) mid-burst is not quiet, so ⌥W still waits for every key.
final class R24mFixTests: XCTestCase {

    // MARK: k-N1: a stall is not quiet

    func testAStallMidBurstNeverWritesTheDebtOff() {
        var order = KeyOrder<String>()
        // 20 keys sent, beats on time, then the editor stalls the main thread for 0.5 s.
        for i in 0..<20 { order.beat(at: Double(i) * 0.03); order.sent(at: Double(i) * 0.03) }
        for i in 0..<5 { order.arrived(at: 0.6 + Double(i) * 0.01) }
        let afterStall = 1.1
        order.beat(at: afterStall)
        order.sent(at: afterStall)
        XCTAssertEqual(order.pending, 16, "the keys owed before the stall are still owed")
        order.beat(at: afterStall + 0.01)
        XCTAssertFalse(order.admitChord("⌥W", at: afterStall + 0.01), "⌥W waits behind them")
        for i in 0..<15 { order.beat(at: afterStall + 0.05 + Double(i) * 0.03); order.arrived(at: afterStall + 0.05 + Double(i) * 0.03) }
        XCTAssertTrue(order.release(at: afterStall + 0.6).isEmpty, "one key is still owed and nothing went quiet yet")
        order.arrived(at: afterStall + 0.61)
        XCTAssertEqual(order.release(at: afterStall + 0.62), ["⌥W"], "released once every key landed")
    }

    func testAStallAfterTheLastKeyRestartsTheTimeout() {
        var order = KeyOrder<String>()
        order.beat(at: 0); order.sent(at: 0)
        XCTAssertFalse(order.admitChord("⌥W", at: 0.01))
        order.beat(at: 0.05)
        order.beat(at: 0.5) // late: the main thread was stalled
        XCTAssertTrue(order.release(at: 0.5).isEmpty, "a stall does not count as quiet")
        order.beat(at: 0.55); order.beat(at: 0.6); order.beat(at: 0.65); order.beat(at: 0.7)
        order.beat(at: 0.75)
        XCTAssertEqual(order.release(at: 0.76), ["⌥W"], "quiet with beats on time still writes a key that never lands off")
    }

    // MARK: k-N3: Find on a 3 MB note

    func testFindRangesAreUTF16AndCaseInsensitive() {
        let text = "Ünï Section 1\nsection 2 — SECTION" as NSString
        let ranges = NotesStore.searchRanges(query: " section ", in: text)
        XCTAssertEqual(ranges.map { text.substring(with: $0) }, ["Section", "section", "SECTION"])
        XCTAssertTrue(NotesStore.searchRanges(query: "  ", in: text).isEmpty)
    }

    func testFindOnAThreeMegabyteNoteIsFastAndWaitsForTheLastKey() {
        let line = "## Section 42 with some *emphasis* and text to fill the line out.\n"
        let big = String(repeating: line, count: 3_000_000 / line.count) as NSString
        let start = CFAbsoluteTimeGetCurrent()
        let ranges = NotesStore.searchRanges(query: "Section", in: big)
        XCTAssertEqual(ranges.count, 3_000_000 / line.count)
        XCTAssertLessThan(CFAbsoluteTimeGetCurrent() - start, 1.0, "linear, not seconds per key")
        XCTAssertEqual(NotesStore.findDelay(length: big.length), 0.25)
        XCTAssertEqual(NotesStore.findDelay(length: 500), 0)
    }
}

/// R24m P1-a: the reload's restore script, run in JavaScriptCore with the page's events played by hand.
final class R24mFlickTests: XCTestCase {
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

    func testAShortFastFlickWhoseMomentumGlidesIsTheUsers() {
        let js = page()
        // 11 pt in 24 ms, then the page glides 120 px in 15 small steps.
        js.evaluateScript("touch('touchstart', 100, 300, 0); touch('touchmove', 100, 294, 8); touch('touchmove', 100, 289, 24); touch('touchend', 0, 0, 30);")
        js.evaluateScript("for (let i = 0; i < 15; i++) scrollBy(8, 40 + i * 16);")
        XCTAssertTrue(touched(js), "the flick's momentum is the user's scroll")
    }

    func testATapsSlowJitterThenAnAnchorJumpIsNot() {
        let js = page()
        // 9 pt of jitter over 120 ms, then WebKit's anchor jump of 600 px.
        js.evaluateScript("touch('touchstart', 100, 300, 0); touch('touchmove', 103, 304, 60); touch('touchmove', 104, 308, 120); touch('touchend', 0, 0, 130);")
        js.evaluateScript("scrollBy(600, 200); scrollBy(10, 260);")
        XCTAssertFalse(touched(js), "a tap and a jump are not the user's scroll")
    }

    func testAFastTapFollowedByOneJumpIsNot() {
        let js = page()
        // A quick 8 pt finger roll, then one jump: fast, but no glide.
        js.evaluateScript("touch('touchstart', 100, 300, 0); touch('touchmove', 100, 292, 16); touch('touchend', 0, 0, 20);")
        js.evaluateScript("scrollBy(600, 150);")
        XCTAssertFalse(touched(js))
    }

    func testALongFlickStillCounts() {
        let js = page()
        js.evaluateScript("touch('touchstart', 100, 300, 0); touch('touchmove', 100, 250, 30); touch('touchend', 0, 0, 40); scrollBy(200, 60);")
        XCTAssertTrue(touched(js))
    }
}
