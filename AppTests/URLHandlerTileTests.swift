import SwiftUI
import UIKit
import WebKit
import XCTest
@testable import OPad

/// G-k079e6d8f: a configured custom-scheme link opens a new Terminal tile beside the tile it came from, focused, running
/// the handler's command on its host with the URL as one quoted word: from a Web tile (a click the user made) and from
/// a streamed app (Xpra open-url → `window.open`). Unconfigured and dangerous schemes open nothing.
@MainActor final class URLHandlerTileTests: XCTestCase {
    private var dir: URL!
    private let handler = URLHandlerSpec(scheme: "myapp", host: "Box", command: "/usr/local/bin/tool --open {url}", title: "Tool")

    override func setUp() async throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    override func tearDown() async throws { try? FileManager.default.removeItem(at: dir) }

    private func wait(_ ms: Int) async { try? await Task.sleep(for: .milliseconds(ms)) }
    private func terminals(_ wm: WindowManager) -> [Tile] {
        wm.desk.current.root?.tiles.filter { $0.kind == .terminal && $0.tuiCommand != nil } ?? []
    }
    private func siblings(_ node: Node?, _ a: UUID, _ b: UUID) -> Bool {
        guard case let .split(_, _, _, first, second)? = node else { return false }
        if case let .leaf(x) = first, case let .leaf(y) = second, Set([x.id, y.id]) == Set([a, b]) { return true }
        return siblings(first, a, b) || siblings(second, a, b)
    }
    private func shell() -> WindowManager {
        let wm = WindowManager(storage: dir)
        wm.desk.current = Workspace()
        wm.config.hosts = [Host(name: "Other", hostname: "other.example.org", username: "u"),
                           Host(name: "Box", hostname: "box.example.org", username: "u")]
        wm.config.urlHandlers = [handler]
        return wm
    }

    func testAClickedCustomSchemeLinkInAWebTileOpensATerminalBesideIt() async throws {
        let wm = shell()
        let page = try XCTUnwrap(wm.open(.web, "https://example.com/"))
        let other = try XCTUnwrap(wm.open(.terminal))
        XCTAssertEqual(wm.desk.current.focus, other)

        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        defer { window.isHidden = true; previous?.makeKey() }
        let surfaces = TileSurfaces()
        let tile = BrowserTile(surfaces: surfaces, address: nil, preset: nil, tileID: page,
                               palette: Theme.current("builtin:tokyo-night"), focus: { wm.focusTile(page) },
                               newTile: { url in wm.focusTile(page); wm.openPageLink(url) },
                               urlHandlers: wm.config.urlHandlers ?? [], onURL: { _ in })
        let host = UIHostingController(rootView: tile.frame(width: 640, height: 480))
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.layoutIfNeeded()
        let web = try XCTUnwrap(surfaces.web)
        let coordinator = try XCTUnwrap(web.navigationDelegate as? BrowserTile.Coordinator)
        web.loadHTMLString("<html><body><a id=a href=\"myapp://open?id=1';id;'\">open</a></body></html>",
                           baseURL: URL(string: "https://example.com/"))
        for _ in 0..<100 where web.isLoading || web.url == nil { await wait(50) }

        // A page's script alone (no click or key from the user) starts nothing on a host.
        _ = try? await web.evaluateJavaScript("location.href = 'myapp://script-only'; 0")
        await wait(400)
        XCTAssertTrue(terminals(wm).isEmpty, "no command without a user gesture")
        XCTAssertEqual(web.url?.host, "example.com", "the page did not navigate")

        // The user's click: a new Terminal tile beside the page, focused, on the handler's host.
        coordinator.lastGesture = ProcessInfo.processInfo.systemUptime
        _ = try? await web.evaluateJavaScript("location.href = document.getElementById('a').href; 0")
        for _ in 0..<40 where terminals(wm).isEmpty { await wait(50) }
        let term = try XCTUnwrap(terminals(wm).first, "the link opened a Terminal tile")
        XCTAssertEqual(term.tuiCommand, #"/usr/local/bin/tool --open 'myapp://open?id=1'\'';id;'\'''"#,
                       "the URL is one quoted word")
        XCTAssertEqual(term.address, "u@box.example.org:22", "on the handler's host, not the first one")
        XCTAssertEqual(term.tuiTitle, "Tool")
        XCTAssertEqual(wm.desk.current.focus, term.id, "the new tile has the keys")
        XCTAssertTrue(siblings(wm.desk.current.root, page, term.id), "it split the page's tile")
        XCTAssertEqual(web.url?.host, "example.com", "the page itself did not navigate")

        // The same link twice in a row opens one tile; unconfigured and dangerous schemes open none.
        coordinator.lastGesture = ProcessInfo.processInfo.systemUptime
        _ = try? await web.evaluateJavaScript("location.href = document.getElementById('a').href; 0")
        for bad in ["other://x", "javascript:void(0)", "file:///etc/passwd", "data:text/html,x"] {
            coordinator.lastGesture = ProcessInfo.processInfo.systemUptime
            _ = try? await web.evaluateJavaScript("location.href = \(String(reflecting: bad)); 0")
        }
        await wait(400)
        XCTAssertEqual(terminals(wm).count, 1)
    }

