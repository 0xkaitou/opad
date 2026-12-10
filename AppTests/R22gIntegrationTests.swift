import XCTest
import WebKit
import MetalKit
import SwiftTerm
@testable import OPad

/// R22g on real WebKit, real Metal views and a real WindowManager: a page fighting the zoom watch is given up on and
/// stays responsive, the iOS "maximum-scale=1" edit keeps 200% exact and ⌘0 returns to 100%, a hidden terminal stops
/// drawing, settle passes never land on another history item, app-restored reloads switch WebKit's restore off and
/// back, and a pinned pop-out on another workspace takes the keys.
@MainActor final class R22gIntegrationTests: XCTestCase {
    private var dir: URL!
    override func setUp() {
        super.setUp()
        dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    }
    override func tearDown() {
        try? FileManager.default.removeItem(at: dir)
        super.tearDown()
    }

    private func loaded(_ html: String, documentStart: String? = nil, host: String = "example.com") async -> TileWebView {
        let cfg = WKWebViewConfiguration()
        cfg.defaultWebpagePreferences.preferredContentMode = .desktop
        if let documentStart {
            cfg.userContentController.addUserScript(WKUserScript(source: documentStart, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        }
        let web = TileWebView(frame: CGRect(x: 0, y: 0, width: 834, height: 900), configuration: cfg)
        let window = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.windows.first }.first!
        window.addSubview(web)
        let waiter = R22gLoadWaiter(); web.navigationDelegate = waiter
        await waiter.load(web, html: html, host: host)
        objc_setAssociatedObject(web, &Self.key, waiter, .OBJC_ASSOCIATION_RETAIN)
        return web
    }
    private static var key = 0
    /// Real history items: pages served under opadtest://<host>/<path> (loadHTMLString leaves no back list).
    private func served(_ pages: [String: String], open path: String, documentStart: String? = nil) async -> TileWebView {
        let cfg = WKWebViewConfiguration()
        cfg.defaultWebpagePreferences.preferredContentMode = .desktop
        cfg.setURLSchemeHandler(R22gPages(pages), forURLScheme: "opadtest")
        if let documentStart {
            cfg.userContentController.addUserScript(WKUserScript(source: documentStart, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        }
        let web = TileWebView(frame: CGRect(x: 0, y: 0, width: 834, height: 900), configuration: cfg)
        let window = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.windows.first }.first!
        window.addSubview(web)
        let waiter = R22gLoadWaiter(); web.navigationDelegate = waiter
        await waiter.run { web.load(URLRequest(url: URL(string: "opadtest://example.com/\(path)")!)) }
        objc_setAssociatedObject(web, &Self.key, waiter, .OBJC_ASSOCIATION_RETAIN)
        return web
    }
    private func open(_ web: WKWebView, _ path: String) async {
        await waiter(web).run { web.load(URLRequest(url: URL(string: "opadtest://example.com/\(path)")!)) }
    }
    private func waiter(_ web: WKWebView) -> R22gLoadWaiter { objc_getAssociatedObject(web, &Self.key) as! R22gLoadWaiter }
    private func js(_ web: WKWebView, _ script: String) async throws -> Any? { try await web.evaluateJavaScript(script) }
    private func settle(_ ms: UInt64 = 300) async throws { try await Task.sleep(nanoseconds: ms * 1_000_000) }
    private func content(_ web: WKWebView) async throws -> String {
        try await js(web, "document.querySelector('meta[name=\"viewport\"]').getAttribute('content')") as? String ?? ""
    }
    private let tall = "<div style='height:6000px'>text</div>"
    /// Back/forward out of the page cache reports no didFinish: wait until the page is there.
    private func arrive(_ web: WKWebView, path: String) async throws {
        for _ in 0..<50 {
            if web.url?.path == path, !web.isLoading,
               (try? await js(web, "document.readyState")) as? String == "complete" { return }
            try await settle(100)
        }
        XCTFail("never arrived at \(path)")
    }

    // MARK: Z-N1: a page fighting the watch

    func testPageFightingTheViewportIsGivenUpOnAndStaysResponsive() async throws {
        // The page puts its own viewport back whenever anyone changes it (its own MutationObserver).
        let html = """
            <html><head><meta name='viewport' content='width=device-width'></head><body>\(tall)
            <script>
              window.pageWrites = 0;
              const meta = document.querySelector('meta[name="viewport"]');
              new MutationObserver(() => { if (meta.getAttribute('content') !== 'width=device-width') {
                window.pageWrites++; meta.setAttribute('content', 'width=device-width'); } })
                .observe(meta, { attributes: true, attributeFilter: ['content'] });
            </script></body></html>
            """
        let web = await loaded(html)
        defer { web.removeFromSuperview() }
        BrowserZoom.render(2, in: web)
        try await settle(1200)
        let gaveUp = try await js(web, "window.__opadZoomGaveUp || 0") as? Int ?? 0
        XCTAssertGreaterThanOrEqual(gaveUp, 1, "the watch stopped fighting")
        let writes = try await js(web, "window.pageWrites") as? Int ?? -1
        XCTAssertLessThanOrEqual(writes, ZoomScript.fightAnswers + 1, "bounded, not a loop")
        let alive = try await js(web, "1 + 1") as? Int
        XCTAssertEqual(alive, 2, "the page still answers")
        let writesLater = try await js(web, "window.pageWrites") as? Int ?? -1
        try await settle(500)
        let writesAfter = try await js(web, "window.pageWrites") as? Int ?? -1
        XCTAssertEqual(writesLater, writesAfter, "nothing is still fighting")
    }

    func testOneOrdinaryPageEditIsStillReZoomed() async throws {
        let web = await loaded("<html><head><meta name='viewport' content='width=device-width'></head><body>\(tall)</body></html>")
        defer { web.removeFromSuperview() }
        BrowserZoom.render(2, in: web)
        try await settle()
        _ = try await js(web, "document.querySelector('meta[name=\"viewport\"]').setAttribute('content', 'width=device-width, initial-scale=1'); 0")
        try await settle()
        let edited = try await content(web)
        XCTAssertTrue(edited.hasPrefix("width=417,"), edited)
        let gaveUp = try await js(web, "window.__opadZoomGaveUp || 0") as? Int ?? -1
        XCTAssertEqual(gaveUp, 0)
    }

    // MARK: Z-N2: ', maximum-scale=1' on top of our content

    func testRepeatedMaximumScaleEditsKeep200AndCommandZeroReturnsTo100() async throws {
        let web = await loaded("<html><head><meta name='viewport' content='width=device-width'></head><body><input id='q'>\(tall)</body></html>")
        defer { web.removeFromSuperview() }
        BrowserZoom.render(2, in: web)
        try await settle()
        for round in 0..<4 {
            // The iOS input-focus trick: append to whatever the meta holds now.
            _ = try await js(web, "(() => { const m = document.querySelector('meta[name=\"viewport\"]'); m.content = m.content + ', maximum-scale=1'; })(); 0")
            try await settle()
            let now = try await content(web)
            XCTAssertTrue(now.hasPrefix("width=417,"), "round \(round): \(now)")
            let width = try await js(web, "innerWidth") as? Double ?? 0
            XCTAssertEqual(width, 417, accuracy: 2, "round \(round): still exactly 200%")
            let original = try await js(web, "document.querySelector('meta[name=\"viewport\"]').dataset.opadOriginal") as? String ?? ""
            XCTAssertEqual(original, "width=device-width, maximum-scale=1", "round \(round): only the page's own key is merged")
        }
        BrowserZoom.render(1, in: web) // ⌘0
        try await settle()
        let back = try await content(web)
        XCTAssertEqual(back, "width=device-width, maximum-scale=1")
        let width = try await js(web, "innerWidth") as? Double ?? 0
        XCTAssertEqual(width, 834, accuracy: 2, "100%, not a doubled width")
    }

    func testAWholeNewViewportStillReplacesTheOriginal() async throws {
        let web = await loaded("<html><head><meta name='viewport' content='width=device-width'></head><body>\(tall)</body></html>")
        defer { web.removeFromSuperview() }
        BrowserZoom.render(2, in: web)
        try await settle()
        _ = try await js(web, "document.querySelector('meta[name=\"viewport\"]').content = 'width=600'; 0")
        try await settle()
        let original = try await js(web, "document.querySelector('meta[name=\"viewport\"]').dataset.opadOriginal") as? String ?? ""
        XCTAssertEqual(original, "width=600")
        let now = try await content(web)
        XCTAssertTrue(now.hasPrefix("width=300,"), now)
    }

    // MARK: N-P0: a hidden terminal's MTKView stops drawing

    func testHiddenTerminalPausesItsMetalViewAndResumes() throws {
        let term = ShellTerminalView(frame: CGRect(x: 0, y: 0, width: 400, height: 200), options: TerminalOptions())
        let mtk = MTKView(frame: term.bounds, device: MTLCreateSystemDefaultDevice())
        mtk.isPaused = true
        mtk.enableSetNeedsDisplay = true
        term.addSubview(mtk)
        XCTAssertEqual(MetalPause.isPaused(term), false)
        term.metalShown = false
        XCTAssertEqual(MetalPause.isPaused(term), true)
        XCTAssertFalse(mtk.enableSetNeedsDisplay, "setNeedsDisplay no longer draws")
        XCTAssertTrue(mtk.isPaused, "no display-link draws either")
        // Moving into a window while hidden keeps it paused.
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 400, height: 200))
        window.addSubview(term)
        XCTAssertEqual(MetalPause.isPaused(term), true)
        term.metalShown = true
        XCTAssertEqual(MetalPause.isPaused(term), false, "drawing again at once")
        XCTAssertTrue(mtk.enableSetNeedsDisplay)
        XCTAssertTrue(mtk.isPaused, "still on-demand, never a free-running loop")
        term.removeFromSuperview()

        // A non-shell terminal view (the plain TerminalView path in TerminalSurface).
        let plain = UIView()
        let other = MTKView(frame: .zero, device: MTLCreateSystemDefaultDevice())
        other.enableSetNeedsDisplay = true
        plain.addSubview(other)
        MetalPause.apply(shown: false, to: plain)
        XCTAssertEqual(MetalPause.isPaused(plain), true)
        MetalPause.apply(shown: true, to: plain)
        XCTAssertEqual(MetalPause.isPaused(plain), false)
        XCTAssertNil(MetalPause.isPaused(UIView()), "no Metal view, nothing to pause")
    }

