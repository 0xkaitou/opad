import XCTest
import WebKit
@testable import OPad

/// R22e n-N2 and n P2 on real WebKit: the zoom render is idempotent, follows the page's own viewport meta, and the
/// settle never steps back a page the user moved by one CSS px.
@MainActor final class R22eIntegrationTests: XCTestCase {
    private func loaded(_ html: String) async -> TileWebView {
        let cfg = WKWebViewConfiguration()
        cfg.defaultWebpagePreferences.preferredContentMode = .desktop
        let web = TileWebView(frame: CGRect(x: 0, y: 0, width: 834, height: 900), configuration: cfg)
        let host = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.windows.first }.first!
        host.addSubview(web)
        let waiter = R22eLoadWaiter(); web.navigationDelegate = waiter
        await waiter.load(web, html: html)
        objc_setAssociatedObject(web, &Self.key, waiter, .OBJC_ASSOCIATION_RETAIN)
        return web
    }
    private static var key = 0
    private func js(_ web: WKWebView, _ script: String) async throws -> Any? { try await web.evaluateJavaScript(script) }
    private func settle() async throws { try await Task.sleep(nanoseconds: 300_000_000) }

    private let tall = "<div style='height:6000px'>text</div>"

    /// The didFinish render after the didCommit one changes nothing: no second viewport write, no second re-layout.
    func testSecondRenderWritesNothing() async throws {
        let web = await loaded("<html><head><meta name='viewport' content='width=device-width'></head><body>\(tall)</body></html>")
        defer { web.removeFromSuperview() }
        BrowserZoom.render(2, in: web)
        try await settle()
        _ = try await js(web, """
            window.__r22eWrites = 0;
            new MutationObserver((r) => { window.__r22eWrites += r.length; })
              .observe(document.head, { attributes: true, childList: true, subtree: true }); 0
            """)
        BrowserZoom.render(2, in: web)
        try await settle()
        let v1 = try await js(web, "window.__r22eWrites")
        XCTAssertEqual(v1 as? Int, 0)
        let v2 = try await js(web, "document.querySelectorAll('meta[name=\"viewport\"]').length")
        XCTAssertEqual(v2 as? Int, 1)
        let v3 = try await js(web, "innerWidth")
        XCTAssertEqual(v3 as? Double ?? 0, 417, accuracy: 2)
    }

    /// At commit the page's own viewport meta is not parsed yet, so the render adds one. When the page's arrives later it
    /// is zoomed at once and the stand-in goes; the page never lays out at its unzoomed width.
    func testPagesOwnViewportArrivingLateIsZoomed() async throws {
        let web = await loaded("<html><head></head><body>\(tall)</body></html>")
        defer { web.removeFromSuperview() }
        _ = try await js(web, "Object.defineProperty(document, 'readyState', { configurable: true, get: () => 'loading' }); 0")
        BrowserZoom.render(2, in: web)
        try await settle()
        let v4 = try await js(web, "document.querySelector('meta[name=\"viewport\"]').dataset.opadOriginal")
        XCTAssertEqual(v4 as? String, "__opad_none__")
        _ = try await js(web, "const m = document.createElement('meta'); m.name = 'viewport'; m.content = 'width=600'; document.head.appendChild(m); 0")
        try await settle()
        let v5 = try await js(web, "document.querySelectorAll('meta[name=\"viewport\"]').length")
        XCTAssertEqual(v5 as? Int, 1)
        let content = try await js(web, "document.querySelector('meta[name=\"viewport\"]').getAttribute('content')") as? String ?? ""
        XCTAssertTrue(content.hasPrefix("width=300,"), content)
        let v6 = try await js(web, "document.querySelector('meta[name=\"viewport\"]').dataset.opadOriginal")
        XCTAssertEqual(v6 as? String, "width=600")
    }

    /// Plain zoomed restore still lands, and a 1 CSS px move by the user before the settle is left alone.
    func testSettleLeavesAOnePixelUserMoveAlone() async throws {
        let web = await loaded("<html><body style='margin:0'>\(tall)</body></html>")
        defer { web.removeFromSuperview() }
        let v7 = try await js(web, WebModeReload.restoreReportingScript(scrollX: 0, scrollY: 1500))
        let landed = try XCTUnwrap(WebModeReload.scroll(from: v7))
        XCTAssertEqual(landed.y, 1500, accuracy: 1)
        // Nobody pressed anything: the settle repairs a page that moved off the spot.
        _ = try await js(web, "window.scrollTo(0, \(landed.y + 40)); 0")
        _ = try await js(web, WebModeReload.settleScript(scrollX: 0, scrollY: 1500) + " 0")
        let v9 = try await js(web, "window.scrollY")
        XCTAssertEqual(v9 as? Double ?? -1, 1500, accuracy: 1)
        // The user's ↓ (a real keydown) moves it 1 CSS px: the settle leaves it there.
        _ = try await js(web, "window.dispatchEvent(new KeyboardEvent('keydown', { key: 'ArrowDown' })); window.scrollTo(0, \(landed.y + 1)); 0")
        _ = try await js(web, WebModeReload.settleScript(scrollX: 0, scrollY: 1500) + " 0")
        let v8 = try await js(web, "window.scrollY")
        XCTAssertEqual(v8 as? Double ?? -1, landed.y + 1, accuracy: 0.5)
    }

    /// n-N1: a scroll view that is not being touched restores; the real UIScrollView reports idle after a load.
    func testIdleScrollViewRestores() async throws {
        let web = await loaded("<html><body>\(tall)</body></html>")
        defer { web.removeFromSuperview() }
        let s = web.scrollView
        XCTAssertTrue(WebModeReload.restoresAtFinish(tracking: s.isTracking, dragging: s.isDragging, decelerating: s.isDecelerating))
    }
}

private final class R22eLoadWaiter: NSObject, WKNavigationDelegate {
    var continuation: CheckedContinuation<Void, Never>?
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { continuation?.resume(); continuation = nil }
    func load(_ web: WKWebView, html: String) async {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            continuation = c
            web.loadHTMLString(html, baseURL: URL(string: "https://example.com/"))
        }
    }
}
