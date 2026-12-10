import XCTest
import CoreGraphics

/// R24j: one rule keeps keys off a window hidden under a pinned pop-out (⌥]/⌥[ skip it, monocle/fullscreen exit and a
/// tap on its sliver end on a seen window or the cover), a large note marks itself dirty without copying its text per
/// key, a form-only page is never "blank", Return clicks only native buttons and links, a textarea's Return is a line
/// break, and a flick's momentum counts as the user's scroll.
final class R24jFixTests: XCTestCase {
    private let area = CGRect(x: 10, y: 38, width: 1174, height: 788)

    /// ws1: `count` tiles side by side, focus on the leftmost. ws2: a pinned pop-out with `cover(frames)` as its frame.
    private func desk(count: Int = 3, cover: ([CGRect]) -> CGRect) -> (Desktop, pop: UUID, tiles: [UUID]) {
        var desk = Desktop(config: Config())
        var ws1 = Workspace()
        for _ in 0..<count { _ = ws1.add(Tile(kind: .terminal), in: area) }
        let frames = ws1.tiledFrames(in: area).sorted { ($0.1.minX, $0.1.minY) < ($1.1.minX, $1.1.minY) }
        ws1.focus = frames[0].0.id
        var ws2 = Workspace()
        for _ in 0..<2 { _ = ws2.add(Tile(kind: .terminal), in: area) }
        let pop = ws2.root!.tiles[1].id
        XCTAssertTrue(ws2.togglePinnedPopout(pop, in: area))
        ws2.setPopoutFrame(pop, cover(frames.map(\.1)), in: area)
        desk.spaces[0] = ws1
        desk.spaces[1] = ws2
        desk.active = 0
        return (desk, pop, frames.map(\.0.id))
    }

    private func whole(_ frame: CGRect) -> CGRect {
        let top = max(area.minY + FloatingLayout.titlebarHeight, frame.minY)
        return CGRect(x: frame.minX - 4, y: top, width: frame.width + 8, height: frame.maxY - top + 4)
    }

    // MARK: w-K1: ⌥]/⌥[ skip covered windows

    func testCycleFocusSkipsACoveredWindow() {
        var (desk, _, tiles) = desk { self.whole($0[1]) }
        let covered = desk.coveredTiles(in: area)
        XCTAssertEqual(covered, [tiles[1]])
        desk.current.cycleFocus(forward: true, skipping: covered)
        XCTAssertEqual(desk.current.focus, tiles[2], "the hidden middle window is passed over")
        desk.current.cycleFocus(forward: true, skipping: covered)
        XCTAssertEqual(desk.current.focus, tiles[0])
        desk.current.cycleFocus(forward: false, skipping: covered)
        XCTAssertEqual(desk.current.focus, tiles[2])
    }

    func testCycleFocusFromACoveredFocusStillMoves() {
        var (desk, _, tiles) = desk { self.whole($0[1]) }
        desk.current.focus = tiles[1]
        desk.current.cycleFocus(forward: true, skipping: desk.coveredTiles(in: area))
        XCTAssertEqual(desk.current.focus, tiles[2])
    }

    func testNothingIsCoveredInMonocleOrFullscreen() {
        var (desk, _, tiles) = desk { self.whole($0[1]) }
        desk.current.focus = tiles[1]
        XCTAssertTrue(desk.focusCovered(in: area))
        desk.current.toggleMonocle()
        XCTAssertFalse(desk.focusCovered(in: area), "a monocle window is drawn over the pop-outs' slot")
        XCTAssertTrue(desk.coveredTiles(in: area).isEmpty)
        desk.current.toggleMonocle()
        XCTAssertTrue(desk.current.toggleFullscreen())
        XCTAssertFalse(desk.focusCovered(in: area))
    }

    // MARK: w-K2 / w-K3: the one rule

    func testStayingOnACoveredWindowMovesToASeenOne() {
        // Monocle or fullscreen ended (or Esc) with the focus on the hidden window: no move happened, so uncover.
        var (desk, _, tiles) = desk { self.whole($0[1]) }
        desk.current.focus = tiles[1]
        desk.keepFocusUncovered(from: tiles[1], in: area)
        XCTAssertNil(desk.guest)
        XCTAssertNotEqual(desk.current.focus, tiles[1])
        XCTAssertFalse(desk.focusCovered(in: area))
    }

