import XCTest
import CoreGraphics

/// R22g: a page fighting the zoom watch is given up on, a crash-looping page reloads once, a page's own viewport edit
/// on top of ours never becomes its base, settle passes belong to one load and history item, app-restored reloads turn
/// WebKit's own restore off (at 100% too), and a pinned pop-out on another workspace can hold the keys.
final class R22gFixTests: XCTestCase {

    // MARK: Z-N1: crash reload cap

    func testCrashReloadsOncePerPageThenShowsTheBanner() {
        var policy = CrashReload()
        let page = URL(string: "https://example.com/hang")!
        XCTAssertTrue(policy.autoReloads(page, now: 100), "the first crash reloads")
        XCTAssertFalse(policy.autoReloads(page, now: 125), "a second crash 25 s later shows the banner")
        XCTAssertFalse(policy.autoReloads(page, now: 150), "and keeps showing it, never loops")
        XCTAssertTrue(policy.autoReloads(URL(string: "https://example.com/other")!, now: 160), "another page has its own allowance")
        XCTAssertTrue(policy.autoReloads(page, now: 160 + CrashReload.window), "a long time later it may reload again")
        XCTAssertFalse(policy.autoReloads(nil, now: 900), "nothing to reload")
    }

    func testUsersOwnReloadRenewsTheAllowance() {
        var policy = CrashReload()
        let page = URL(string: "https://example.com/")!
        XCTAssertTrue(policy.autoReloads(page, now: 0))
        policy.reset()
        XCTAssertTrue(policy.autoReloads(page, now: 5), "the banner's Reload (or a typed address) starts afresh")
        XCTAssertFalse(policy.autoReloads(page, now: 6))
    }

    func testZoomScriptThrottlesAndGivesUpOnAFight() {
        let script = ZoomScript.source(zoom: 2, tile: 834, bare: 834)
        XCTAssertTrue(script.contains("requestAnimationFrame(frame)"), "at most one re-zoom per frame after the first")
        XCTAssertTrue(script.contains("fight.answers.length >= \(ZoomScript.fightAnswers)"))
        XCTAssertTrue(script.contains("< \(ZoomScript.answerMs)"))
        XCTAssertTrue(script.contains("__opadZoomGaveUp"))
        XCTAssertTrue(script.contains("window.__opadZoomStop()"))
        XCTAssertEqual(ZoomScript.fightAnswers, 5)
        XCTAssertEqual(ZoomScript.fightWindowMs, 1000)
    }

    // MARK: Z-N2: the page's edit on top of ours is merged, never adopted whole

    func testAdoptMergesOnlyThePagesOwnKeys() {
        let script = ZoomScript.source(zoom: 2, tile: 834, bare: 834)
        XCTAssertTrue(script.contains("if (!Array.from(wrote).some(([k, v]) => edited.get(k) === v)) return null;"), "an edit on top of our content is told apart (R22i: in __opadViewportMerge)")
        XCTAssertTrue(script.contains("const merged = window.__opadViewportTokens(original);"), "merged onto the original")
        XCTAssertTrue(script.contains("window.__opadViewportMerge(meta.getAttribute('content'), meta.dataset.opadWrote, meta.dataset.opadOriginal)"))
        XCTAssertFalse(script.contains("if (meta.dataset.opadOriginal !== '__opad_none__') meta.dataset.opadOriginal = meta.getAttribute('content') || '';"),
                       "the old whole-content adopt is gone")
    }

    // MARK: N1: settle passes belong to their load and history item

    func testSettleAppliesOnlyToItsOwnLoadAndItem() {
        XCTAssertTrue(WebModeReload.settleApplies(generation: 4, current: 4, itemUnchanged: true))
        XCTAssertFalse(WebModeReload.settleApplies(generation: 4, current: 5, itemUnchanged: true), "a new load")
        XCTAssertFalse(WebModeReload.settleApplies(generation: 4, current: 4, itemUnchanged: false), "back/forward")
    }

    func testSettleScriptChecksTheArmedToken() {
        XCTAssertTrue(WebModeReload.armScript(scrollX: 0, scrollY: 900, token: 7).contains("window.__opadReloadToken = 7"))
        XCTAssertTrue(WebModeReload.settleScript(scrollX: 0, scrollY: 900, token: 7).hasPrefix("if (window.__opadReloadToken === 7 && "))
        XCTAssertTrue(WebModeReload.restoreReportingScript(scrollX: 0, scrollY: 900, token: 7).contains("__opadReloadToken = 7"))
    }

