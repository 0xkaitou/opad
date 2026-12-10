import XCTest
import Foundation

/// Batch B round 4 re-gate of 6186a77: per-key cost in a 3 MB note, chords after a burst, key debt by sink.
final class BatchBR4FixTests: XCTestCase {
    private func bigNote() -> String {
        (0..<85_000).map { $0 % 9 == 0 ? "# Heading \($0)" : "line \($0) of a long note, plain words" }.joined(separator: "\n")
    }

    // MARK: P0-1: whole-text compares are by bytes, not Unicode-normalising

    func testSameComparesBytes() {
        XCTAssertTrue(NotesTextSync.same("", ""))
        XCTAssertTrue(NotesTextSync.same("short", "short"))
        XCTAssertFalse(NotesTextSync.same("short", "shorT"))
        let decomposed = "cafe\u{301}", composed = "caf\u{E9}"
        XCTAssertEqual(decomposed, composed, "Swift calls them equal")
        XCTAssertFalse(NotesTextSync.same(decomposed, composed), "but the bytes on disk differ")
        XCTAssertTrue(NotesStore.needsSave(content: decomposed, lastSaved: composed))
        XCTAssertFalse(NotesStore.needsSave(content: "a", lastSaved: "a"))
        XCTAssertTrue(NotesStore.needsSave(content: "a", lastSaved: nil))
    }

    func testANativeCopyOfTheEditorsTextIsExactAndFastToCompare() {
        let note = bigNote()
        let storage = NSMutableString(string: note)
        storage.append("é🙂 end")
        let copy = NotesTextSync.native(storage)
        XCTAssertEqual(copy, storage as String)
        let other = NotesTextSync.native(storage)
        let start = Date()
        for _ in 0..<20 {
            XCTAssertTrue(NotesTextSync.same(copy, other))
            XCTAssertFalse(NotesStore.needsSave(content: copy, lastSaved: other))
        }
        XCTAssertLessThan(Date().timeIntervalSince(start), 0.25, "20 compares of 3 MB; `==` took ~150 ms each")
    }

    func testTheTitleIsReadWithoutSplittingTheWholeNote() {
        let note = "\n  \n#\n## Plan for the week\n" + bigNote()
        let start = Date()
        for _ in 0..<50 { XCTAssertEqual(NotesStore.extractTitle(from: note, fallback: "x"), "Plan for the week") }
        XCTAssertLessThan(Date().timeIntervalSince(start), 0.05)
        XCTAssertEqual(NotesStore.extractTitle(from: "", fallback: "Untitled"), "Untitled")
        XCTAssertEqual(NotesStore.extractTitle(from: "\n# \n  \n", fallback: "Untitled"), "Untitled")
        XCTAssertEqual(NotesStore.extractTitle(from: "only line", fallback: "x"), "only line")
        XCTAssertEqual(NotesStore.extractTitle(from: String(repeating: "w", count: 60), fallback: "x").count, 48)
    }

    // MARK: P0-1: a chord after a burst waits for the keys, not a stretched stall

    func testABigNotesWaitIsNeverStretchedPastItsTimeout() {
        var order = KeyOrder<Int>()
        order.sent(at: 0, patience: KeyOrder<Int>.bigNoteTimeout, to: .notes)
        for beat in stride(from: 0.05, through: 0.5, by: 0.05) { order.beat(at: beat) }
        order.beat(at: 3.0)                                // a 2.5 s stall
        XCTAssertEqual(order.patience, KeyOrder<Int>.bigNoteTimeout)
        XCTAssertTrue(order.settled(at: 3.0 + KeyOrder<Int>.bigNoteTimeout))
    }

    func testTheLastKeyArrivingLetsTheChordRunAtOnce() {
        var order = KeyOrder<String>()
        for t in 0..<160 { order.sent(at: Double(t) * 0.001, patience: KeyOrder<String>.bigNoteTimeout, to: .notes) }
        XCTAssertFalse(order.admitChord("close", at: 0.2))
        for t in 0..<160 { order.arrived(at: 0.2 + Double(t) * 0.003, from: .notes) }
        XCTAssertEqual(order.release(at: 0.7), ["close"], "no wait once the editor took every key")
    }

    // MARK: P0-1 half cut: a page's keydown report never pays a note's key debt

    func testAPageReportNeverPaysANotesDebt() {
        var order = KeyOrder<String>()
        order.sent(at: 0, patience: KeyOrder<String>.bigNoteTimeout, to: .notes)
        order.sent(at: 0.01, patience: KeyOrder<String>.bigNoteTimeout, to: .notes)
        XCTAssertFalse(order.arrived(at: 0.02, from: .page), "nothing is owed to a page")
        XCTAssertEqual(order.pending, 2)
        XCTAssertFalse(order.admitChord("close", at: 0.03))
        XCTAssertTrue(order.arrived(at: 0.04, from: .notes))
        XCTAssertEqual(order.release(at: 0.05), [], "one key still owed")
        XCTAssertTrue(order.arrived(at: 0.06, from: .notes))
        XCTAssertEqual(order.release(at: 0.06), ["close"])
        XCTAssertTrue(order.owed.isEmpty)
    }

    func testEachSinkPaysOnlyItsOwnKeys() {
        var order = KeyOrder<Int>()
        order.sent(at: 0, to: .page)
        order.sent(at: 0.01, to: .notes)
        XCTAssertTrue(order.arrived(at: 0.02, from: .page))
        XCTAssertFalse(order.arrived(at: 0.03, from: .page), "a second page report pays nothing")
        XCTAssertEqual(order.pending, 1)
        XCTAssertTrue(order.arrived(at: 0.04, from: .notes))
        XCTAssertEqual(order.pending, 0)
        XCTAssertFalse(order.arrived(at: 0.05, from: .notes), "a note edit nobody typed pays nothing")
    }

    func testAWrittenOffDebtForgetsItsSinks() {
        var order = KeyOrder<Int>()
        order.sent(at: 0, to: .notes)
        order.sent(at: 1.0, to: .page)                     // the note's key was written off first
        XCTAssertEqual(order.owed, [.page: 1])
        XCTAssertFalse(order.arrived(at: 1.01, from: .notes))
    }
}
