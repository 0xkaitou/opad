import XCTest
import UIKit

/// R24f: a closed Notes tile can never write a stale copy, the page counts as the last field typed in, chrome fields
/// keep their caret, plain keys run with UIKit's own modifiers, and plain new floating windows take a free slot.
final class R24fFixTests: XCTestCase {

    // MARK: n-P0-1: a closed Notes tile never queues a stale buffer

    /// The tester's repro: open, edit V-a, close at 0 ms, open, edit V-b, save, close, then ⌥O / a workspace switch.
    func testClosedTileNeverOverwritesNewerText() {
        let buffers = NotesBuffers()
        var disk: [String: String] = ["n": "base"]
        let write: (String, String) throws -> Void = { disk[$0] = $1 }
        let first = UUID(), second = UUID()

        buffers.edited(first, noteID: "n", content: "base V-a")
        XCTAssertTrue(buffers.close(first, write: write), "⌥W writes the last keys at once")
        XCTAssertEqual(disk["n"], "base V-a")
        // The closing tile's late onChange (the 0 ms key) and its late onDisappear flush.
        buffers.edited(first, noteID: "n", content: "base V-a")
        XCTAssertNil(buffers.dirty[first], "a closed tile can never queue a buffer again")
        XCTAssertTrue(buffers.takeWritten(first, noteID: "n", content: "base V-a"))
        buffers.saved(first)
        buffers.detach(first)

        // ⌥O: the new tile loads the file, types V-b and autosaves.
        buffers.flushAll(write: write)
        buffers.edited(second, noteID: "n", content: "base V-a V-b")
        disk["n"] = "base V-a V-b"
        buffers.saved(second)
        buffers.close(second, write: write)

        // The next ⌥O or ⌥2 flushes everything; then the note reopens.
        buffers.flushAll(write: write)
        XCTAssertEqual(disk["n"], "base V-a V-b", "V-b survives")
        XCTAssertTrue(buffers.dirty.isEmpty)
    }

    /// The late flush that finds its text already written clears everything it had pending (NotesTile.flushSave).
    func testTakeWrittenPathLeavesNothingPending() {
        let buffers = NotesBuffers()
        var disk: [String: String] = [:]
        let tile = UUID()
        buffers.edited(tile, noteID: "n", content: "old")
        buffers.flush(tile) { disk[$0] = $1 }
        buffers.edited(tile, noteID: "n", content: "old") // re-added by a late onChange (not a close)
        XCTAssertTrue(buffers.takeWritten(tile, noteID: "n", content: "old"))
        buffers.saved(tile)
        disk["n"] = "newer"
        buffers.flushAll { disk[$0] = $1 }
        XCTAssertEqual(disk["n"], "newer")
    }

    func testClosedTileIsSkippedByFlushAllAndDroppedOnDetach() {
        let buffers = NotesBuffers()
        let tile = UUID()
        XCTAssertFalse(buffers.close(tile) { _, _ in XCTFail("nothing to write") })
        XCTAssertTrue(buffers.isClosed(tile))
        buffers.edited(tile, noteID: "n", content: "late")
        var writes = 0
        buffers.flushAll { _, _ in writes += 1 }
        XCTAssertEqual(writes, 0)
        buffers.detach(tile)
        XCTAssertFalse(buffers.takeWritten(tile, noteID: "n", content: "late"))
        let open = UUID()
        buffers.edited(open, noteID: "m", content: "x")
        XCTAssertFalse(buffers.isClosed(open))
        XCTAssertNotNil(buffers.dirty[open], "an open tile still records its edits")
    }

    // MARK: f-P0-2: the page as the last field

    func testPageLastBeatsOpenFindAndFilter() {
        XCTAssertEqual(ChromeRefocus.target(last: .page, addressOpen: false, findOpen: true, filterOpen: false), .page)
        XCTAssertEqual(ChromeRefocus.target(last: .page, addressOpen: false, findOpen: false, filterOpen: true), .page)
        XCTAssertEqual(ChromeRefocus.target(last: .find, addressOpen: false, findOpen: true, filterOpen: false), .find,
                       "typing in Find after the page puts it back to Find")
    }

    func testOnlyThePageTakingTheKeyboardMakesItLast() {
        XCTAssertTrue(ChromeRefocus.pageTookOver(pageHoldsKeyboard: true, locked: false, panelOpen: false), "a tap into the page")
        XCTAssertFalse(ChromeRefocus.pageTookOver(pageHoldsKeyboard: false, locked: false, panelOpen: false), "another tile took it")
        XCTAssertFalse(ChromeRefocus.pageTookOver(pageHoldsKeyboard: false, locked: true, panelOpen: false), "the lock resigned it")
        XCTAssertFalse(ChromeRefocus.pageTookOver(pageHoldsKeyboard: true, locked: false, panelOpen: true), "Omarchy Menu")
    }

    // MARK: P1-1: the caret survives a refocus

