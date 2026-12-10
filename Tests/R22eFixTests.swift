import XCTest

/// R22e: zoomed-reload restore under a live finger, the exact settle check, and floating titlebar visibility.
final class R22eFixTests: XCTestCase {
    // MARK: n-N1

    func testRestoreIsDroppedWhileTheUserScrolls() {
        XCTAssertTrue(WebModeReload.restoresAtFinish(tracking: false, dragging: false, decelerating: false), "plain ⌘R restores")
        XCTAssertFalse(WebModeReload.restoresAtFinish(tracking: true, dragging: false, decelerating: false), "finger down")
        XCTAssertFalse(WebModeReload.restoresAtFinish(tracking: true, dragging: true, decelerating: false), "finger moving")
        XCTAssertFalse(WebModeReload.restoresAtFinish(tracking: false, dragging: false, decelerating: true), "fling still running")
    }

    // MARK: n P2

    func testSettleCheckUsesUserInputNotTheLandedSpot() {
        // R22f P1-1 reverses the R22e "skip once landed" rule: WebKit's stale jump moves the page off the landed spot too.
        let script = WebModeReload.settleScript(scrollX: 0, scrollY: 1500)
        XCTAssertTrue(script.contains("!window.\(WebModeReload.userInputFlag)"), script)
        XCTAssertTrue(script.contains("Math.abs(window.scrollY - 1500) >= 1"), script)
        XCTAssertFalse(script.contains("< 2"))
    }

    // MARK: w-NEW-E1

    func testOnlyFloatingAndPoppedWindowsCarryATitlebar() {
        XCTAssertTrue(WindowChrome.carriesTitlebar(floatingSpace: true, popped: false))
        XCTAssertTrue(WindowChrome.carriesTitlebar(floatingSpace: false, popped: true))
        XCTAssertFalse(WindowChrome.carriesTitlebar(floatingSpace: false, popped: false))
    }

    func testTitlebarShowsExactlyWhenItsBodyDoes() {
        // A floating window on the active page, and one sliding in or out from a neighbouring page.
        XCTAssertTrue(WindowChrome.showsTitlebar(z: 1, scratch: false, visible: true, hidden: false, slides: true))
        XCTAssertTrue(WindowChrome.showsTitlebar(z: 2, scratch: false, visible: false, hidden: false, slides: true))
        XCTAssertFalse(WindowChrome.showsTitlebar(z: 2, scratch: false, visible: false, hidden: false, slides: false), "no slide: other pages are off")
        // Minimised, tiled (◫ or under a fullscreen page), or the scratchpad: no titlebar.
        XCTAssertFalse(WindowChrome.showsTitlebar(z: 1, scratch: false, visible: false, hidden: true, slides: true))
        XCTAssertFalse(WindowChrome.showsTitlebar(z: 0, scratch: false, visible: true, hidden: false, slides: true))
        XCTAssertFalse(WindowChrome.showsTitlebar(z: 40, scratch: true, visible: true, hidden: false, slides: true))
        // A pop-out (z 20+) on the active page.
        XCTAssertTrue(WindowChrome.showsTitlebar(z: 21, scratch: false, visible: true, hidden: false, slides: true))
    }

    func testTitlebarSlidesByItsBodysPage() {
        // The titlebar and the body take one offset from the same placement space, so they move as one.
        for space in 0..<4 {
            XCTAssertEqual(WorkspaceSlide.offset(space: space, active: 1, width: 1194), CGFloat(space - 1) * 1194)
        }
    }
}