    func testMovingOntoACoveredWindowGivesTheCoverTheKeys() {
        // A tap on the hidden window's sliver: the cover takes the keys, the own focus returns to the seen window.
        var (desk, pop, tiles) = desk { self.whole($0[1]) }
        desk.current.focus = tiles[1]
        desk.keepFocusUncovered(from: tiles[0], in: area)
        XCTAssertEqual(desk.guest?.tile, pop)
        XCTAssertEqual(desk.current.focus, tiles[0])
    }

    func testMovingOntoACoveredWindowFromNothingSeenUsesTheNearestSeenWindow() {
        var (desk, pop, tiles) = desk { self.whole($0[1]) }
        desk.current.focus = tiles[1]
        desk.keepFocusUncovered(from: nil, in: area)
        XCTAssertEqual(desk.guest?.tile, pop)
        XCTAssertNotEqual(desk.current.focus, tiles[1])
        XCTAssertNil(desk.coveringPopout(of: desk.current.focus!, in: area))
    }

    func testEveryWindowCoveredStillEndsOnTheCover() {
        var (desk, pop, tiles) = desk(count: 1) { self.whole($0[0]) }
        desk.keepFocusUncovered(from: nil, in: area)
        XCTAssertEqual(desk.guest?.tile, pop)
        XCTAssertEqual(desk.current.focus, tiles[0])
    }

    func testASeenFocusIsLeftAlone() {
        var (desk, _, tiles) = desk { self.whole($0[1]) }
        desk.keepFocusUncovered(from: tiles[2], in: area)
        XCTAssertNil(desk.guest)
        XCTAssertEqual(desk.current.focus, tiles[0])
    }

    // MARK: k-NEW-P0-2: a large note

    func testLargeNotesDeferTheirBindingPush() {
        XCTAssertFalse(NotesLiveSync.defers(length: 5_000))
        XCTAssertTrue(NotesLiveSync.defers(length: 300_000))
        XCTAssertLessThan(NotesLiveSync.pushDelay, 1)
    }

    func testEditedLiveMarksDirtyOnceFromTheLiveEditor() {
        let buffers = NotesBuffers()
        let tile = UUID()
        var text = "big note"
        var reads = 0
        buffers.attach(tile) { reads += 1; return text }
        buffers.editedLive(tile, noteID: "n")
        XCTAssertEqual(buffers.dirty[tile], .init(noteID: "n", content: "big note"))
        text = "big note!"
        buffers.editedLive(tile, noteID: "n")
        XCTAssertEqual(reads, 1, "later keys never copy the whole text")
        var disk: [String: String] = [:]
        buffers.flushAll { disk[$0] = $1 }
        XCTAssertEqual(disk["n"], "big note!", "the flush reads the live editor, so the last key is kept")
    }

    func testEditedLiveNeverQueuesForAClosedTile() {
        let buffers = NotesBuffers()
        let tile = UUID()
        buffers.close(tile) { _, _ in }
        buffers.editedLive(tile, noteID: "n")
        XCTAssertNil(buffers.dirty[tile])
        buffers.editedLive(UUID(), noteID: "")
        XCTAssertTrue(buffers.dirty.isEmpty)
    }

    // MARK: k-NEW-P1-1 / d-N3 / d-N4 / s-K1: page scripts

    func testFormControlsCountAsContent() {
        for kind in ["textarea", "select", "[contenteditable]", "input", "button", "canvas", "svg", "img", "video"] {
            XCTAssertTrue(BlankPageCheck.contentSelector.contains(kind), kind)
        }
        XCTAssertTrue(BlankPageCheck.script.contains(BlankPageCheck.contentSelector))
    }

    func testReturnClicksOnlyNativeButtonsAndLinks() {
        let script = WebKeyEmulation.script(.enter)
        XCTAssertFalse(script.contains("[role=button]"), "WebKit never clicks an ARIA button on Return; its own handler acts")
        XCTAssertFalse(script.contains("[role=link]"))
        XCTAssertTrue(script.contains("insertLineBreak"), "a textarea's Return is a line break")
    }

    func testAFlicksMomentumCountsAsTheUsersScroll() {
        let script = WebModeReload.manualRestoreScript(scrollX: 0, scrollY: 2400)
        XCTAssertTrue(script.contains("addEventListener('scroll'"))
        XCTAssertTrue(script.contains("\(WebModeReload.momentumMs)"))
        XCTAssertTrue(script.contains("touchend"))
    }
}