    // MARK: N1: settle passes never land on another history item

    func testBackAndForwardCancelTheSettlesAndTheTokenGuardsTheOtherPage() async throws {
        let page = "<html><body>\(tall)</body></html>"
        let web = await served(["a": page, "b": page], open: "a")
        defer { web.removeFromSuperview() }
        var issued = 0
        web.onLoadIssued = { issued += 1 }
        _ = try await js(web, "window.scrollTo(0, 300); 0")
        // Page B is reloaded and restored by the app (token 7).
        await open(web, "b")
        let itemB = web.backForwardList.currentItem
        _ = try await js(web, WebModeReload.restoreReportingScript(scrollX: 0, scrollY: 1500, token: 7))
        issued = 0
        web.goBack()
        try await arrive(web, path: "/a")
        XCTAssertEqual(issued, 1, "back is a new navigation to the tile: its settles are cancelled")
        XCTAssertFalse(WebModeReload.settleApplies(generation: 7, current: 7, itemUnchanged: web.backForwardList.currentItem === itemB),
                       "another history item")
        // Even if a settle slipped through, page A was never armed by that restore.
        _ = try await js(web, "window.scrollTo(0, 300); 0")
        _ = try await js(web, WebModeReload.settleScript(scrollX: 0, scrollY: 1500, token: 7) + " 0")
        let y = try await js(web, "window.scrollY") as? Double ?? -1
        XCTAssertEqual(y, 300, accuracy: 1, "page A keeps its own spot")
        web.goForward()
        try await arrive(web, path: "/b")
        XCTAssertEqual(issued, 2, "forward too")
    }

