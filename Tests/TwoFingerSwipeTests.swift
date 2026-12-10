import XCTest

/// Two-finger horizontal swipe: where it goes, the 1.4 dominance, the one-step latch, the Safari-like edge rule
/// over sideways-scrollable content, and the touchscreen edge pull for Back / Forward.
final class TwoFingerSwipeTests: XCTestCase {
    typealias Context = TwoFingerSwipe.Context

    func testTrackpadRoutesByWhatThePointerIsOver() {
        XCTAssertEqual(TwoFingerSwipe.route(Context()), .workspace, "the empty desktop switches")
        XCTAssertEqual(TwoFingerSwipe.route(Context(under: .chrome)), .workspace, "the bar or Dock switches")
        XCTAssertEqual(TwoFingerSwipe.route(Context(under: .chrome, stripOwns: true)), .workspace, "the bar beats a scrolling strip")
        XCTAssertEqual(TwoFingerSwipe.route(Context(under: .web)), .webHistory, "a Web tile is Back/Forward, never a switch")
        XCTAssertEqual(TwoFingerSwipe.route(Context(command: true, under: .web)), .webHistory, "Cmd too")
        XCTAssertEqual(TwoFingerSwipe.route(Context(under: .web, stripOwns: true)), .webHistory, "even in a scrolling strip")
        XCTAssertEqual(TwoFingerSwipe.route(Context(under: .files)), .filesHistory, "Files walks its folder history")
        XCTAssertEqual(TwoFingerSwipe.route(Context(under: .otherTile)), .none, "a Terminal, Notes or Viewer never switches")
        XCTAssertEqual(TwoFingerSwipe.route(Context(under: .otherTile, stripOwns: true)), .strip, "a scrolling strip keeps its pan")
        XCTAssertEqual(TwoFingerSwipe.route(Context(under: .remoteDisplay)), .none, "Linux apps keep their sideways scroll")
        XCTAssertEqual(TwoFingerSwipe.route(Context(stripOwns: true)), .strip, "the desktop between strip columns pans it")
        XCTAssertEqual(TwoFingerSwipe.route(Context(command: true)), .none, "Cmd off a Web tile does nothing")
        for under in [TwoFingerSwipe.Under.web, .files, .otherTile, .remoteDisplay, .desktop] {
            XCTAssertEqual(TwoFingerSwipe.route(Context(command: true, option: true, under: under)), .workspace, "Option always switches")
        }
    }

    func testHistorySwipeOnlyStartsOnADeliberateSidewaysScroll() {
        typealias M = WebHistorySwipeMachine
        XCTAssertTrue(M.mayBegin(translation: CGPoint(x: -20, y: 2), velocity: .zero, canGoBack: false, canGoForward: true))
        XCTAssertFalse(M.mayBegin(translation: CGPoint(x: 0, y: 30), velocity: .zero, canGoBack: true, canGoForward: true), "vertical")
        XCTAssertFalse(M.mayBegin(translation: CGPoint(x: 10, y: 5), velocity: .zero, canGoBack: true, canGoForward: true), "ratio 2 < 2.5")
        XCTAssertFalse(M.mayBegin(translation: CGPoint(x: 30, y: 0), velocity: .zero, canGoBack: false, canGoForward: false), "no history")
        XCTAssertTrue(M.mayBegin(translation: .zero, velocity: CGPoint(x: 500, y: 100), canGoBack: true, canGoForward: false), "velocity at first")
        XCTAssertFalse(M.mayBegin(translation: .zero, velocity: .zero, canGoBack: true, canGoForward: true), "no motion yet")
    }

    func testTouchscreenTwoFingersStillSwitch() {
        for under in [TwoFingerSwipe.Under.desktop, .chrome, .web, .files, .otherTile] {
            XCTAssertEqual(TwoFingerSwipe.routeTouch(Context(under: under)), .workspace)
        }
        XCTAssertEqual(TwoFingerSwipe.routeTouch(Context(under: .web, stripOwns: true)), .strip)
        XCTAssertEqual(TwoFingerSwipe.routeTouch(Context(under: .chrome, stripOwns: true)), .workspace)
        XCTAssertEqual(TwoFingerSwipe.routeTouch(Context(under: .remoteDisplay)), .none)
    }