    func testCaretMemoryPerSessionWhileTextUnchanged() {
        let caret = CaretMemory()
        caret.save(token: 3, text: "pqrs", start: 2, end: 2)
        XCTAssertEqual(caret.restore(token: 3, text: "pqrs")?.start, 2)
        XCTAssertEqual(caret.restore(token: 3, text: "pqrs")?.end, 2)
        XCTAssertNil(caret.restore(token: 4, text: "pqrs"), "a new ⌘L session selects all instead")
        XCTAssertNil(caret.restore(token: 3, text: "pqrsX"), "text changed since")
        caret.save(token: 3, text: "ab", start: 9, end: -1)
        XCTAssertEqual(caret.restore(token: 3, text: "ab")?.start, 2, "clamped into the text")
        XCTAssertEqual(caret.restore(token: 3, text: "ab")?.end, 2)
        caret.save(token: 1, text: "héllo", start: 1, end: 4)
        XCTAssertEqual(caret.restore(token: 1, text: "héllo")?.end, 4, "a selection is kept as a range")
        caret.forget()
        XCTAssertNil(caret.restore(token: 1, text: "héllo"))
    }

    // MARK: f-N4: GCKeyboard never adds a modifier to a plain key

    func testPlainKeyRunsWithUIKitFlagsOnly() {
        // "1" after ⌥K with ⌥'s key-up in flight; "," likewise; "K" with a lagging ⇧ from "P".
        XCTAssertEqual(PressModifiers.flags(uikit: [], gc: [.alternate], modifierKey: false), [])
        XCTAssertEqual(PressModifiers.flags(uikit: [.alternate], gc: [.alternate, .shift], modifierKey: false), [.alternate],
                       "⌥K stays ⌥K, not ⌥⇧K")
        XCTAssertEqual(PressModifiers.flags(uikit: [.shift, .command], gc: [], modifierKey: false), [.shift, .command])
        XCTAssertEqual(PressModifiers.flags(uikit: [.alphaShift], gc: [], modifierKey: false), [], "Caps Lock never counts")
    }

    func testModifierKeysAndRightOptionStillUseGCKeyboard() {
        XCTAssertEqual(PressModifiers.flags(uikit: [], gc: [.alternate, .control], modifierKey: true), [.alternate, .control],
                       "a bare modifier press still sees a swallowed one")
        XCTAssertTrue(PressModifiers.rightOption(uikit: [.alternate], rightDown: true, modifierKey: false),
                      "UIKit says ⌥ is down: GCKeyboard tells it is the right one")
        XCTAssertFalse(PressModifiers.rightOption(uikit: [], rightDown: true, modifierKey: false),
                       "a stale right ⌥ never turns a digit into a chord")
        XCTAssertFalse(PressModifiers.rightOption(uikit: [.alternate], rightDown: false, modifierKey: false))
        XCTAssertTrue(PressModifiers.rightOption(uikit: [], rightDown: true, modifierKey: true), "the Right Option key itself")
    }

    // MARK: P2-1: plain floating windows take a free slot

    func testFloatingTerminalsNeverLandOnAnEarlierWindow() {
        let area = CGRect(x: 0, y: 0, width: 1012, height: 1330)
        var ws = Workspace()
        ws.setMode(.floating, in: area)
        var ids: [UUID] = []
        for _ in 0..<7 {
            let tile = Tile(kind: .terminal)
            guard ws.add(tile, in: area) else { break }
            ws.floatNewTile(tile.id, in: area)
            ids.append(tile.id)
        }
        XCTAssertGreaterThanOrEqual(ids.count, 6)
        let frames = ids.compactMap { ws.floating?.frames[$0] }
        for n in 0..<4 {
            XCTAssertEqual(frames[n], FloatingLayout.openFrame(in: area, cascadeIndex: n), "the first four keep the stock cascade")
        }
        for (n, frame) in frames.enumerated() {
            XCTAssertFalse(frames[..<n].contains { abs($0.minX - frame.minX) < 1 && abs($0.minY - frame.minY) < 1 },
                           "window \(n + 1) at \(frame) sits exactly on an earlier one")
            XCTAssertTrue(area.contains(frame))
        }
        let fifth = frames[4]
        XCTAssertFalse(frames[..<4].contains { TUIFloatRule.coversTitlebar($0, of: fifth) }, "the 5th hides no titlebar")
    }

    func testFloatingTerminalAfterTUIsKeepsTheirBars() {
        let area = CGRect(x: 0, y: 0, width: 1012, height: 1330)
        var ws = Workspace()
        ws.setMode(.floating, in: area)
        var placed: [CGRect] = []
        for _ in 0..<2 {
            let tile = Tile(kind: .terminal)
            XCTAssertTrue(ws.add(tile, in: area))
            ws.floatNewTile(tile.id, in: area)
            placed.append(ws.floating!.frames[tile.id]!)
        }
        // A TUI parked where the next cascade slot would land.
        let tui = Tile(kind: .terminal)
        XCTAssertTrue(ws.add(tui, in: area))
        var state = ws.floating!
        state.frames[tui.id] = FloatingLayout.openFrame(in: area, cascadeIndex: 2)
        state.order.append(tui.id)
        ws.floating = state
        placed.append(state.frames[tui.id]!)
        let next = Tile(kind: .terminal)
        XCTAssertTrue(ws.add(next, in: area))
        ws.floatNewTile(next.id, in: area)
        let frame = ws.floating!.frames[next.id]!
        XCTAssertFalse(placed.contains { TUIFloatRule.coversTitlebar($0, of: frame) }, "\(frame) hides a bar in \(placed)")
    }
}