    // MARK: N2: manual scroll restoration on an app-restored reload

    func testRestoredReloadTurnsWebKitsRestoreOffThenBack() async throws {
        let start = ZoomScript.documentStart(host: "example.com", zoom: 1, tile: 834, bare: 834, restore: (0, 2400))
        let page = "<html><body>\(tall)<script>window.seenSetting = history.scrollRestoration;</script></body></html>"
        let web = await served(["a": page], open: "a", documentStart: start)
        defer { web.removeFromSuperview() }
        let real = "Object.getOwnPropertyDescriptor(History.prototype, 'scrollRestoration').get.call(history)"
        let during = try await js(web, real) as? String
        XCTAssertEqual(during, "manual", "WebKit's delayed history jump is off while the page settles")
        let seen = try await js(web, "window.seenSetting") as? String
        XCTAssertEqual(seen, "auto", "the page reads its own setting, not ours")
        let y = try await js(web, "window.scrollY") as? Double ?? -1
        XCTAssertEqual(y, 2400, accuracy: 2, "put on its spot at 100%, before didFinish's own restore")
        try await settle(1400)
        let after = try await js(web, real) as? String
        XCTAssertEqual(after, "auto", "back to WebKit's restore for back/forward")
        let shim = try await js(web, "Object.getOwnPropertyDescriptor(history, 'scrollRestoration') === undefined") as? Bool
        XCTAssertEqual(shim, true)

        // A real reload from a stale spot: WebKit's own restore (900) never lands on top of the app's (2400).
        _ = try await js(web, "window.scrollTo(0, 900); 0")
        try await settle(200)
        await waiter(web).run { web.reload() }
        let landed = try await js(web, "window.scrollY") as? Double ?? -1
        XCTAssertEqual(landed, 2400, accuracy: 2)
        try await settle(300)
        let held = try await js(web, "window.scrollY") as? Double ?? -1
        XCTAssertEqual(held, 2400, accuracy: 2, "no stale history jump after didFinish")
    }

