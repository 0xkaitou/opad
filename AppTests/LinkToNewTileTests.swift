import UIKit
import WebKit
import XCTest
@testable import OPad

/// A link clicked inside a streamed GUI app (xdg-open → Xpra open-url → `window.open`) opens as a new Web tile right
/// beside the stream, in the same workspace, with the keys. Only http and https get through.
@MainActor final class LinkToNewTileTests: XCTestCase {
    private var dir: URL!

    override func setUp() async throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: dir) }

    private func webTiles(_ wm: WindowManager) -> [Tile] { wm.desk.current.root?.tiles.filter { $0.kind == .web } ?? [] }

    /// The two leaves split side by side, if `a` and `b` are siblings.
    private func siblings(_ node: Node?, _ a: UUID, _ b: UUID) -> Bool {
        guard case let .split(_, _, _, first, second)? = node else { return false }
        if case let .leaf(x) = first, case let .leaf(y) = second, Set([x.id, y.id]) == Set([a, b]) { return true }
        return siblings(first, a, b) || siblings(second, a, b)
    }

    func testAStreamedAppsLinkOpensANewWebTileBesideItAndOnlyForHTTP() async throws {
        let wm = WindowManager(storage: dir)
        wm.desk.current = Workspace()
        let request = RemoteDisplayRequest(name: "Files", command: "files", backend: .xpra)
        let remote = try XCTUnwrap(wm.open(.remoteDisplay, request.encode()))
        let other = try XCTUnwrap(wm.open(.terminal))
        XCTAssertEqual(wm.desk.current.focus, other, "another tile has the keys when the link is clicked")

        let session = RemoteDisplaySession(tileID: remote, request: request)
        let surface = RemoteDisplayWebSurface(
            url: URL(string: "http://127.0.0.1:6080/")!, streamPort: 6080, backend: .xpra, syncClipboard: false,
            palette: Theme.current("builtin:tokyo-night"), session: session, focused: true, focus: {},
            openWebTile: { wm.openLink($0, beside: remote) }, onFailure: { _ in })
        let coordinator = RemoteDisplayWebSurface.Coordinator(surface)
        let config = WKWebViewConfiguration()
        config.userContentController.add(coordinator, name: RemoteDisplayWebSurface.openURLHandler)
        config.userContentController.addUserScript(WKUserScript(source: RemoteDisplayWebView.inputBridgeScript,
                                                                injectionTime: .atDocumentStart, forMainFrameOnly: true))
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 400, height: 300), configuration: config)
        web.navigationDelegate = coordinator
        web.uiDelegate = coordinator
        defer { config.userContentController.removeScriptMessageHandler(forName: RemoteDisplayWebSurface.openURLHandler) }
        web.loadHTMLString("<html><body>stream</body></html>", baseURL: URL(string: "http://127.0.0.1:6080/"))
        for _ in 0..<100 where web.isLoading || web.url == nil { try await Task.sleep(for: .milliseconds(50)) }

        // Xpra's own check after window.open: a live window means no "popup blocked" fallback.
        let xpra = "(u) => { const w = window.open(u, '_blank'); return !!(w && !w.closed && w.closed !== undefined); }"
        let opened = try await web.evaluateJavaScript("(\(xpra))('https://example.com/shared?x=1')") as? Bool
        XCTAssertEqual(opened, true, "Xpra sees an open window, so it shows no fallback")
        for _ in 0..<40 where webTiles(wm).isEmpty { try await Task.sleep(for: .milliseconds(50)) }
        let tile = try XCTUnwrap(webTiles(wm).first, "the link opened a Web tile")
        XCTAssertEqual(tile.address, "https://example.com/shared?x=1")
        XCTAssertEqual(webTiles(wm).count, 1)
        XCTAssertEqual(wm.desk.current.focus, tile.id, "the new tile has the keys")
        XCTAssertTrue(siblings(wm.desk.current.root, remote, tile.id), "it split the stream's tile, not the focused one")

        // The same click reaching the bridge twice opens one tile.
        _ = try await web.evaluateJavaScript("(\(xpra))('https://example.com/shared?x=1')")
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(webTiles(wm).count, 1)

        // Anything but http(s) is refused, both by the bridge and by the native side when posted straight to it.
        for bad in ["javascript:alert(1)", "file:///etc/passwd", "data:text/html,<b>x</b>", "ftp://example.com/f",
                    "vbscript:x", "about:blank"] {
            let result = try await web.evaluateJavaScript("(\(xpra))(\(String(reflecting: bad)))") as? Bool
            XCTAssertEqual(result, false, "\(bad): no window")
            _ = try await web.evaluateJavaScript("webkit.messageHandlers.opadOpenURL.postMessage(\(String(reflecting: bad))); 0")
        }
        _ = try await web.evaluateJavaScript("webkit.messageHandlers.opadOpenURL.postMessage({url: 'https://example.org'}); 0")
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(webTiles(wm).count, 1, "no tile for file, javascript, data or a non-string")
        XCTAssertEqual(wm.desk.current.root?.tiles.count, 3)

        // A second, different http link opens a second tile.
        _ = try await web.evaluateJavaScript("(\(xpra))('http://example.net/')")
        for _ in 0..<40 where webTiles(wm).count < 2 { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertEqual(webTiles(wm).compactMap(\.address).sorted(), ["http://example.net/", "https://example.com/shared?x=1"])
    }
}
