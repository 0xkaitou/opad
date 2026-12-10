import UIKit
import WebKit
import XCTest
@testable import OPad

/// Trackpad two-finger swipes go by what the pointer is over when they start: the bar, Dock or bare desktop switch
/// workspaces; a Web tile goes Back/Forward in its page and a Files tile in its folders, never a switch; any other
/// window keeps the swipe. Two fingers on the touchscreen still switch, and one finger pulled from an edge is Back/Forward.
@MainActor final class TwoFingerHistoryIntegrationTests: XCTestCase {
    private var dir: URL!
    private var page: HTTPListener?
    /// The swipe clock, carried across flicks so each starts after the last one's cooldown.
    private var clock: TimeInterval = 100

    override func setUp() {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("opad-two-finger-\(UUID().uuidString)")
    }

    override func tearDown() {
        page?.stop(); page = nil
        try? FileManager.default.removeItem(at: dir)
    }

    /// A shell window with the bar on top and the tile area right under it, every workspace empty, on workspace 3.
    private func sandbox() -> (WindowManager, ShellWindow) {
        let wm = WindowManager(storage: dir)
        let window = ShellWindow(frame: CGRect(x: 0, y: 0, width: 1194, height: 834))
        window.manager = wm
        wm.sceneWindow = window
        for i in wm.desk.spaces.indices { wm.desk.spaces[i].root = nil; wm.desk.spaces[i].focus = nil }
        wm.desk.active = 2
        let top = ShellGeometry.waybarHeight + ShellGeometry.outerGap
        wm.shellFrame = CGRect(x: ShellGeometry.outerGap, y: top, width: wm.area.width, height: wm.area.height)
        return (wm, window)
    }

    /// The middle of a tile in window points.
    private func middle(of id: UUID, _ wm: WindowManager) throws -> CGPoint {
        let index = wm.desk.active
        let frames = ShellSight.frames(of: wm.desk.spaces[index], active: index, index: index, spaces: wm.desk.spaces, area: wm.area)
        let frame = try XCTUnwrap(frames[id]?.frame).offsetBy(dx: wm.shellOrigin.x, dy: wm.shellOrigin.y)
        return CGPoint(x: frame.midX, y: frame.midY)
    }

    private func frame(of id: UUID, _ wm: WindowManager) throws -> CGRect {
        let index = wm.desk.active
        let frames = ShellSight.frames(of: wm.desk.spaces[index], active: index, index: index, spaces: wm.desk.spaces, area: wm.area)
        return try XCTUnwrap(frames[id]?.frame).offsetBy(dx: wm.shellOrigin.x, dy: wm.shellOrigin.y)
    }

    /// A full trackpad flick at `point`: began, a few samples, ended. Returns the workspace it ended on.
    @discardableResult
    private func flick(_ window: ShellWindow, at point: CGPoint, dx: CGFloat, flags: UIKeyModifierFlags = []) -> Int {
        let gestures = window.workspaceGestures
        clock += 2
        gestures.nowProvider = { [unowned self] in clock }
        gestures.trackpadScroll(state: .began, location: point, translation: .zero, flags: flags)
        for step in 1...6 {
            clock += 0.02
            gestures.trackpadScroll(state: .changed, location: point, translation: CGPoint(x: dx * CGFloat(step) / 6, y: 2), flags: flags)
        }
        clock += 0.02
        gestures.trackpadScroll(state: .ended, location: point, translation: CGPoint(x: dx, y: 2), flags: flags)
        return window.manager?.desk.active ?? -1
    }

    // MARK: Switching: bar, Dock, desktop

