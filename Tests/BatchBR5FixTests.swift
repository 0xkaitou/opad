import XCTest
import Foundation

/// Batch B r5: a stale copy of the editor's own text never overwrites newer keys, and a canonically equivalent edit
/// (NFC to NFD) still counts as a change for autosave.
final class BatchBR5FixTests: XCTestCase {
    private let body = String(repeating: "lorem ipsum dolor sit amet ", count: 8)

    /// Replays a big note: every key's push is remembered, the binding then hands back an early push that has fallen
    /// out of `pushed`, after newer keys. Value-only, that is `.outside` and the editor would be overwritten.
    func testAStaleDeferredPushAfterNewerEditsIsNeverOutsideWithoutASourceBump() {
        var pushed: [String] = [body]
        var typed = body
        var revision = 0
        var stale = ""
        for i in 0..<(NotesTextSync.memory + 8) {
            typed += String(i % 10)
            revision += 1
            pushed = NotesTextSync.remember(String(decoding: Array(typed.utf8), as: UTF8.self), in: pushed)
            if i == 2 { stale = String(decoding: Array(typed.utf8), as: UTF8.self) }
        }
        let live = typed + "W" // one more key, not pushed yet
        revision += 1
        let decided = NotesTextSync.decide(binding: stale, pushed: pushed, revision: revision, pushedRevision: revision - 1,
                                           editor: { live })
        XCTAssertEqual(decided, .outside, "value-only: the stale copy looks foreign")

        let applied = 3
        let kept = NotesTextSync.resolve(decided, source: applied, applied: applied)
        XCTAssertEqual(kept.decision, .behind, "no outside set happened: the editor's keys stay")
        XCTAssertTrue(kept.forcePush, "the editor pushes its newer text over the stale binding")
        for decision in [NotesTextSync.Decision.inSync, .behind, .outside] {
            XCTAssertNotEqual(NotesTextSync.resolve(decision, source: applied, applied: applied).decision, .outside)
        }
    }

    func testAnOutsideSetStillReplacesTheEditor() {
        XCTAssertEqual(NotesTextSync.resolve(.outside, source: 4, applied: 3).decision, .outside, "a loaded note")
        XCTAssertEqual(NotesTextSync.resolve(.behind, source: 4, applied: 3).decision, .outside,
                       "a switched note that equals an old push by value still replaces the editor")
        XCTAssertEqual(NotesTextSync.resolve(.inSync, source: 4, applied: 3).decision, .inSync, "same text: nothing to do")
        XCTAssertFalse(NotesTextSync.resolve(.outside, source: 4, applied: 3).forcePush)
        XCTAssertEqual(NotesTextSync.resolve(.outside, source: nil, applied: nil).decision, .outside, "no source: value only")
    }

    func testByteTextSeesANormalisationOnlyEdit() {
        for pad in ["", body] {
            let composed = pad + "caf\u{E9}", decomposed = pad + "cafe\u{301}"
            XCTAssertEqual(composed, decomposed, "Swift's == hides the edit")
            XCTAssertNotEqual(ByteText(composed), ByteText(decomposed), "the autosave trigger sees it")
            XCTAssertEqual(ByteText(composed), ByteText(String(decoding: Array(composed.utf8), as: UTF8.self)))
            XCTAssertTrue(NotesStore.needsSave(content: decomposed, lastSaved: composed))
        }
    }
}