    func testAStreamedAppsCustomSchemeLinkOpensATerminalBesideIt() async throws {
        let wm = shell()
        let request = RemoteDisplayRequest(name: "Files", command: "files", backend: .xpra)
        let remote = try XCTUnwrap(wm.open(.remoteDisplay, request.encode()))
        _ = try XCTUnwrap(wm.open(.terminal))

        let session = RemoteDisplaySession(tileID: remote, request: request)
        var surface = RemoteDisplayWebSurface(
            url: URL(string: "http://127.0.0.1:6080/")!, streamPort: 6080, backend: .xpra, syncClipboard: false,
            palette: Theme.current("builtin:tokyo-night"), session: session, focused: true, focus: {},
            openWebTile: { wm.openLink($0, beside: remote) }, onFailure: { _ in })
        surface.urlHandlers = wm.config.urlHandlers ?? []
        let coordinator = RemoteDisplayWebSurface.Coordinator(surface)
        let config = WKWebViewConfiguration()
        config.userContentController.add(coordinator, name: RemoteDisplayWebSurface.openURLHandler)
        defer { config.userContentController.removeScriptMessageHandler(forName: RemoteDisplayWebSurface.openURLHandler) }
        for source in [RemoteDisplayWebView.inputBridgeScript, URLHandlerPolicy.bridgeSchemesScript(surface.urlHandlers)] {
            config.userContentController.addUserScript(WKUserScript(source: source, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        }
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 400, height: 300), configuration: config)
        web.navigationDelegate = coordinator
        web.uiDelegate = coordinator
        web.loadHTMLString("<html><body>stream</body></html>", baseURL: URL(string: "http://127.0.0.1:6080/"))
        for _ in 0..<100 where web.isLoading || web.url == nil { await wait(50) }

        let xpra = "(u) => { const w = window.open(u, '_blank'); return !!(w && !w.closed && w.closed !== undefined); }"
        // The page cannot widen the list it was given.
        _ = try? await web.evaluateJavaScript("try { window.__opadURLSchemes = ['other']; } catch (_) {} 0")
        let opened = try await web.evaluateJavaScript("(\(xpra))('myapp://doc/1?q=$(id)')") as? Bool
        XCTAssertEqual(opened, true, "Xpra sees an open window, so it shows no fallback")
        for _ in 0..<40 where terminals(wm).isEmpty { await wait(50) }
        let term = try XCTUnwrap(terminals(wm).first, "the link opened a Terminal tile")
        XCTAssertEqual(term.tuiCommand, "/usr/local/bin/tool --open 'myapp://doc/1?q=$(id)'")
        XCTAssertEqual(term.address, "u@box.example.org:22")
        XCTAssertEqual(wm.desk.current.focus, term.id, "the new tile has the keys")
        XCTAssertTrue(siblings(wm.desk.current.root, remote, term.id), "it split the stream's tile")

        // Once per click; nothing for an unconfigured or dangerous scheme, from the bridge or posted straight to OPad.
        _ = try await web.evaluateJavaScript("(\(xpra))('myapp://doc/1?q=$(id)')")
        for bad in ["other://x", "javascript:alert(1)", "file:///etc/passwd", "data:text/html,x", "ftp://example.com/f", "about:blank"] {
            let result = try await web.evaluateJavaScript("(\(xpra))(\(String(reflecting: bad)))") as? Bool
            XCTAssertEqual(result, false, "\(bad): no window")
            _ = try await web.evaluateJavaScript("webkit.messageHandlers.opadOpenURL.postMessage(\(String(reflecting: bad))); 0")
        }
        _ = try await web.evaluateJavaScript("webkit.messageHandlers.opadOpenURL.postMessage('myapp://x\\n;id'); 0")
        await wait(400)
        XCTAssertEqual(terminals(wm).count, 1, "one tile; no control characters, other schemes or script URLs")
        XCTAssertTrue((wm.desk.current.root?.tiles.filter { $0.kind == .web } ?? []).isEmpty)

        // http(s) still opens a Web tile.
        _ = try await web.evaluateJavaScript("(\(xpra))('https://example.com/')")
        for _ in 0..<40 where (wm.desk.current.root?.tiles.filter { $0.kind == .web } ?? []).isEmpty { await wait(50) }
        XCTAssertEqual(wm.desk.current.root?.tiles.filter { $0.kind == .web }.first?.address, "https://example.com/")
    }

    func testAHandlerNamingAnUnknownHostRunsNowhere() throws {
        let wm = shell()
        let stray = URLHandlerSpec(scheme: "myapp", host: "Nowhere", command: "tool {url}", title: nil)
        XCTAssertNil(wm.openHandler(stray, url: "myapp://x"))
        XCTAssertTrue(wm.notice.contains("Nowhere"))
        XCTAssertTrue(terminals(wm).isEmpty)
        let fallback = URLHandlerSpec(scheme: "myapp", host: nil, command: "tool {url}", title: nil)
        let id = try XCTUnwrap(wm.openHandler(fallback, url: "myapp://x"))
        XCTAssertEqual(wm.desk.current.root?.tiles.first { $0.id == id }?.address, "u@other.example.org:22",
                       "no host named: the first host")
    }
}