    // MARK: N2: manual scroll restoration on app-restored reloads, at 100% too

    func testHundredPercentReloadsRestoreTheirOwnSpot() {
        XCTAssertTrue(WebModeReload.capturesScroll(zoom: 1, hasPage: true, pending: false))
        XCTAssertTrue(WebModeReload.capturesScroll(zoom: 2, hasPage: true, pending: false))
        XCTAssertFalse(WebModeReload.capturesScroll(zoom: 1, hasPage: false, pending: false))
        XCTAssertFalse(WebModeReload.capturesScroll(zoom: 1, hasPage: true, pending: true))
    }

    func testDocumentStartSwitchesRestorationToManualOnlyForRestoredReloads() {
        let plain = ZoomScript.documentStart(host: "example.com", zoom: 1, tile: 834, bare: 834)
        XCTAssertFalse(plain.contains("'manual'"), "an ordinary navigation keeps WebKit's restore")
        let reload = ZoomScript.documentStart(host: "example.com", zoom: 1, tile: 834, bare: 834, restore: (0, 2400))
        XCTAssertTrue(reload.contains("proto.set.call(history, 'manual')"))
        XCTAssertTrue(reload.contains("scrollTo(0, 2400)"))
        XCTAssertTrue(reload.contains("if (location.hostname === 'example.com') {"), "host-gated")
        XCTAssertTrue(reload.contains("addEventListener('pagehide', back"), "back/forward get WebKit's restore back")
        XCTAssertTrue(reload.contains("'touchstart'"), "a touch stops the early put")
    }

    // MARK: N-P1: a pinned pop-out on another workspace holds the keys

    private let area = CGRect(x: 10, y: 38, width: 1174, height: 788)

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

    func testGuestPopoutBecomesTheFocusedTileWithoutAWorkspaceSwitch() {
        var (desk, pop, host) = deskWithPinnedPopout()
        XCTAssertEqual(desk.guestOwner(of: pop), 1)
        XCTAssertTrue(desk.focusGuest(pop))
        XCTAssertEqual(desk.active, 0, "no workspace switch")
        XCTAssertEqual(desk.focusedTile?.id, pop)
        XCTAssertEqual(desk.current.focus, host, "the window under it keeps its own focus, but not the keys")
        // Any focus change on ws1 ends it.
        desk.current.focus = nil
        XCTAssertNil(desk.guestTile)
        desk.current.focus = host
        XCTAssertEqual(desk.guestTile?.id, pop, "the guest is tied to the focus it was taken over")
        desk.active = 1
        XCTAssertNil(desk.guestTile, "a workspace switch ends it")
    }

    func testGuestEndsOnFullscreenAndOnlyPinnedPopoutsQualify() {
        var (desk, pop, host) = deskWithPinnedPopout()
        XCTAssertFalse(desk.focusGuest(host), "the active workspace's own tile is no guest")
        XCTAssertFalse(desk.focusGuest(desk.spaces[1].root!.tiles[0].id), "an unpinned tile of another workspace")
        XCTAssertTrue(desk.focusGuest(pop))
        desk.spaces[0].isFullscreen = true
        XCTAssertNil(desk.guestTile, "fullscreen hides pinned pop-outs")
    }

    func testCloseGuestClosesItInItsOwnerOnly() {
        var (desk, pop, host) = deskWithPinnedPopout()
        XCTAssertTrue(desk.focusGuest(pop))
        XCTAssertEqual(desk.closeGuest()?.id, pop)
        XCTAssertNil(desk.guest)
        XCTAssertFalse(desk.spaces[1].root?.tiles.contains { $0.id == pop } ?? false)
        XCTAssertEqual(desk.spaces[1].root?.tiles.count, 1)
        XCTAssertEqual(desk.current.root?.tiles.map(\.id), [host], "ws1 untouched")
        XCTAssertEqual(desk.focusedTile?.id, host)
    }

    func testFocusActionsEndTheGuest() {
        for action in ["focus-left", "move-right", "swap-up", "resize-left", "layout", "fullscreen", "cycle-next", "minimize"] {
            XCTAssertTrue(GuestFocus.ends(action), action)
        }
        for action in ["paste", "copy", "zoom-in", "reload"] { XCTAssertFalse(GuestFocus.ends(action), action) }
    }
}