    func testBackForwardKeepWebKitsRestoreAfterARestoredReload() async throws {
        let start = ZoomScript.documentStart(host: "example.com", zoom: 1, tile: 834, bare: 834, restore: (0, 2400))
        let page = "<html><body>\(tall)</body></html>"
        let web = await served(["a": page, "b": page], open: "a", documentStart: start)
        defer { web.removeFromSuperview() }
        try await settle(1400)
        _ = try await js(web, "window.scrollTo(0, 1200); 0")
        try await settle(200)
        // The next navigation is no app-restored reload: the tile installs its document-start copy without `restore`.
        web.configuration.userContentController.removeAllUserScripts()
        await open(web, "b")
        web.goBack()
        try await arrive(web, path: "/a")
        try await settle(300)
        let y = try await js(web, "window.scrollY") as? Double ?? -1
        XCTAssertEqual(y, 1200, accuracy: 2, "back lands where the user left it")
        let setting = try await js(web, "history.scrollRestoration") as? String
        XCTAssertEqual(setting, "auto")
    }

    func testPagesOwnManualSettingSurvivesAndATouchStopsThePut() async throws {
        let start = ZoomScript.documentStart(host: "example.com", zoom: 1, tile: 834, bare: 834, restore: (0, 2400))
        let html = "<html><body>\(tall)<script>history.scrollRestoration = 'manual'; window.dispatchEvent(new Event('touchstart'));</script></body></html>"
        let web = await served(["a": html], open: "a", documentStart: start)
        defer { web.removeFromSuperview() }
        let y = try await js(web, "window.scrollY") as? Double ?? -1
        XCTAssertEqual(y, 0, accuracy: 1, "a touch before load leaves the page where the user has it")
        _ = try await js(web, "window.__opadManualRestoreBack(); 0")
        let real = try await js(web, "history.scrollRestoration") as? String
        XCTAssertEqual(real, "manual", "the page's own choice is what is put back")
    }

