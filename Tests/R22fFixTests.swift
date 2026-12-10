import XCTest

/// R22f: the zoom watch lives for the page, the reload restore survives WebKit's stale jump and mid-load zoom steps,
/// and a floating or popped-out window's titlebar can never part from its body (fullscreen exit included).
final class R22fFixTests: XCTestCase {
    private let area = CGRect(x: 10, y: 38, width: 1174, height: 788)

    // MARK: n-N2b (P0) + P1-2

    func testZoomWatchLivesForThePageAndSeesContentEdits() {
        let script = ZoomScript.source(zoom: 2, tile: 834, bare: 834)
        XCTAssertTrue(script.contains("attributes: true, attributeFilter: ['content']"), "page edits of its meta are seen")
        XCTAssertTrue(script.contains("childList: true, subtree: true"))
        XCTAssertTrue(script.contains("r.removedNodes"), "a swapped-out head is seen")
        XCTAssertTrue(script.contains("const keep = active || document.readyState === 'loading'"),
                      "kept after load while zoomed, not only while loading")
        XCTAssertFalse(script.contains("addEventListener('load', () => { window.__opadZoomWatch.disconnect(); }"),
                       "no unconditional disconnect at load")
        XCTAssertTrue(script.contains("takeRecords()"), "its own writes are dropped")
        XCTAssertTrue(script.contains("dataset.opadWrote"), "its own writes are recognised")
    }

    func testDocumentStartCopyIsMarkedAndGuardedByHost() {
        let script = ZoomScript.documentStart(host: "en.wikipedia.org", zoom: 2, tile: 834, bare: 834)
        XCTAssertTrue(script.hasPrefix(ZoomScript.documentStartMarker))
        XCTAssertTrue(script.contains("location.hostname === 'en.wikipedia.org'"))
        XCTAssertTrue(script.contains(ZoomScript.source(zoom: 2, tile: 834, bare: 834)))
        let odd = ZoomScript.documentStart(host: "a'b", zoom: 2, tile: 834, bare: 834)
        XCTAssertTrue(odd.contains("=== 'a\\'b'"), "a quote in a host cannot break out of the string")
    }

    // MARK: P1-1 settle after a reload restore

    func testSettleRunsAfterTheRestoreLandsUnlessTheUserPressed() {
        XCTAssertTrue(WebModeReload.settleDelays.contains(0.15), "the 0.15 s settle stays")
        XCTAssertLessThanOrEqual(WebModeReload.settleDelays.first ?? 1, 0.06, "one inside the 33-50 ms jump's frame")
        XCTAssertEqual(WebModeReload.settleDelays, WebModeReload.settleDelays.sorted())
        let script = WebModeReload.settleScript(scrollX: 0, scrollY: 23819)
        XCTAssertTrue(script.contains("&& !window.\(WebModeReload.userInputFlag) && "), script) // R22g N1: after the token check
        XCTAssertTrue(script.contains(WebModeReload.restoreScript(scrollX: 0, scrollY: 23819)))
    }

    func testArmHoldsTheSpotUntilARealPress() {
        let arm = WebModeReload.armScript(scrollX: 0, scrollY: 1500)
        for event in ["keydown", "wheel", "touchstart", "mousedown", "pointerdown"] { XCTAssertTrue(arm.contains("'\(event)'"), event) }
        XCTAssertTrue(arm.contains("window.\(WebModeReload.userInputFlag) = false"), "each restore starts unclaimed")
        XCTAssertTrue(arm.contains("Date.now() + \(WebModeReload.holdMilliseconds)"))
        XCTAssertTrue(arm.contains("addEventListener('scroll', hold"))
        XCTAssertGreaterThanOrEqual(WebModeReload.holdMilliseconds, 500)
        XCTAssertLessThanOrEqual(WebModeReload.holdMilliseconds, 1500, "never holds a page for long")
    }

    // MARK: P1-3 mid-load zoom

    func testMidLoadZoomKeepsTheReloadSpot() {
        XCTAssertTrue(WebModeReload.keepsSpot(afterZoomChange: true, pending: false, recorded: true))
        XCTAssertFalse(WebModeReload.keepsSpot(afterZoomChange: false, pending: false, recorded: true), "not loading")
        XCTAssertFalse(WebModeReload.keepsSpot(afterZoomChange: true, pending: true, recorded: true), "a zoomed reload already has it")
        XCTAssertFalse(WebModeReload.keepsSpot(afterZoomChange: true, pending: false, recorded: false), "not a reload")
    }

    // MARK: W-F1 fullscreen keeps page offsets

    func testFullscreenKeepsEveryPageAtItsOffset() {
        XCTAssertTrue(WorkspaceSlide.slides(motion: true, preference: nil, fullscreen: true))
        XCTAssertFalse(WorkspaceSlide.slides(motion: false, preference: nil, fullscreen: true))
        XCTAssertFalse(WorkspaceSlide.slides(motion: true, preference: "none", fullscreen: false))
        // ws1 fullscreen: ws2 and ws3 wait one and two pages to the right, never at 0 over it.
        XCTAssertEqual(WorkspaceSlide.offset(space: 2, active: 1, width: 1194), 1194)
        XCTAssertEqual(WorkspaceSlide.offset(space: 3, active: 1, width: 1194), 2388)
        // ⌥2 from fullscreen ws1: ws3 slides from +2 pages to +1, never across ws2.
        XCTAssertGreaterThan(WorkspaceSlide.offset(space: 3, active: 2, width: 1194), 0)
    }

    // MARK: w-NEW-E1 one container per window

    func testScaleAnchorIsTheWindowCentreInPageUnits() {
        let page = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let anchor = WindowChrome.scaleAnchor(of: CGRect(x: 100, y: 200, width: 400, height: 200), in: page)
        XCTAssertEqual(anchor.x, 0.3, accuracy: 0.0001)
        XCTAssertEqual(anchor.y, 0.375, accuracy: 0.0001)
        XCTAssertEqual(WindowChrome.scaleAnchor(of: .zero, in: .zero), CGPoint(x: 0.5, y: 0.5))
    }

    func testWindowFrameIsTitlebarPlusBody() {
        let body = CGRect(x: 100, y: 232, width: 400, height: 300)
        let whole = WindowChrome.windowFrame(body: body, titlebar: true, height: FloatingLayout.titlebarHeight)
        XCTAssertEqual(whole.minY, body.minY - FloatingLayout.titlebarHeight)
        XCTAssertEqual(whole.maxY, body.maxY)
        XCTAssertEqual(FloatingLayout.titlebar(of: body).union(body), whole, "titlebar and body share one frame")
        XCTAssertEqual(WindowChrome.windowFrame(body: body, titlebar: false, height: 32), body)
    }

    func testHiddenPopoutRestsAtItsOwnFrameNotTheTileArea() throws {
        var space = Workspace()
        for _ in 0..<3 { _ = space.add(Tile(kind: .terminal), in: area) }
        let ids = try XCTUnwrap(space.root).tiles.map(\.id)
        XCTAssertTrue(space.togglePinnedPopout(ids[1], in: area))
        let frame = try XCTUnwrap(space.popoutFrames(in: area).first { $0.0.id == ids[1] }?.1)
        XCTAssertEqual(PopoutLayer.restingFrame(of: ids[1], in: space, area: area), frame)
        XCTAssertNotEqual(frame, area)
        XCTAssertNil(PopoutLayer.restingFrame(of: ids[0], in: space, area: area), "a tiled tile has none")
    }
}
