import XCTest
import CoreGraphics

/// R22h: a scroll the user makes while a restored reload loads (or a page that manages its own scroll) is never undone,
/// a guest pop-out moves itself on a send and every window action ends the guest without touching the active
/// workspace's own windows, and only a page reverting the zoom (with no key or focus change) counts as a fight.
final class R22hFixTests: XCTestCase {
    private let area = CGRect(x: 10, y: 38, width: 1174, height: 788)

    // MARK: S-1 / S-2: leave the scroll alone

    func testRestoreAndSettlesSitBehindTheLeaveAloneFlags() {
        XCTAssertEqual(WebModeReload.leftAlone, "window.__opadManualTouched === true || window.__opadPageManualScroll === true")
        XCTAssertTrue(WebModeReload.settleScript(scrollX: 0, scrollY: 1500, token: 3).contains("!(\(WebModeReload.leftAlone))"))
        let restore = WebModeReload.restoreReportingScript(scrollX: 0, scrollY: 1500, token: 3)
        XCTAssertTrue(restore.hasPrefix("(\(WebModeReload.leftAlone)) ? ({ skipped: true }) : "), "checked before the restore runs")
        XCTAssertTrue(restore.contains("__opadReloadToken = 3"))
    }

    func testSkippedRestoreQueuesNoSettles() {
        XCTAssertTrue(WebModeReload.restoreSkipped(["skipped": true]))
        XCTAssertFalse(WebModeReload.restoreSkipped(["x": 0, "y": 1500]))
        XCTAssertFalse(WebModeReload.restoreSkipped(nil))
        XCTAssertNotNil(WebModeReload.scroll(from: ["x": 0, "y": 1500]), "the not-skipped shape is unchanged")
    }

    func testDocumentStartMarksTheUsersPressAndThePagesManualSetting() {
        let script = WebModeReload.manualRestoreScript(scrollX: 0, scrollY: 2400)
        XCTAssertTrue(script.contains("window.__opadManualTouched = false; window.__opadPageManualScroll = false;"))
        XCTAssertTrue(script.contains("window.__opadPageManualScroll = wish === 'manual'"), "the page setting it through the shim")
        XCTAssertTrue(script.contains("&& !ours) window.__opadPageManualScroll = true"), "an entry that already was (R22i: not our own leftover)")
        XCTAssertTrue(script.contains("const mark = () => { window.__opadManualTouched = true; };"))
        XCTAssertTrue(script.contains("if (!(\(WebModeReload.leftAlone)) && "), "the DCL / load put checks it")
    }

    // MARK: w-G1 / w-G2: guest focus

    private func deskWithPinnedPopout() -> (Desktop, pop: UUID, host: UUID) {
        var desk = Desktop(config: Config())
        var ws2 = Workspace()
        for _ in 0..<2 { _ = ws2.add(Tile(kind: .terminal), in: area) }
        let pop = ws2.root!.tiles[1].id
        XCTAssertTrue(ws2.togglePinnedPopout(pop, in: area))
        var ws1 = Workspace()
        _ = ws1.add(Tile(kind: .terminal), in: area)
        desk.spaces[0] = ws1
        desk.spaces[1] = ws2
        desk.active = 0
        return (desk, pop, ws1.root!.tiles[0].id)
    }

    private func count(_ id: UUID, in desk: Desktop) -> Int {
        desk.spaces.reduce(0) { $0 + ($1.root?.tiles.filter { $0.id == id }.count ?? 0) }
    }

    func testBareDirectionsAndWindowActionsEndTheGuest() {
        for action in ["left", "right", "up", "down", "send3", "swap-left", "move-left", "resize-left",
                       "fullscreen", "monocle", "minimize", "focus-left"] {
            XCTAssertTrue(GuestFocus.ends(action), action)
        }
        for action in ["paste", "copy", "zoom-in", "reload", "leftover"] {
            XCTAssertFalse(GuestFocus.ends(action), action)
        }
    }

    func testSendMovesTheGuestItselfToEveryWorkspace() {
        for target in 0..<9 {
            var (desk, pop, host) = deskWithPinnedPopout()
            let owner = 1
            let ownerOther = desk.spaces[owner].root!.tiles[0].id
            XCTAssertTrue(desk.focusGuest(pop))
            XCTAssertTrue(desk.sendGuest(to: target, in: area), "send\(target + 1)")
            XCTAssertNil(desk.guest, "send\(target + 1)")
            XCTAssertEqual(desk.active, target)
            XCTAssertEqual(count(pop, in: desk), 1, "send\(target + 1): exactly one copy")
            XCTAssertEqual(desk.spaces[target].root?.tiles.contains { $0.id == pop }, true)
            XCTAssertEqual(desk.spaces[0].root?.tiles.contains { $0.id == host }, true, "send\(target + 1): ws1's own window stays")
            XCTAssertEqual(desk.spaces[owner].root?.tiles.contains { $0.id == ownerOther }, true, "the owner's other window stays")
            XCTAssertEqual(desk.spaces[target].focus, pop)
            if target != owner {
                XCTAssertEqual(desk.spaces[owner].focus, ownerOther, "the owner keeps a focus of its own")
                XCTAssertEqual(desk.spaces[0].root?.tiles.count, target == 0 ? 2 : 1)
            }
        }
    }

    func testSendWithoutAGuestDoesNothing() {
        var (desk, pop, _) = deskWithPinnedPopout()
        XCTAssertFalse(desk.sendGuest(to: 2, in: area))
        XCTAssertEqual(count(pop, in: desk), 1)
        XCTAssertEqual(desk.active, 0)
    }

    func testScratchpadNeverTakesAGuestFromTheActiveWorkspace() {
        var (desk, pop, host) = deskWithPinnedPopout()
        XCTAssertTrue(desk.focusGuest(pop))
        XCTAssertFalse(desk.moveScratchpad(in: area))
        XCTAssertNil(desk.scratchpad)
        XCTAssertEqual(desk.spaces[0].root?.tiles.map(\.id), [host], "ws1's window was not closed")
        XCTAssertEqual(count(pop, in: desk), 1)
    }

    // MARK: Z-H1: only a revert is a fight

    func testFightCountsOnlyARevertWithNoKeyOrFocusSinceOurWrite() {
        let script = ZoomScript.source(zoom: 2, tile: 834, bare: 834)
        XCTAssertTrue(script.contains("< \(ZoomScript.answerMs) && !((window.__opadZoomInputAt || -1e9) >= window.__opadZoomWroteAt) && window.__opadZoomReverted()"))
        XCTAssertTrue(script.contains("window.__opadZoomBase = "))
        XCTAssertTrue(script.contains("'keydown', 'mousedown', 'pointerdown', 'touchstart', 'focusin', 'focusout'"))
        // Z-N1 stays as it was.
        XCTAssertTrue(script.contains("fight.answers.length >= \(ZoomScript.fightAnswers)"))
        XCTAssertEqual(ZoomScript.fightAnswers, 5)
        XCTAssertEqual(ZoomScript.fightWindowMs, 1000)
        XCTAssertEqual(ZoomScript.answerMs, 100)
    }
}