    func testTheTopBarBottomBarDockAndEmptyDesktopSwitchWorkspaces() throws {
        let (wm, window) = sandbox()
        let gestures = window.workspaceGestures
        XCTAssertEqual(gestures.trackpadRoute(at: CGPoint(x: 400, y: 400)), .workspace, "the empty desktop")
        XCTAssertEqual(flick(window, at: CGPoint(x: 400, y: 400), dx: -160), 3, "fingers left: the next workspace")
        XCTAssertEqual(flick(window, at: CGPoint(x: 400, y: 400), dx: 160), 2, "fingers right: back again")

        // Fill workspace 3 with one Terminal: only the bars and Dock are left to switch from.
        let terminal = try XCTUnwrap(wm.open(.terminal))
        XCTAssertEqual(gestures.trackpadRoute(at: try middle(of: terminal, wm)), .none)
        XCTAssertEqual(gestures.trackpadRoute(at: CGPoint(x: 400, y: 14)), .workspace, "the top bar")
        XCTAssertEqual(flick(window, at: CGPoint(x: 400, y: 14), dx: -160), 3, "the top bar switches over a full workspace")
        wm.desk.active = 2

        let body = try middle(of: terminal, wm)
        wm.dockFrame = CGRect(x: body.x - wm.shellOrigin.x - 150, y: body.y - wm.shellOrigin.y - 30, width: 300, height: 60)
        let dock = body
        XCTAssertEqual(gestures.trackpadRoute(at: dock), .workspace, "the Dock, even over a window")
        XCTAssertEqual(flick(window, at: dock, dx: -160), 3)
        wm.desk.active = 2
        wm.dockFrame = nil
        XCTAssertEqual(gestures.trackpadRoute(at: dock), .none, "a tucked Dock is the window under it")

        wm.config.bar = BarSettings.setting(position: .bottom, in: wm.config.bar)
        let top = ShellGeometry.outerGap
        wm.shellFrame = CGRect(x: ShellGeometry.outerGap, y: top, width: wm.area.width, height: wm.area.height)
        let bottomBar = CGPoint(x: 400, y: wm.shellFrame.maxY + ShellGeometry.outerGap + ShellGeometry.waybarHeight / 2)
        XCTAssertEqual(gestures.trackpadRoute(at: bottomBar), .workspace, "the bottom bar")
        XCTAssertEqual(flick(window, at: bottomBar, dx: -160), 3)
        wm.desk.active = 2
        XCTAssertEqual(gestures.trackpadRoute(at: CGPoint(x: 400, y: 60)), .none, "with the bar at the bottom, the top is the window")
    }

    // MARK: Web: Back / Forward, never a switch

    func testTrackpadOverAWebTileNeverSwitchesEvenWithNoHistory() throws {
        let (wm, window) = sandbox()
        let web = try XCTUnwrap(wm.open(.web, "about:blank"))
        let point = try middle(of: web, wm)
        let gestures = window.workspaceGestures
        XCTAssertEqual(gestures.trackpadRoute(at: point), .webHistory)
        XCTAssertEqual(gestures.trackpadRoute(at: point, flags: .command), .webHistory)
        XCTAssertEqual(flick(window, at: point, dx: -200), 2, "nothing to go forward to: still no switch")
        XCTAssertEqual(flick(window, at: point, dx: 200), 2, "nothing to go back to: still no switch")
        XCTAssertEqual(gestures.trackpadRoute(at: point, flags: .alternate), .workspace, "Option + two fingers is the explicit switch")

        // The live Web view (UIKit hit test) is a Web tile too, wherever the layout has it.
        let view = TileWebView(frame: CGRect(x: 0, y: 0, width: 400, height: 300), configuration: WKWebViewConfiguration())
        let container = BrowserContainerView(webView: view)
        container.frame = CGRect(x: 100, y: 100, width: 400, height: 300)
        window.addSubview(container)
        window.isHidden = false
        defer { window.isHidden = true; container.removeFromSuperview() }
        let terminal = try XCTUnwrap(wm.open(.terminal))
        _ = terminal
        XCTAssertFalse(view.canGoBack)
        XCTAssertEqual(gestures.trackpadRoute(at: CGPoint(x: 300, y: 250)), .webHistory)
        XCTAssertEqual(flick(window, at: CGPoint(x: 300, y: 250), dx: 200), 2)
        XCTAssertNil(container.historySwipe(state: .began, translation: .zero, flags: []))
        XCTAssertNil(container.historySwipe(state: .ended, translation: CGPoint(x: 200, y: 0), flags: []), "no history: no navigation")
    }

