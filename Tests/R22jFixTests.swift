import XCTest
import CoreGraphics

/// R22j: the active workspace's own focus never parks on a window hidden under another workspace's pinned pop-out
/// (w-J1), the guest pop-out holding the keys is drawn above every other pinned pop-out (w-J2), a window covered all
/// but a sliver counts as covered (w-J3), a short finger drag before load is not a scroll (s-J2), a #fragment reload is
/// held at the restored spot through every early fragment scroll (s-N3), and Esc in fullscreen reaches the page's own
/// open dialog, modal or select menu first (zj-N2/N3).
final class R22jFixTests: XCTestCase {
    private let area = CGRect(x: 10, y: 38, width: 1174, height: 788)

    /// ws1: `count` tiles side by side, focus on the leftmost. ws2: a pinned pop-out with `cover(frames)` as its frame.
    private func desk(count: Int = 2, cover: ([CGRect]) -> CGRect) -> (Desktop, pop: UUID, tiles: [UUID]) {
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

    /// A pop-out frame whose body plus titlebar covers `frame` whole.
    private func whole(_ frame: CGRect) -> CGRect {
        let top = max(area.minY + FloatingLayout.titlebarHeight, frame.minY)
        return CGRect(x: frame.minX - 4, y: top, width: frame.width + 8, height: frame.maxY - top + 4)
    }

    // MARK: w-J1

    func testDirectionIntoACoveredWindowLeavesTheOwnFocusOnTheSeenWindow() {
        var (desk, pop, tiles) = desk { self.whole($0[1]) }
        desk.moveFocus(.right, in: area)
        XCTAssertEqual(desk.guest?.tile, pop, "the covering pop-out takes the keys")
        XCTAssertEqual(desk.current.focus, tiles[0], "the workspace's own focus stays on the window you can see")
        desk.guest = nil
        XCTAssertEqual(desk.focusedTile?.id, tiles[0], "ending the guest leaves the keys on a seen window")
    }

    func testUncoverFocusMovesOffAHiddenWindowToTheNearestSeenOne() {
        var (desk, _, tiles) = desk(count: 3) { self.whole($0[2]) }
        desk.current.focus = tiles[2]
        desk.uncoverFocus(in: area)
        XCTAssertNil(desk.guest)
        XCTAssertNotEqual(desk.current.focus, tiles[2])
        XCTAssertNil(desk.coveringPopout(of: desk.current.focus!, in: area), "a window you can see")
    }

    func testUncoverFocusWithEveryWindowCoveredGivesThePopoutTheKeys() {
        var (desk, pop, tiles) = desk(count: 1) { self.whole($0[0]) }
        XCTAssertEqual(desk.current.focus, tiles[0])
        desk.uncoverFocus(in: area)
        XCTAssertEqual(desk.guest?.tile, pop)
    }

    func testUncoverFocusLeavesASeenFocusAndAGuestAlone() {
        var (desk, pop, tiles) = desk { self.whole($0[1]) }
        desk.uncoverFocus(in: area)
        XCTAssertEqual(desk.current.focus, tiles[0])
        XCTAssertNil(desk.guest)
        desk.current.focus = tiles[1]
        XCTAssertTrue(desk.focusGuest(pop))
        desk.uncoverFocus(in: area)
        XCTAssertEqual(desk.current.focus, tiles[1], "nothing changes while a guest holds")
    }

    // MARK: w-J2

    func testTheGuestPopoutIsDrawnAboveOtherPinnedPopouts() {
        var desk = Desktop(config: Config())
        desk.spaces[0] = Workspace()
        _ = desk.spaces[0].add(Tile(kind: .terminal), in: area)
        var pops: [UUID] = []
        for index in 1...2 {
            var ws = Workspace()
            for _ in 0..<2 { _ = ws.add(Tile(kind: .terminal), in: area) }
            let pop = ws.root!.tiles[1].id
            XCTAssertTrue(ws.togglePinnedPopout(pop, in: area))
            desk.spaces[index] = ws
            pops.append(pop)
        }
        let plain = PopoutLayer.placements(spaces: desk.spaces, active: 0, area: area).map(\.tile.id)
        XCTAssertEqual(plain, pops, "workspace order")
        let raised = PopoutLayer.placements(spaces: desk.spaces, active: 0, area: area, raised: pops[0]).map(\.tile.id)
        XCTAssertEqual(raised, [pops[1], pops[0]], "the guest is last, so drawn on top")
        XCTAssertEqual(PopoutLayer.placements(spaces: desk.spaces, active: 0, area: area, raised: UUID()).map(\.tile.id), pops)
    }

    // MARK: w-J3

    func testAWindowCoveredAllButASliverCountsAsCovered() {
        let frame = CGRect(x: 0, y: 0, width: 600, height: 700)
        XCTAssertTrue(Desktop.covers(frame, frame))
        XCTAssertTrue(Desktop.covers(CGRect(x: 30, y: 0, width: 600, height: 700), frame), "a 30 pt strip is a sliver")
        XCTAssertTrue(Desktop.covers(CGRect(x: 0, y: 0, width: 600, height: 570), frame), "81% covered")
        XCTAssertFalse(Desktop.covers(CGRect(x: 200, y: 0, width: 600, height: 700), frame), "a third left showing")
        XCTAssertFalse(Desktop.covers(CGRect(x: 100, y: 100, width: 200, height: 200), frame))
        XCTAssertFalse(Desktop.covers(CGRect(x: 700, y: 0, width: 100, height: 100), frame), "no overlap")
    }

    func testDirectionIntoAWindowCoveredButASliverFocusesThePopout() {
        var (desk, pop, tiles) = desk { frames in
            var r = self.whole(frames[1]); r.origin.x += 30; return r
        }
        XCTAssertEqual(desk.coveringPopout(of: tiles[1], in: area), pop)
        desk.moveFocus(.right, in: area)
        XCTAssertEqual(desk.guest?.tile, pop)
    }

    // MARK: s-J2 / s-N3

    func testFingerSlopIsAboveThePanThreshold() {
        XCTAssertEqual(WebModeReload.touchSlop, 24)
        XCTAssertTrue(WebModeReload.manualRestoreScript(scrollX: 0, scrollY: 2400).contains("> 24) mark();"))
    }

    func testFragmentAnswerSkipsItsOwnScrollAndAnswersUntilLoad() {
        let script = WebModeReload.manualRestoreScript(scrollX: 0, scrollY: 2400)
        XCTAssertFalse(script.contains("const answer = () => { removeEventListener('scroll', answer);"), "not one-shot")
        XCTAssertTrue(script.contains("const answer = () => { if (!off()) return;"), "an on-spot scroll (our own) is skipped")
        XCTAssertTrue(script.contains("addEventListener('load', () => removeEventListener('scroll', answer), { once: true });"))
    }

    // MARK: zj-N2 / zj-N3

    func testFullscreenEscapeWaitsForThePagesOwnDialogOrMenu() {
        XCTAssertTrue(FullscreenEscape.takes(fullscreen: true, terminal: false, chromeWantsEscape: false, page: .none))
        XCTAssertFalse(FullscreenEscape.takes(fullscreen: true, terminal: false, chromeWantsEscape: false, page: .modal))
        XCTAssertFalse(FullscreenEscape.takes(fullscreen: true, terminal: false, chromeWantsEscape: false, page: .select))
        XCTAssertFalse(FullscreenEscape.takes(fullscreen: true, terminal: false, chromeWantsEscape: true, page: .none))
    }

    func testASelectMenuIsClosedByOneEscAModalWaitsForThePage() {
        XCTAssertEqual(PageEscape.select.afterEscape(), .none, "the next Esc leaves fullscreen")
        XCTAssertEqual(PageEscape.modal.afterEscape(), .modal, "until the page says it closed")
        XCTAssertEqual(PageEscape.none.afterEscape(), .none)
        XCTAssertEqual(PageEscape(rawValue: ""), PageEscape.none)
        XCTAssertEqual(PageEscape(rawValue: "modal"), .modal)
        XCTAssertNil(PageEscape(rawValue: "bogus"))
    }
}