    func testOtherHostsAndPlainLoadsKeepWebKitsRestore() async throws {
        let start = ZoomScript.documentStart(host: "example.com", zoom: 1, tile: 834, bare: 834, restore: (0, 2400))
        let web = await loaded("<html><body>\(tall)</body></html>", documentStart: start, host: "example.org")
        defer { web.removeFromSuperview() }
        let real = try await js(web, "history.scrollRestoration") as? String
        XCTAssertEqual(real, "auto")
        let y = try await js(web, "window.scrollY") as? Double ?? -1
        XCTAssertEqual(y, 0, accuracy: 1)
    }

    // MARK: N-P1: a pinned pop-out's titlebar on another workspace

    func testPinnedPopoutOnAnotherWorkspaceTakesTheKeysThroughTheShell() throws {
        let wm = WindowManager(storage: dir)
        let area = wm.area
        var ws2 = Workspace()
        for _ in 0..<2 { _ = ws2.add(Tile(kind: .terminal), in: area) }
        let pop = try XCTUnwrap(ws2.root).tiles[1].id
        XCTAssertTrue(ws2.togglePinnedPopout(pop, in: area))
        var ws1 = Workspace()
        _ = ws1.add(Tile(kind: .terminal), in: area)
        let host = try XCTUnwrap(ws1.root).tiles[0].id
        wm.desk.spaces[0] = ws1
        wm.desk.spaces[1] = ws2
        wm.desk.active = 0
        XCTAssertTrue(PopoutLayer.placements(spaces: wm.desk.spaces, active: 0, area: area).contains { $0.tile.id == pop },
                      "drawn on ws1")

        // The titlebar / grab zone / body tap.
        wm.focusTile(pop)
        XCTAssertEqual(wm.desk.active, 0, "no workspace switch")
        XCTAssertEqual(wm.currentTile?.id, pop, "keys go to the pop-out, not the window under it")
        XCTAssertEqual(wm.desk.current.focus, host)

        // Tapping the window under it takes them back.
        wm.focusTile(host)
        XCTAssertEqual(wm.currentTile?.id, host)
        XCTAssertNil(wm.desk.guest)

        // A focus move on ws1 ends it too.
        wm.focusTile(pop)
        wm.run("focus-left")
        XCTAssertEqual(wm.currentTile?.id, host)

        // ⌥W closes the pop-out in its own workspace and leaves ws1's window alone.
        wm.focusTile(pop)
        wm.run("close")
        XCTAssertEqual(wm.desk.active, 0)
        XCTAssertFalse(wm.desk.spaces[1].root?.tiles.contains { $0.id == pop } ?? false)
        XCTAssertEqual(wm.desk.current.root?.tiles.map(\.id), [host])
        XCTAssertEqual(wm.currentTile?.id, host)

        // Switching away and back never brings a stale guest back.
        wm.run("ws2"); wm.run("ws1")
        XCTAssertEqual(wm.currentTile?.id, host)
    }
}

private final class R22gPages: NSObject, WKURLSchemeHandler {
    let pages: [String: String]
    init(_ pages: [String: String]) { self.pages = pages }
    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        let url = task.request.url!
        let body = Data((pages[String(url.path.dropFirst())] ?? "<html><body>missing</body></html>").utf8)
        task.didReceive(URLResponse(url: url, mimeType: "text/html", expectedContentLength: body.count, textEncodingName: "utf-8"))
        task.didReceive(body)
        task.didFinish()
    }
    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {}
}

private final class R22gLoadWaiter: NSObject, WKNavigationDelegate {
    var continuation: CheckedContinuation<Void, Never>?
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { continuation?.resume(); continuation = nil }
    func load(_ web: WKWebView, html: String, host: String) async {
        await run { web.loadHTMLString(html, baseURL: URL(string: "https://\(host)/")) }
    }
    func run(_ start: () -> Void) async {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            continuation = c
            start()
        }
    }
}