    func testTopmostWindowAndBottomBar() {
        let placements: [(id: Int, frame: CGRect, z: Int)] = [(1, CGRect(x: 0, y: 0, width: 500, height: 500), 0),
                                                              (2, CGRect(x: 100, y: 100, width: 200, height: 200), 3),
                                                              (3, CGRect(x: 150, y: 150, width: 50, height: 50), 1)]
        XCTAssertEqual(TwoFingerSwipe.topmost(at: CGPoint(x: 10, y: 10), in: placements), 1)
        XCTAssertEqual(TwoFingerSwipe.topmost(at: CGPoint(x: 160, y: 160), in: placements), 2, "the highest z wins")
        XCTAssertNil(TwoFingerSwipe.topmost(at: CGPoint(x: 600, y: 10), in: placements))
        let bar = ShellGeometry.waybarHeight + ShellGeometry.outerGap
        XCTAssertTrue(TwoFingerSwipe.isPointInBottomBar(CGPoint(x: 5, y: 800 - bar / 2), height: 800, barHidden: false, isFullscreen: false))
        XCTAssertFalse(TwoFingerSwipe.isPointInBottomBar(CGPoint(x: 5, y: 800 - bar - 5), height: 800, barHidden: false, isFullscreen: false))
        XCTAssertFalse(TwoFingerSwipe.isPointInBottomBar(CGPoint(x: 5, y: 800 - bar / 2), height: 800, barHidden: true, isFullscreen: false))
        XCTAssertFalse(TwoFingerSwipe.isPointInBottomBar(CGPoint(x: 5, y: 800 - bar / 2), height: 800, barHidden: false, isFullscreen: true))
    }

    func testTwoFingerSourcesUseTheDominanceRatio() {
        XCTAssertEqual(TwoFingerSwipe.dominance, 1.4)
        XCTAssertEqual(WorkspaceSwipeConfig.default(for: .trackpadScroll).horizontalDominanceRatio, 1.4)
        XCTAssertEqual(WorkspaceSwipeConfig.default(for: .directTwoFinger).horizontalDominanceRatio, 1.4)

        var machine = WorkspaceSwipeMachine(source: .trackpadScroll)
        machine.begin(at: 1)
        XCTAssertNil(machine.update(translation: CGPoint(x: -50, y: 37), at: 1.02), "ratio 1.35 is not enough")
        machine.end(at: 1.05)
        machine.begin(at: 2)
        XCTAssertEqual(machine.update(translation: CGPoint(x: -50, y: 35), at: 2.02), .next, "ratio 1.43 is")
        machine.end(at: 2.05)
    }

    func testThresholdsAndOneStepPerSwipe() {
        var touch = WorkspaceSwipeMachine(source: .directTwoFinger)
        touch.begin(at: 1)
        XCTAssertNil(touch.update(translation: CGPoint(x: 40, y: 0), velocity: CGPoint(x: 200, y: 0), at: 1.02), "short and slow")
        XCTAssertEqual(touch.update(translation: CGPoint(x: 56, y: 2), at: 1.04), .previous, "far enough")
        XCTAssertNil(touch.update(translation: CGPoint(x: 300, y: 2), at: 1.1), "one swipe, one step")
        touch.end(at: 1.12)
        XCTAssertNil({ var m = touch; m.begin(at: 1.2); return m.update(translation: CGPoint(x: -90, y: 0), at: 1.22) }(), "cooldown")

        var flick = WorkspaceSwipeMachine(source: .directTwoFinger)
        flick.begin(at: 5)
        XCTAssertEqual(flick.update(translation: CGPoint(x: -32, y: 0), velocity: CGPoint(x: -600, y: 0), at: 5.02), .next)

        var scroll = WorkspaceSwipeMachine(source: .trackpadScroll)
        scroll.begin(at: 9)
        XCTAssertNil(scroll.update(translation: CGPoint(x: 0, y: 40), at: 9.02), "vertical scroll")
        XCTAssertNil(scroll.update(translation: CGPoint(x: 200, y: 40), at: 9.05), "locked out after vertical travel")
    }

