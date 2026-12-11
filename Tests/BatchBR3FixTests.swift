import XCTest
import Foundation

/// Batch B round 3 re-gate of cd7b5a6: the fixes that are pure logic.
final class BatchBR3FixTests: XCTestCase {
    // MARK: P0-1: caret moves typed while a note loads are held with the text

    func testCaretMovesAreRecognised() {
        XCTAssertEqual(NavMove.of(hid: 0x52, command: true, alternate: false, control: false), .docStart, "⌘↑")
        XCTAssertEqual(NavMove.of(hid: 0x51, command: true, alternate: false, control: false), .docEnd, "⌘↓")
        XCTAssertEqual(NavMove.of(hid: 0x50, command: true, alternate: false, control: false), .lineStart, "⌘←")
        XCTAssertEqual(NavMove.of(hid: 0x4F, command: false, alternate: true, control: false), .wordRight, "⌥→")
        XCTAssertEqual(NavMove.of(hid: 0x52, command: false, alternate: false, control: false), .up)
        XCTAssertEqual(NavMove.of(hid: 0x4A, command: false, alternate: false, control: false), .lineStart, "Home")
        XCTAssertNil(NavMove.of(hid: 0x52, command: false, alternate: false, control: true), "⌃↑ is the system's")
        XCTAssertNil(NavMove.of(hid: 0x4B, command: false, alternate: false, control: false), "Page Up is not a caret move")
        XCTAssertNil(NavMove.of(hid: 0x04, command: true, alternate: false, control: false))
    }

    // MARK: P0-2: the edge pull is not gated by Live Text, and the hold ends at the first movement

    func testLiveTextLongPressNeverBlocksThePull() {
        XCTAssertTrue(WebEdgePan.isPassiveLongPress(className: "WKImageAnalysisGestureRecognizer"))
        XCTAssertFalse(WebEdgePan.isPassiveLongPress(className: "UIVariableDelayLoupeGesture"))
        XCTAssertFalse(WebEdgePan.isPassiveLongPress(className: "UILongPressGestureRecognizer"))
    }

    func testTheHoldEndsAtTheFirstMovementNotAtThePansStart() {
        // Finger down at 10.0, first moved past the slop at 10.12, pan began (after the slop crawl) at 10.45.
        let held = WebEdgePan.held(downAt: 10.0, firstMoveAt: 10.12, now: 10.45)
        XCTAssertEqual(held, 0.12, accuracy: 0.0001)
        XCTAssertTrue(WebEdgePan.proceeds(heldFor: held, pageGesture: false), "a slow deliberate pull still fires")
        XCTAssertFalse(WebEdgePan.proceeds(heldFor: WebEdgePan.held(downAt: 10.0, firstMoveAt: nil, now: 10.5), pageGesture: false),
                       "never moved: a hold")
        XCTAssertFalse(WebEdgePan.proceeds(heldFor: WebEdgePan.held(downAt: 10.0, firstMoveAt: 10.4, now: 10.6), pageGesture: false),
                       "sat still 0.4 s, then moved: text selection")
    }

    // MARK: P0-3: a big note's debt outlasts a main-thread stall

    /// Batch B r4: a stall restarts the wait but no longer stretches it to 6 s (a chord after a burst waited that long).
    func testAStallRestartsABigNotesWaitWithoutStretchingIt() {
        var order = KeyOrder<Int>()
        order.sent(at: 0, patience: KeyOrder<Int>.bigNoteTimeout)
        order.beat(at: 0.05)
        order.beat(at: 1.65)           // a 1.6 s stall
        XCTAssertEqual(order.patience, KeyOrder<Int>.bigNoteTimeout)
        XCTAssertFalse(order.settled(at: 1.65 + 2.9), "the stall restarted the wait")
        XCTAssertTrue(order.settled(at: 1.65 + KeyOrder<Int>.bigNoteTimeout))
    }

    func testASmallNotesPatienceIsUnchangedByAStall() {
        var order = KeyOrder<Int>()
        order.sent(at: 0)
        order.beat(at: 0.5)
        XCTAssertEqual(order.patience, KeyOrder<Int>.timeout)
    }

    // MARK: P0-6: the one-pass line cache classifies exactly like `classifyLine`

    func testTheFastLineCacheMatchesTheClassifier() {
        let lines = ["# Heading", "plain words", "", "   ", "\t- bullet", "* [ ] todo", "- [x] done", "> quote", ">",
                     "```swift", "let x = 1", "# not a heading in code", "```", "---", "***", "___", "12. numbered",
                     "1.5 is a number", "\u{00A0}# nbsp heading", "\u{3000}- ideographic", "  ~~~", "inside tilde", "~~~",
                     "+ plus", "#nospace", "####### seven", "café", "🙂 emoji", "line\r", "_under", "`tick"]
        let text = lines.joined(separator: "\n")
        let cache = NotesLineCache(text: text as NSString)
        var fence = false
        let expected = text.components(separatedBy: "\n").map { NotesStore.classifyLine($0, inCodeFence: &fence) }
        XCTAssertEqual(cache.kinds, expected)
        XCTAssertEqual(cache.kinds.count, lines.count)
        XCTAssertEqual(cache.range(ofLine: lines.count - 1).location, (text as NSString).length - ("`tick" as NSString).length)
        XCTAssertEqual(NotesLineCache(text: "" as NSString).kinds, [.body])
        XCTAssertEqual(NotesLineCache(text: "a\n" as NSString).kinds, [.body, .body])
    }

    func testTheFastLineCacheIsFastOnThreeMegabytes() {
        let text = (0..<85_000).map { $0 % 9 == 0 ? "# Heading \($0)" : "line \($0) of a long note, plain words" }
            .joined(separator: "\n") as NSString
        let start = Date()
        let cache = NotesLineCache(text: text)
        XCTAssertEqual(cache.kinds.count, 85_000)
        XCTAssertLessThan(Date().timeIntervalSince(start), 0.25, "was ~460 ms in the simulator")
    }

    // MARK: P1: a configured app with no picture is its initial in the Dock

    func testAConfiguredAppWithNoPictureShowsItsInitial() {
        XCTAssertEqual(AppIconResolver.dockIcon(resolved: nil, name: "Mail"), .monogram("M"))
        XCTAssertEqual(AppIconResolver.dockIcon(resolved: .image("x"), name: "Mail"), .image("x"))
        XCTAssertNil(AppIconResolver.dockIcon(resolved: nil, name: nil), "a plain page keeps the kind's badge")
    }

    // MARK: P2: a queued pull never replaces a queued push

    func testQueuedManualActionsAreAllKept() {
        var queue: [String] = []
        queue = ClipboardPollRace.queued(queue, adding: "push")
        queue = ClipboardPollRace.queued(queue, adding: "pull")
        queue = ClipboardPollRace.queued(queue, adding: "push")
        XCTAssertEqual(queue, ["push", "pull"])
    }
}
