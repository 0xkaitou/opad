import XCTest
import WebKit
import SwiftUI
@testable import OPad

/// R22h on real WebKit and a real WindowManager: a scroll made while a restored reload loads survives didFinish and its
/// settles, a page's own manual scroll restoration is left alone, fast focus/blur viewport edits keep 200% while a real
/// width fight is still given up on, a guest pop-out's send moves only itself and every direction ends the guest, and
/// the crash banner keeps the page's address in the bar.
@MainActor final class R22hIntegrationTests: XCTestCase {
    private var dir: URL!
    override func setUp() {
        super.setUp()
        dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    }
    override func tearDown() {
        try? FileManager.default.removeItem(at: dir)
        super.tearDown()
    }

    private static var key = 0
    private func web(_ cfg: WKWebViewConfiguration, documentStart: String?) -> TileWebView {
        cfg.defaultWebpagePreferences.preferredContentMode = .desktop
        if let documentStart {
            cfg.userContentController.addUserScript(WKUserScript(source: documentStart, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        }
        let web = TileWebView(frame: CGRect(x: 0, y: 0, width: 834, height: 900), configuration: cfg)
        let window = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.windows.first }.first!
        window.addSubview(web)
        return web
    }
    private func loaded(_ html: String) async -> TileWebView {
        let web = web(WKWebViewConfiguration(), documentStart: nil)
        let waiter = R22hLoadWaiter(); web.navigationDelegate = waiter
        await waiter.run { web.loadHTMLString(html, baseURL: URL(string: "https://example.com/")) }
        objc_setAssociatedObject(web, &Self.key, waiter, .OBJC_ASSOCIATION_RETAIN)
        return web
    }
    /// Served under opadtest://example.com/<path>, so the reload document-start script applies to its host.
    private func served(_ page: String, documentStart: String) async -> TileWebView {
        let cfg = WKWebViewConfiguration()
        cfg.setURLSchemeHandler(R22hPages(["a": page]), forURLScheme: "opadtest")
        let web = web(cfg, documentStart: documentStart)
        let waiter = R22hLoadWaiter(); web.navigationDelegate = waiter
        await waiter.run { web.load(URLRequest(url: URL(string: "opadtest://example.com/a")!)) }
        objc_setAssociatedObject(web, &Self.key, waiter, .OBJC_ASSOCIATION_RETAIN)
        return web
    }
    private func js(_ web: WKWebView, _ script: String) async throws -> Any? { try await web.evaluateJavaScript(script) }
    private func settle(_ ms: UInt64 = 300) async throws { try await Task.sleep(nanoseconds: ms * 1_000_000) }
    private func y(_ web: WKWebView) async throws -> Double { try await js(web, "window.scrollY") as? Double ?? -1 }
    private let tall = "<div style='height:6000px'>text</div>"
    private let restore = ZoomScript.documentStart(host: "example.com", zoom: 1, tile: 834, bare: 834, restore: (0, 2400))

    /// What didFinish does: the reporting restore, then the settle passes unless it came back skipped.
    private func didFinish(_ web: WKWebView) async throws -> Bool {
        let result = try await js(web, WebModeReload.restoreReportingScript(scrollX: 0, scrollY: 2400, token: 5))
        if WebModeReload.restoreSkipped(result) { return true }
        for delay in WebModeReload.settleDelays {
            try await settle(UInt64(delay * 1000))
            _ = try await js(web, WebModeReload.settleScript(scrollX: 0, scrollY: 2400, token: 5) + " 0")
        }
        return false
    }

    // MARK: S-1: a scroll during DOMContentLoaded -> load

    func testScrollBetweenDOMContentLoadedAndLoadSurvivesDidFinishAndSettles() async throws {
        // The user presses a scroll key (R22i s-N2: only a scroll counts) and scrolls once the document is parsed, while the page is still loading.
        let page = """
            <html><body>\(tall)<script>
              document.addEventListener('DOMContentLoaded', () => { window.dispatchEvent(new KeyboardEvent('keydown', { key: 'ArrowDown' })); window.scrollTo(0, 600); });
            </script></body></html>
            """
        let web = await served(page, documentStart: restore)
        defer { web.removeFromSuperview() }
        let atFinish = try await y(web)
        XCTAssertEqual(atFinish, 600, accuracy: 1, "the load put left the user's scroll")
        let touched = try await js(web, "window.\(WebModeReload.manualTouchedFlag)") as? Bool
        XCTAssertEqual(touched, true)
        let skipped = try await didFinish(web)
        XCTAssertTrue(skipped, "didFinish restores nothing and queues no settles")
        try await settle(200)
        let after = try await y(web)
        XCTAssertEqual(after, 600, accuracy: 1, "nothing undid the user's scroll")
        // Even a settle that was already queued leaves it.
        _ = try await js(web, WebModeReload.settleScript(scrollX: 0, scrollY: 2400, token: 5) + " 0")
        let late = try await y(web)
        XCTAssertEqual(late, 600, accuracy: 1)
    }

    func testUntouchedRestoredReloadStillLandsOnItsSpot() async throws {
        let web = await served("<html><body>\(tall)</body></html>", documentStart: restore)
        defer { web.removeFromSuperview() }
        let skipped = try await didFinish(web)
        XCTAssertFalse(skipped)
        let landed = try await y(web)
        XCTAssertEqual(landed, 2400, accuracy: 2, "the restore still works when nobody touched the page")
    }

    // MARK: S-2: the page's own scrollRestoration = 'manual'

    func testPagesOwnManualScrollRestorationSkipsPutAndDidFinish() async throws {
        let page = "<html><head><script>history.scrollRestoration = 'manual';</script></head><body>\(tall)</body></html>"
        let web = await served(page, documentStart: restore)
        defer { web.removeFromSuperview() }
        let flag = try await js(web, "window.\(WebModeReload.pageManualFlag)") as? Bool
        XCTAssertEqual(flag, true)
        let atFinish = try await y(web)
        XCTAssertEqual(atFinish, 0, accuracy: 1, "no DCL / load put")
        let skipped = try await didFinish(web)
        XCTAssertTrue(skipped, "no didFinish restore, no settles")
        let after = try await y(web)
        XCTAssertEqual(after, 0, accuracy: 1, "the page places itself")
        let setting = try await js(web, "history.scrollRestoration") as? String
        XCTAssertEqual(setting, "manual")
    }

    // MARK: Z-H1: fast focus/blur with the "set" snippet

    private let formPage = """
        <html><head><meta name='viewport' content='width=device-width, initial-scale=1'></head><body>
        <input id='in0'><input id='in1'><input id='in2'><input id='in3'><input id='in4'><input id='in5'>
        <div style='height:6000px'>text</div>
        <script>
          const meta = document.querySelector('meta[name="viewport"]');
          document.addEventListener('focusin', () => meta.setAttribute('content', 'width=device-width, initial-scale=1, maximum-scale=1'));
          document.addEventListener('focusout', () => meta.setAttribute('content', 'width=device-width, initial-scale=1'));
          window.step = (i) => { const from = document.getElementById('in' + ((i + 5) % 6)), to = document.getElementById('in' + (i % 6));
            from.dispatchEvent(new FocusEvent('focusout', { bubbles: true })); to.dispatchEvent(new FocusEvent('focusin', { bubbles: true })); };
        </script></body></html>
        """

    func testTenFastFocusChangesKeep200WithoutAGiveUp() async throws {
        let web = await loaded(formPage)
        defer { web.removeFromSuperview() }
        BrowserZoom.render(2, in: web)
        try await settle()
        // One Tab: blur and focus in one task (one batched record), 10 of them 30 ms apart.
        for i in 1...10 {
            _ = try await js(web, "window.step(\(i)); 0")
            try await settle(30)
        }
        // And split across tasks (blur, then focus a frame later), the other order WebKit may deliver them in.
        for i in 11...20 {
            _ = try await js(web, "document.getElementById('in\((i + 5) % 6)').dispatchEvent(new FocusEvent('focusout', { bubbles: true })); 0")
            try await settle(15)
            _ = try await js(web, "document.getElementById('in\(i % 6)').dispatchEvent(new FocusEvent('focusin', { bubbles: true })); 0")
            try await settle(15)
        }
        try await settle()
        let gaveUp = try await js(web, "window.__opadZoomGaveUp || 0") as? Int ?? -1
        XCTAssertEqual(gaveUp, 0, "no fight was counted")
        let watching = try await js(web, "!!window.__opadZoomWatch") as? Bool
        XCTAssertEqual(watching, true, "the watch is still on")
        let width = try await js(web, "innerWidth") as? Double ?? 0
        XCTAssertEqual(width, 417, accuracy: 2, "still exactly 200%")
        let content = try await js(web, "document.querySelector('meta[name=\"viewport\"]').getAttribute('content')") as? String ?? ""
        XCTAssertTrue(content.hasPrefix("width=417,"), content)
    }

    func testRealWidthFightIsStillGivenUpOn() async throws {
        // The page puts its own viewport back whenever anyone changes it (no key or focus involved).
        let html = """
            <html><head><meta name='viewport' content='width=device-width, initial-scale=1, maximum-scale=1'></head><body>\(tall)
            <script>
              window.pageWrites = 0;
              const meta = document.querySelector('meta[name="viewport"]');
              const own = 'width=device-width, initial-scale=1, maximum-scale=1';
              new MutationObserver(() => { if (meta.getAttribute('content') !== own) { window.pageWrites++; meta.setAttribute('content', own); } })
                .observe(meta, { attributes: true, attributeFilter: ['content'] });
            </script></body></html>
            """
        let web = await loaded(html)
        defer { web.removeFromSuperview() }
        BrowserZoom.render(2, in: web)
        try await settle(1200)
        let gaveUp = try await js(web, "window.__opadZoomGaveUp || 0") as? Int ?? 0
        XCTAssertGreaterThanOrEqual(gaveUp, 1, "Z-N1 still stops a real fight")
        let writes = try await js(web, "window.pageWrites") as? Int ?? -1
        XCTAssertLessThanOrEqual(writes, ZoomScript.fightAnswers + 1, "bounded, not a loop")
        try await settle(400)
        let later = try await js(web, "window.pageWrites") as? Int ?? -1
        XCTAssertEqual(later, writes, "nothing is still fighting")
    }

    // MARK: w-G1 / w-G2 / w-G4: guest pop-out through the shell

    private func shellWithPinnedPopout() throws -> (WindowManager, pop: UUID, host: UUID) {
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
        return (wm, pop, host)
    }
    private func copies(_ id: UUID, _ wm: WindowManager) -> Int {
        wm.desk.spaces.reduce(0) { $0 + ($1.root?.tiles.filter { $0.id == id }.count ?? 0) }
    }

    func testGuestSendOneToNineMovesOnlyThePopout() throws {
        for num in 1...9 {
            let (wm, pop, host) = try shellWithPinnedPopout()
            wm.focusTile(pop)
            XCTAssertEqual(wm.currentTile?.id, pop)
            wm.run("send\(num)")
            XCTAssertNil(wm.desk.guest, "send\(num)")
            XCTAssertEqual(copies(pop, wm), 1, "send\(num): no duplicate")
            XCTAssertEqual(wm.desk.spaces[num - 1].root?.tiles.contains { $0.id == pop }, true, "send\(num): it went there")
            XCTAssertEqual(wm.desk.spaces[0].root?.tiles.contains { $0.id == host }, true, "send\(num): ws1's window kept")
            XCTAssertEqual(copies(host, wm), 1, "send\(num): ws1's window not copied")
            XCTAssertEqual(wm.desk.active, num - 1)
            XCTAssertEqual(wm.currentTile?.id, pop, "send\(num): the moved window keeps the keys")
        }
    }

    func testBareDirectionsAndWindowActionsEndTheGuestWithoutLosingWindows() throws {
        for action in ["left", "right", "up", "down", "swap-left", "resize-left", "fullscreen", "monocle"] {
            let (wm, pop, host) = try shellWithPinnedPopout()
            wm.focusTile(pop)
            wm.run(action)
            XCTAssertNil(wm.desk.guest, action)
            XCTAssertEqual(copies(pop, wm), 1, action)
            XCTAssertEqual(wm.desk.spaces[1].root?.tiles.contains { $0.id == pop }, true, "\(action): the pop-out stays home")
            XCTAssertEqual(wm.desk.spaces[0].root?.tiles.map(\.id), [host], "\(action): ws1 unchanged")
        }
        for action in ["minimize", "move-scratchpad"] {
            let (wm, pop, _) = try shellWithPinnedPopout()
            wm.focusTile(pop)
            wm.run(action)
            // R22i w-I1: move-scratchpad refuses the guest pop-out and keeps it focused, instead of ending the guest.
            if action == "minimize" { XCTAssertNil(wm.desk.guest, action) } else { XCTAssertEqual(wm.desk.guest?.tile, pop, action) }
            XCTAssertEqual(copies(pop, wm), 1, "\(action): no duplicate")
            XCTAssertNotEqual(wm.desk.scratchpad?.tile.id, pop, "\(action): the guest is not copied into the scratchpad")
        }
    }

    func testWorkspaceSwitchEndsTheGuest() throws {
        let (wm, pop, host) = try shellWithPinnedPopout()
        wm.focusTile(pop)
        wm.run("ws3")
        XCTAssertNil(wm.desk.guest)
        wm.run("ws1")
        XCTAssertNil(wm.desk.guest)
        XCTAssertEqual(wm.currentTile?.id, host)
    }

    // MARK: Z-H2: the crash banner keeps the address

    func testCrashBannerKeepsTheURLInTheAddressBar() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        defer { window.isHidden = true; previous?.makeKey() }
        let surfaces = TileSurfaces()
        let tile = BrowserTile(surfaces: surfaces, address: nil, preset: nil,
                               palette: Theme.current("builtin:tokyo-night"), focus: {}, newTile: { _ in }, onURL: { _ in })
        let host = UIHostingController(rootView: tile.frame(width: 640, height: 480))
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.layoutIfNeeded()
        let web = try XCTUnwrap(surfaces.web)
        let page = URL(string: "https://example.com/stopped")!
        web.loadHTMLString("<html><body><p id='probe'>text</p></body></html>", baseURL: page)
        for _ in 0..<60 {
            try await settle(50)
            if web.url == page, (try? await js(web, "document.readyState")) as? String == "complete" { break }
        }
        try await settle(200)
        XCTAssertEqual(surfaces.chrome.url, page)
        let coordinator = try XCTUnwrap(web.navigationDelegate as? BrowserTile.Coordinator)
        coordinator.webViewWebContentProcessDidTerminate(web) // the first stop reloads once
        coordinator.webViewWebContentProcessDidTerminate(web) // the second shows "Page stopped again"
        XCTAssertEqual(surfaces.chrome.failedURL, page, "the bar keeps the page that stopped")
        XCTAssertEqual(surfaces.browserContainer?.retryURL, page)
        XCTAssertEqual(AddressDisplay.text(page: nil, failed: surfaces.chrome.failedURL), page.absoluteString,
                       "with WebKit's url gone the bar still reads the address")
    }
}

private final class R22hPages: NSObject, WKURLSchemeHandler {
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

private final class R22hLoadWaiter: NSObject, WKNavigationDelegate {
    var continuation: CheckedContinuation<Void, Never>?
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { continuation?.resume(); continuation = nil }
    func run(_ start: () -> Void) async {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            continuation = c
            start()
        }
    }
}