    func testEdgeGate() {
        typealias Gate = TwoFingerSwipe.EdgeGate
        XCTAssertEqual(Gate.scroll(offsetX: 0, minX: 0, maxX: 0), .open, "nothing to scroll sideways")
        XCTAssertEqual(Gate.scroll(offsetX: 0, minX: 0, maxX: 0.5), .open)
        let left = Gate.scroll(offsetX: 0, minX: 0, maxX: 400)
        XCTAssertTrue(left.allows(.previous), "at the left edge a swipe right switches back")
        XCTAssertFalse(left.allows(.next), "a swipe left scrolls the page first")
        let middle = Gate.scroll(offsetX: 200, minX: 0, maxX: 400)
        XCTAssertEqual(middle, .closed)
        let right = Gate.scroll(offsetX: 399.5, minX: 0, maxX: 400)
        XCTAssertTrue(right.allows(.next))
        XCTAssertFalse(right.allows(.previous))
        XCTAssertEqual(Gate.scroll(offsetX: -20, minX: -20, maxX: 300).allowsPrevious, true, "content insets count")
        XCTAssertEqual(left.intersect(right), .closed)
    }

    func testThePageOwnsASwipeItJustScrolled() {
        XCTAssertFalse(TwoFingerSwipe.pageOwnsSwipe(lastPageScroll: nil, gestureStart: 10, now: 10.1))
        XCTAssertTrue(TwoFingerSwipe.pageOwnsSwipe(lastPageScroll: 10.05, gestureStart: 10, now: 10.1), "during the swipe")
        XCTAssertTrue(TwoFingerSwipe.pageOwnsSwipe(lastPageScroll: 9.8, gestureStart: 10, now: 10.1), "just before it")
        XCTAssertFalse(TwoFingerSwipe.pageOwnsSwipe(lastPageScroll: 9.5, gestureStart: 10, now: 10.1), "long before it")
    }

    func testEdgePullForBackAndForward() {
        XCTAssertEqual(WebEdgePan.edge(x: 4, width: 800), .back)
        XCTAssertEqual(WebEdgePan.edge(x: 790, width: 800), .forward)
        XCTAssertNil(WebEdgePan.edge(x: 400, width: 800))
        XCTAssertNil(WebEdgePan.edge(x: 4, width: 60), "a sliver of a tile has no edge band")

        XCTAssertTrue(WebEdgePan.fires(edge: .back, translation: CGPoint(x: 90, y: 10), velocity: .zero))
        XCTAssertFalse(WebEdgePan.fires(edge: .back, translation: CGPoint(x: -90, y: 0), velocity: .zero), "outward")
        XCTAssertFalse(WebEdgePan.fires(edge: .back, translation: CGPoint(x: 90, y: 80), velocity: .zero), "too steep")
        XCTAssertFalse(WebEdgePan.fires(edge: .back, translation: CGPoint(x: 40, y: 0), velocity: CGPoint(x: 100, y: 0)))
        XCTAssertTrue(WebEdgePan.fires(edge: .back, translation: CGPoint(x: 40, y: 0), velocity: CGPoint(x: 900, y: 0)), "flick")
        XCTAssertTrue(WebEdgePan.fires(edge: .forward, translation: CGPoint(x: -85, y: 0), velocity: .zero))
        XCTAssertEqual(WebEdgePan.progress(edge: .forward, translation: CGPoint(x: -40, y: 0)), 0.5)
        XCTAssertEqual(WebEdgePan.progress(edge: .back, translation: CGPoint(x: 400, y: 0)), 1)
    }
}
