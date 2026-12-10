import XCTest
import WebKit
@testable import OPad

/// R22f on real WebKit and a real WindowManager: the zoom watch re-zooms an SPA's swapped or edited viewport meta, the
/// document-start copy zooms before the page's own scripts run, reloads tell the tile before WebKit starts, the restore
/// hold repairs a jump nobody asked for, and a pop-out hidden by fullscreen waits at its own frame.
@MainActor final class R22fIntegrationTests: XCTestCase {
    private func loaded(_ html: String, zoomStart: Double? = nil, host: String = "example.com") async -> TileWebView {
        let cfg = WKWebViewConfiguration()
        cfg.defaultWebpagePreferences.preferredContentMode = .desktop
        if let zoomStart {
            cfg.userContentController.addUserScript(WKUserScript(source: ZoomScript.documentStart(host: "example.com", zoom: zoomStart, tile: 834, bare: 834),
                                                                 injectionTime: .atDocumentStart, forMainFrameOnly: true))
        }
        let web = TileWebView(frame: CGRect(x: 0, y: 0, width: 834, height: 900), configuration: cfg)
        let window = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.windows.first }.first!
        window.addSubview(web)
        let waiter = R22fLoadWaiter(); web.navigationDelegate = waiter
        await waiter.load(web, html: html, host: host)
        objc_setAssociatedObject(web, &Self.key, waiter, .OBJC_ASSOCIATION_RETAIN)
        return web
    }
    private static var key = 0
    private func js(_ web: WKWebView, _ script: String) async throws -> Any? { try await web.evaluateJavaScript(script) }
    private func settle(_ ms: UInt64 = 300) async throws { try await Task.sleep(nanoseconds: ms * 1_000_000) }
    private func content(_ web: WKWebView) async throws -> String {
        try await js(web, "document.querySelector('meta[name=\"viewport\"]').getAttribute('content')") as? String ?? ""
    }
    private let tall = "<div style='height:6000px'>text</div>"

    // MARK: n-N2b (P0) + P1-2

    func testSPAMetaSwapAfterLoadStaysZoomed() async throws {
        let web = await loaded("<html><head><meta name='viewport' content='width=device-width'></head><body>\(tall)</body></html>")
        defer { web.removeFromSuperview() }
        BrowserZoom.render(2, in: web)
        try await settle()
        let zoomed = try await content(web)
        XCTAssertTrue(zoomed.hasPrefix("width=417,"), zoomed)
        // pushState + a framework swapping the whole viewport meta, well after load.
        _ = try await js(web, """
            history.pushState({}, '', '/next');
            document.querySelector('meta[name="viewport"]').remove();
            const m = document.createElement('meta'); m.name = 'viewport'; m.content = 'width=device-width, initial-scale=1';
            document.head.appendChild(m); 0
            """)
        try await settle()
        let swapped = try await content(web)
        XCTAssertTrue(swapped.hasPrefix("width=417,"), swapped)
        let width = try await js(web, "innerWidth") as? Double ?? 0
        XCTAssertEqual(width, 417, accuracy: 2, "the zoom held, not 100%")
    }

    func testPageEditOfItsMetaContentIsReZoomedWithoutLooping() async throws {
        let web = await loaded("<html><head><meta name='viewport' content='width=device-width'></head><body>\(tall)</body></html>")
        defer { web.removeFromSuperview() }
        BrowserZoom.render(2, in: web)
        try await settle()
        _ = try await js(web, """
            window.__r22fCalls = 0; const f = window.__opadZoom; window.__opadZoom = () => { window.__r22fCalls++; return f(); };
            document.querySelector('meta[name="viewport"]').setAttribute('content', 'width=800'); 0
            """)
        try await settle()
        let edited = try await content(web)
        XCTAssertTrue(edited.hasPrefix("width=400,"), "the page's new 800 is its 100%: \(edited)")
        let original = try await js(web, "document.querySelector('meta[name=\"viewport\"]').dataset.opadOriginal") as? String
        XCTAssertEqual(original, "width=800")
        let calls = try await js(web, "window.__r22fCalls") as? Int ?? 99
        XCTAssertLessThanOrEqual(calls, 2, "its own write never answers itself")
        let watching = try await js(web, "!!window.__opadZoomWatch") as? Bool
        XCTAssertEqual(watching, true)
    }

    func testBackAtHundredPercentTheWatchDisconnects() async throws {
        let web = await loaded("<html><head><meta name='viewport' content='width=device-width'></head><body>\(tall)</body></html>")
        defer { web.removeFromSuperview() }
        BrowserZoom.render(2, in: web)
        try await settle()
        BrowserZoom.render(1, in: web)
        try await settle()
        let watching = try await js(web, "!!window.__opadZoomWatch") as? Bool
        XCTAssertEqual(watching, false)
        let back = try await content(web)
        XCTAssertEqual(back, "width=device-width")
    }

    // MARK: n-N2 document start

    func testDocumentStartZoomsBeforeThePagesOwnScripts() async throws {
        let html = "<html><head><meta name='viewport' content='width=device-width'><script>window.__seen = document.querySelector('meta[name=\"viewport\"]').getAttribute('content');</script></head><body>\(tall)</body></html>"
        let web = await loaded(html, zoomStart: 2)
        defer { web.removeFromSuperview() }
        let seen = try await js(web, "window.__seen") as? String ?? ""
        XCTAssertTrue(seen.hasPrefix("width=417,"), "zoomed before the page ran any script: \(seen)")
        let other = await loaded(html, zoomStart: 2, host: "other.example")
        defer { other.removeFromSuperview() }
        let untouched = try await js(other, "window.__seen") as? String
        XCTAssertEqual(untouched, "width=device-width", "another host is left alone")
    }

    func testInstallDocumentStartKeepsOtherScriptsAndReplacesItsOwn() async throws {
        let web = await loaded("<html><body>\(tall)</body></html>")
        defer { web.removeFromSuperview() }
        let controller = web.configuration.userContentController
        controller.addUserScript(WKUserScript(source: "/* other */", injectionTime: .atDocumentStart, forMainFrameOnly: true))
        BrowserZoom.installDocumentStart(2, host: "a.example", in: web)
        BrowserZoom.installDocumentStart(1.5, host: "b.example", in: web)
        BrowserZoom.installDocumentStart(1.5, host: "b.example", in: web)
        let ours = controller.userScripts.filter { $0.source.hasPrefix(ZoomScript.documentStartMarker) }
        XCTAssertEqual(ours.count, 1)
        XCTAssertTrue(ours[0].source.contains("'b.example'"))
        XCTAssertTrue(controller.userScripts.contains { $0.source == "/* other */" })
    }

    // MARK: P1-4 + P1-3 reload issue

    func testReloadAndLoadTellTheTileBeforeWebKitStarts() async throws {
        let web = await loaded("<html><body style='margin:0'>\(tall)</body></html>")
        defer { web.removeFromSuperview() }
        var issued = 0
        web.onLoadIssued = { issued += 1 }
        _ = try await js(web, "window.scrollTo(0, 1200); 0")
        try await settle(100)
        web.reload()
        XCTAssertEqual(issued, 1, "synchronously, so the old slow-load timer is cancelled first")
        let spot = try XCTUnwrap(web.reloadSpot)
        XCTAssertEqual(spot.y, 1200, accuracy: 2, "a 100% reload records its spot for a mid-load zoom")
        if web.isLoading {
            web.zoomChangedWhileLoading()
            XCTAssertEqual(try XCTUnwrap(web.pendingScrollRestore).y, 1200, accuracy: 2)
        }
        web.load(URLRequest(url: URL(string: "about:blank")!))
        XCTAssertEqual(issued, 2)
        XCTAssertNil(web.reloadSpot, "a new address never inherits the reload's spot")
    }

    // MARK: P1-1 restore hold

    func testRestoreHoldRepairsAStaleJumpButNotTheUser() async throws {
        let web = await loaded("<html><body style='margin:0'>\(tall)</body></html>")
        defer { web.removeFromSuperview() }
        _ = try await js(web, WebModeReload.restoreReportingScript(scrollX: 0, scrollY: 1500))
        try await settle(40)
        // WebKit's history restore 33-50 ms later: no key, wheel or touch.
        _ = try await js(web, "window.scrollTo(0, 4866); 0")
        try await settle(120)
        let held = try await js(web, "window.scrollY") as? Double ?? -1
        XCTAssertEqual(held, 1500, accuracy: 1)
        // The user swipes: a real touch, then the page moves. Neither the hold nor the settle pulls it back.
        _ = try await js(web, "window.dispatchEvent(new Event('touchstart')); window.scrollTo(0, 2600); 0")
        try await settle(120)
        _ = try await js(web, WebModeReload.settleScript(scrollX: 0, scrollY: 1500) + " 0")
        let user = try await js(web, "window.scrollY") as? Double ?? -1
        XCTAssertEqual(user, 2600, accuracy: 1)
    }

    // MARK: w-NEW-E1 + W-F1

    func testPinnedPopoutHiddenByFullscreenWaitsAtItsOwnFrame() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let wm = WindowManager(storage: dir)
        let area = CGRect(x: 10, y: 38, width: 1174, height: 788)
        var ws2 = Workspace()
        for _ in 0..<2 { _ = ws2.add(Tile(kind: .terminal), in: area) }
        let pop = try XCTUnwrap(ws2.root).tiles[1].id
        XCTAssertTrue(ws2.togglePinnedPopout(pop, in: area))
        var ws1 = Workspace()
        _ = ws1.add(Tile(kind: .terminal), in: area)
        ws1.isFullscreen = true
        wm.desk.spaces[1] = ws1
        wm.desk.spaces[2] = ws2
        wm.desk.active = 1
        XCTAssertTrue(PopoutLayer.placements(spaces: wm.desk.spaces, active: 1, area: area).isEmpty, "fullscreen hides it")
        let shown = try XCTUnwrap(PopoutLayer.placements(spaces: wm.desk.spaces, active: 2, area: area).first { $0.tile.id == pop })
        XCTAssertEqual(PopoutLayer.restingFrame(of: pop, in: wm.desk.spaces[2], area: area), shown.frame,
                       "leaving fullscreen does not grow it from the whole tile area")
        XCTAssertTrue(WorkspaceSlide.slides(motion: true, preference: wm.config.wm?.workspaceTransition, fullscreen: true))
    }
}

private final class R22fLoadWaiter: NSObject, WKNavigationDelegate {
    var continuation: CheckedContinuation<Void, Never>?
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { continuation?.resume(); continuation = nil }
    func load(_ web: WKWebView, html: String, host: String) async {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            continuation = c
            web.loadHTMLString(html, baseURL: URL(string: "https://\(host)/"))
        }
    }
}
