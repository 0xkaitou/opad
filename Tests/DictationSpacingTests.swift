import XCTest

/// Dictated words never glue onto their neighbours and never leave a double space.
final class DictationSpacingTests: XCTestCase {
    func testEmptyFieldGetsNoLeadingSpaceButATrailingOne() {
        XCTAssertEqual(DictationSpacing.spaced("hello world", before: nil), "hello world ")
        XCTAssertEqual(DictationSpacing.spaced("", before: "a"), "")
    }

    func testBackToBackDictationsGetExactlyOneSpace() {
        let first = DictationSpacing.spaced("hello", before: nil)
        let second = DictationSpacing.spaced("world", before: first.last)
        XCTAssertEqual(first + second, "hello world ")
        XCTAssertFalse((first + second).contains("  "))
        // A dictation that already ends in a space keeps just that one.
        XCTAssertEqual(DictationSpacing.spaced("done ", before: nil), "done ")
        XCTAssertEqual(DictationSpacing.spaced(" again", before: " "), " again ")
    }

    func testTypingThenDictating() {
        XCTAssertEqual(DictationSpacing.spaced("there", before: "i"), " there ")
        XCTAssertEqual(DictationSpacing.spaced("there", before: " "), "there ")
        XCTAssertEqual(DictationSpacing.spaced("there", before: "\n"), "there ")
        XCTAssertEqual(DictationSpacing.spaced("there", before: "\t"), "there ")
        XCTAssertEqual(DictationSpacing.spaced("there", before: "."), " there ")
    }

    func testDictatingThenTyping() {
        // The trailing space means the next typed word starts fresh.
        let text = "Hi" + DictationSpacing.spaced("how are you", before: "i") + "ok"
        XCTAssertEqual(text, "Hi how are you ok")
    }

    func testPunctuation() {
        for closer in [".", ",", "!", "?", ";", ":", ")", "]", "}"] {
            XCTAssertEqual(DictationSpacing.spaced(closer + " next", before: "d"), closer + " next ", closer)
        }
        for opener: Character in ["(", "[", "{", "\"", "'", "/"] {
            XCTAssertEqual(DictationSpacing.spaced("word", before: opener), "word ", String(opener))
        }
        XCTAssertFalse(DictationSpacing.spaceAfter(nil))
        XCTAssertTrue(DictationSpacing.spaceAfter("é"))
        XCTAssertTrue(DictationSpacing.spaceAfter("7"))
    }

    func testPageCandidates() {
        XCTAssertEqual(DictationSpacing.candidates("hi").plain, "hi ")
        XCTAssertEqual(DictationSpacing.candidates("hi").led, " hi ")
        XCTAssertEqual(DictationSpacing.candidates(", then").led, ", then ", "a closer never takes a lead")
    }

    func testTerminalCellLookup() {
        // "ab" then a wide character in cells 2-3, then "c": the row's widths are [1, 1, 2, 0, 1].
        let widths = [1, 1, 2, 0, 1, 1, 1]
        XCTAssertEqual(DictationSpacing.character(atColumn: 0, text: "ab漢c", cellWidths: widths), "a")
        XCTAssertEqual(DictationSpacing.character(atColumn: 2, text: "ab漢c", cellWidths: widths), "漢")
        XCTAssertEqual(DictationSpacing.character(atColumn: 3, text: "ab漢c", cellWidths: widths), "漢")
        XCTAssertEqual(DictationSpacing.character(atColumn: 4, text: "ab漢c", cellWidths: widths), "c")
        XCTAssertEqual(DictationSpacing.character(atColumn: 5, text: "ab漢c", cellWidths: widths), " ", "a blank cell")
        XCTAssertNil(DictationSpacing.character(atColumn: -1, text: "ab", cellWidths: widths))
    }

    func testPreRollBufferMaintainsChronologicalRollingWindow() {
        var ring = DictationPreRollBuffer(capacity: 6)
        XCTAssertEqual(ring.count, 0)
        XCTAssertEqual(ring.drain(), [])

        ring.append([1, 2, 3, 4])
        XCTAssertEqual(ring.count, 4)
        XCTAssertEqual(ring.drain(), [1, 2, 3, 4])

        // Wraps cleanly across boundary while preserving chronological order.
        ring.append([5, 6, 7, 8])
        XCTAssertEqual(ring.count, 6)
        XCTAssertEqual(ring.drain(), [3, 4, 5, 6, 7, 8])

        // Chunk larger than capacity keeps only the most recent `capacity` samples.
        ring.append([10, 11, 12, 13, 14, 15, 16, 17])
        XCTAssertEqual(ring.count, 6)
        XCTAssertEqual(ring.drain(), [12, 13, 14, 15, 16, 17])

        ring.clear()
        XCTAssertEqual(ring.count, 0)
        XCTAssertEqual(ring.drain(), [])
    }

    func testAudioBufferSeedsPreRollAheadOfLiveSamples() {
        var preRoll = DictationPreRollBuffer(capacity: 4)
        preRoll.append([100, 200, 300, 400, 500])
        var utterance = DictationAudioBuffer(initialSamples: preRoll.drain())
        utterance.append([600, 700])
        XCTAssertEqual(utterance.samples, [200, 300, 400, 500, 600, 700])
        XCTAssertEqual(DictationPreRollBuffer.defaultCapacity, 4_000, "250 ms at 16 kHz")
    }
}