    private func serve() async throws -> URL {
        let listener = HTTPListener(label: "two-finger-page")
        let port = UInt16.random(in: 20000...40000)
        listener.start(port: port) { req in
            let html = "<html><head><title>\(req.path)</title></head><body>page \(req.path)</body></html>"
            return HTTPResponse(status: 200, headers: ["Content-Type": "text/html; charset=utf-8"], body: Data(html.utf8))
        }
        page = listener
        let end = Date().addingTimeInterval(5)
        while !listener.isReady && Date() < end { try await Task.sleep(for: .milliseconds(50)) }
        return try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)"))
    }

    private func arrive(_ web: WKWebView, _ path: String) async throws {
        let end = Date().addingTimeInterval(8)
        while (web.url?.path != path || web.isLoading) && Date() < end { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertEqual(web.url?.path, path)
    }

    private func swipe(_ container: BrowserContainerView, dx: CGFloat) -> WebHistorySwipeMachine.Direction? {
        container.historySwipe(state: .began, translation: .zero, flags: [])
        for step in 1...5 { container.historySwipe(state: .changed, translation: CGPoint(x: dx * CGFloat(step) / 5, y: 1), flags: []) }
        return container.historySwipe(state: .ended, translation: CGPoint(x: dx, y: 1), flags: [])
    }

    func testTwoFingersOverAWebPageGoBackAndForward() async throws {
        let base = try await serve()
        let (_, window) = sandbox()
        let view = TileWebView(frame: CGRect(x: 0, y: 0, width: 600, height: 400), configuration: WKWebViewConfiguration())
        let container = BrowserContainerView(webView: view)
        container.frame = CGRect(x: 100, y: 100, width: 600, height: 400)
        window.addSubview(container)
        window.isHidden = false
        defer { window.isHidden = true; container.removeFromSuperview() }
        view.load(URLRequest(url: base.appendingPathComponent("one")))
        try await arrive(view, "/one")
        view.load(URLRequest(url: base.appendingPathComponent("two")))
        try await arrive(view, "/two")
        XCTAssertEqual(window.workspaceGestures.trackpadRoute(at: CGPoint(x: 400, y: 300)), .webHistory)

        XCTAssertEqual(swipe(container, dx: 140), .back, "fingers right: the previous page")
        try await arrive(view, "/one")
        try await Task.sleep(for: .milliseconds(500))  // one flick, one page
        XCTAssertEqual(swipe(container, dx: -140), .forward, "fingers left: the next page")
        try await arrive(view, "/two")
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertNil(swipe(container, dx: -140), "nothing ahead: nothing happens")
        XCTAssertEqual(view.url?.path, "/two")
    }

    /// Boss after d1ebea0: "trackpad scrolling ... on the web browser its super jittery". An ordinary scroll over a page
    /// with history must never start the history swipe, and the chevron must make no UIKit update while it runs.
    func testVerticalScrollOverAWebPageNeverRunsTheHistorySwipe() async throws {
        let base = try await serve()
        let (_, window) = sandbox()
        let view = TileWebView(frame: CGRect(x: 0, y: 0, width: 600, height: 400), configuration: WKWebViewConfiguration())
        let container = BrowserContainerView(webView: view)
        container.frame = CGRect(x: 100, y: 100, width: 600, height: 400)
        window.addSubview(container)
        window.isHidden = false
        defer { window.isHidden = true; container.removeFromSuperview() }
        view.load(URLRequest(url: base.appendingPathComponent("one")))
        try await arrive(view, "/one")
        view.load(URLRequest(url: base.appendingPathComponent("two")))
        try await arrive(view, "/two")
        XCTAssertTrue(view.canGoBack)

        XCTAssertFalse(container.historySwipeMayBegin(translation: CGPoint(x: 0, y: -12), velocity: CGPoint(x: 0, y: -900), flags: []), "vertical")
        XCTAssertFalse(container.historySwipeMayBegin(translation: CGPoint(x: 6, y: -10), velocity: .zero, flags: []), "diagonal")
        XCTAssertFalse(container.historySwipeMayBegin(translation: CGPoint(x: 10, y: -5), velocity: .zero, flags: []), "mostly sideways is not enough")
        XCTAssertFalse(container.historySwipeMayBegin(translation: CGPoint(x: 20, y: 1), velocity: .zero, flags: .alternate), "Option is a workspace switch")
        XCTAssertTrue(container.historySwipeMayBegin(translation: CGPoint(x: 20, y: 1), velocity: .zero, flags: []), "a deliberate sideways swipe")
        XCTAssertTrue(container.historySwipeMayBegin(translation: .zero, velocity: CGPoint(x: 600, y: 20), flags: []), "read from velocity at first")

        // Even when a scroll does reach the swipe, its vertical ticks never touch the chevron, nor navigate.
        let before = container.indicatorUpdates
        container.historySwipe(state: .began, translation: .zero, flags: [])
        for tick in 1...120 { container.historySwipe(state: .changed, translation: CGPoint(x: CGFloat(tick % 3), y: -CGFloat(tick) * 6), flags: []) }
        XCTAssertNil(container.historySwipe(state: .ended, translation: CGPoint(x: 2, y: -720), flags: []))
        XCTAssertEqual(container.indicatorUpdates, before, "no UIKit work per scroll tick")
        XCTAssertEqual(view.url?.path, "/two")

        // A real sideways swipe still shows the chevron and goes back.
        XCTAssertEqual(swipe(container, dx: 140), .back)
        XCTAssertGreaterThan(container.indicatorUpdates, before)
        try await arrive(view, "/one")
    }

    func testWithNoHistoryNoScrollStartsTheSwipe() {
        let view = TileWebView(frame: CGRect(x: 0, y: 0, width: 400, height: 300), configuration: WKWebViewConfiguration())
        let container = BrowserContainerView(webView: view)
        XCTAssertFalse(view.canGoBack)
        XCTAssertFalse(container.historySwipeMayBegin(translation: CGPoint(x: 40, y: 0), velocity: .zero, flags: []))
    }

    // MARK: Files: Back / Forward

    private func files(in wm: WindowManager, tile: UUID) throws -> FilesController {
        let docs = dir.appendingPathComponent("docs")
        for name in ["Alpha", "Beta"] {
            try FileManager.default.createDirectory(at: docs.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        let files = FilesController(documents: docs, defaults: UserDefaults(suiteName: "opad-two-finger-\(UUID().uuidString)")!)
        FilesController.live.setObject(files, forKey: tile as NSUUID)
        files.go(0, .folder(alpha(files)))
        files.go(0, .folder(beta(files)))
        XCTAssertTrue(files.panes[0].nav.canGoBack)
        return files
    }

    private func alpha(_ files: FilesController) -> FileLocation { FileLocation(root: files.documents.path, path: files.documents.appendingPathComponent("Alpha").path) }
    private func beta(_ files: FilesController) -> FileLocation { FileLocation(root: files.documents.path, path: files.documents.appendingPathComponent("Beta").path) }

    func testTrackpadOverFilesGoesBackAndForwardNeverSwitches() throws {
        let (wm, window) = sandbox()
        let tile = try XCTUnwrap(wm.open(.files))
        let files = try files(in: wm, tile: tile)
        defer { FilesController.live.removeObject(forKey: tile as NSUUID) }
        let point = try middle(of: tile, wm)
        XCTAssertEqual(window.workspaceGestures.trackpadRoute(at: point), .filesHistory)

        XCTAssertEqual(flick(window, at: point, dx: 160), 2, "Back, not a switch")
        XCTAssertEqual(files.panes[0].nav.current, .folder(alpha(files)))
        Thread.sleep(forTimeInterval: 0.5)  // one flick, one folder
        XCTAssertEqual(flick(window, at: point, dx: -160), 2, "Forward, not a switch")
        XCTAssertEqual(files.panes[0].nav.current, .folder(beta(files)))
        Thread.sleep(forTimeInterval: 0.5)
        XCTAssertEqual(flick(window, at: point, dx: -160), 2, "nothing ahead: still no switch")
        XCTAssertEqual(files.panes[0].nav.current, .folder(beta(files)))
    }

    func testOneFingerEdgePullOnFilesGoesBackAndForward() throws {
        let (wm, window) = sandbox()
        let tile = try XCTUnwrap(wm.open(.files))
        let files = try files(in: wm, tile: tile)
        defer { FilesController.live.removeObject(forKey: tile as NSUUID) }
        let frame = try frame(of: tile, wm)
        let gestures = window.workspaceGestures
        XCTAssertTrue((window.gestureRecognizers ?? []).contains { $0 === gestures.filesEdgePan })
        XCTAssertEqual(gestures.filesEdgePan.maximumNumberOfTouches, 1)
        XCTAssertEqual(gestures.filesEdgePan.allowedTouchTypes, [NSNumber(value: UITouch.TouchType.direct.rawValue)])

        let left = CGPoint(x: frame.minX + 4, y: frame.midY), right = CGPoint(x: frame.maxX - 4, y: frame.midY)
        XCTAssertNil(gestures.filesEdgePull(start: CGPoint(x: frame.midX, y: frame.midY), translation: CGPoint(x: 200, y: 0)), "not from an edge")
        XCTAssertNil(gestures.filesEdgePull(start: right, translation: CGPoint(x: -200, y: 0)), "nothing ahead yet")
        XCTAssertNil(gestures.filesEdgePull(start: left, translation: CGPoint(x: 20, y: 0)), "too short")
        XCTAssertEqual(gestures.filesEdgePull(start: left, translation: CGPoint(x: 200, y: 4)), .back)
        XCTAssertEqual(files.panes[0].nav.current, .folder(alpha(files)))
        XCTAssertEqual(gestures.filesEdgePull(start: right, translation: CGPoint(x: -200, y: 4)), .forward)
        XCTAssertEqual(files.panes[0].nav.current, .folder(beta(files)))
        XCTAssertEqual(wm.desk.active, 2)
    }

    // MARK: Other windows keep the swipe

    func testTerminalAndViewerNeverSwitch() throws {
        let (wm, window) = sandbox()
        let terminal = try XCTUnwrap(wm.open(.terminal))
        let viewer = try XCTUnwrap(wm.open(.viewer))
        let notes = try XCTUnwrap(wm.open(.notes))
        let gestures = window.workspaceGestures
        for (name, id) in [("Terminal", terminal), ("Viewer", viewer), ("Notes", notes)] {
            let point = try middle(of: id, wm)
            XCTAssertEqual(gestures.trackpadRoute(at: point), .none, name)
            XCTAssertEqual(flick(window, at: point, dx: -200), 2, "\(name): no switch")
            XCTAssertEqual(flick(window, at: point, dx: 200), 2, "\(name): no switch")
            XCTAssertEqual(gestures.trackpadRoute(at: point, flags: .alternate), .workspace, "\(name): Option switches")
        }
    }

    // MARK: Touchscreen two fingers still switch

    func testDirectTwoFingerSwipeSwitchesWorkspaces() throws {
        let (wm, window) = sandbox()
        let web = try XCTUnwrap(wm.open(.web, "about:blank"))
        let terminal = try XCTUnwrap(wm.open(.terminal))
        let files = try XCTUnwrap(wm.open(.files))
        let gestures = window.workspaceGestures
        for id in [web, terminal, files] { XCTAssertEqual(gestures.touchRoute(at: try middle(of: id, wm)), .workspace) }
        XCTAssertEqual(gestures.touchRoute(at: CGPoint(x: 400, y: 14)), .workspace)

        var clock: TimeInterval = 50
        gestures.nowProvider = { clock }
        _ = gestures.processSample(state: .began, translation: .zero, velocity: .zero, source: .directTwoFinger, useInputTarget: false)
        clock += 0.03
        XCTAssertEqual(gestures.processSample(state: .changed, translation: CGPoint(x: -70, y: 4), velocity: .zero, source: .directTwoFinger, useInputTarget: false), .next)
        _ = gestures.processSample(state: .ended, translation: CGPoint(x: -70, y: 4), velocity: .zero, source: .directTwoFinger, useInputTarget: false)
        XCTAssertEqual(wm.desk.active, 3)
    }
}
