import UIKit
import WebKit
import XCTest
@testable import OPad

/// A secondary click in a web tile: the page's own `contextmenu` handler wins; otherwise Omarchy's popup menu shows the
/// actions for what was clicked, and Apple's menus stay away.
@MainActor final class WebContextMenuPresenterTests: XCTestCase {
    private final class Sink: NSObject, WKScriptMessageHandler {
        var hits: [WebContextMenu.Hit] = []
        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            if let hit = WebContextMenu.parse(message.body) { hits.append(hit) }
        }
    }

    private static let page = """
    <html><body>
    <a id=a href="https://example.com/next">next</a>
    <textarea id=t>hello world</textarea>
    <input id=p type=password value=secret>
    <div id=own style="width:50px;height:50px">own menu</div>
    <img id=pic src="data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==" width=20 height=20>
    <p id=plain>plain text</p>
    <script>document.getElementById('own').addEventListener('contextmenu', e => e.preventDefault());</script>
    </body></html>
    """

    private func loadedPage() async throws -> (TileWebView, Sink) {
        let config = WKWebViewConfiguration()
        let sink = Sink()
        config.userContentController.add(sink, contentWorld: WebConsole.world, name: WebContextMenu.handlerName)
        config.userContentController.addUserScript(WKUserScript(source: WebContextMenu.script, injectionTime: .atDocumentStart,
                                                                forMainFrameOnly: true, in: WebConsole.world))
        let web = TileWebView(frame: CGRect(x: 0, y: 0, width: 600, height: 400), configuration: config)
        web.loadHTMLString(Self.page, baseURL: URL(string: "https://example.com/"))
        let end = Date().addingTimeInterval(10)
        while web.isLoading || web.url == nil {
            if Date() > end { XCTFail("page did not load"); break }
            try await Task.sleep(for: .milliseconds(50))
        }
        return (web, sink)
    }

    /// Fires a `contextmenu` at `id` (the page's listeners run) and asks the hook what it would show.
    private func hit(_ id: String, in web: WKWebView) async throws -> WebContextMenu.Hit? {
        let js = """
        const el = document.getElementById(id);
        const e = new MouseEvent('contextmenu', { bubbles: true, cancelable: true, clientX: 20, clientY: 30 });
        el.dispatchEvent(e);
        return window.__opadContextHit(e);
        """
        let result = try await web.callAsyncJavaScript(js, arguments: ["id": id], in: nil, contentWorld: WebConsole.world)
        return result.flatMap { WebContextMenu.parse($0) }
    }

    func testThePageHitTestFindsLinksFieldsAndRespectsThePagesOwnMenu() async throws {
        let (web, sink) = try await loadedPage()
        let link = try await hit("a", in: web)
        XCTAssertEqual(link?.link, "https://example.com/next")
        XCTAssertEqual(link?.editable, false)
        let field = try await hit("t", in: web)
        XCTAssertEqual(field?.editable, true)
        XCTAssertNil(field?.link)
        let password = try await hit("p", in: web)
        XCTAssertEqual(password?.secret, true)
        let own = try await hit("own", in: web)
        XCTAssertNil(own, "the page called preventDefault(): its own menu, never OPad's")
        let pic = try await hit("pic", in: web)
        XCTAssertTrue(pic?.image?.hasPrefix("data:image/png;base64,") == true)
        let plain = try await hit("plain", in: web)
        XCTAssertNotNil(plain)
        XCTAssertEqual(plain?.editable, false)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertTrue(sink.hits.isEmpty, "a synthetic contextmenu from the page never opens the menu")
    }

    func testTheMenuShowsTheClickedThingsActionsAndRunsThem() async throws {
        let (web, _) = try await loadedPage()
        let container = UIView(frame: CGRect(x: 0, y: 0, width: 600, height: 400))
        container.addSubview(web)
        let presenter = WebContextMenuPresenter()
        var opened: URL?
        presenter.openInNewTile = { opened = $0 }
        let theme = Theme.current("builtin:tokyo-night")

        let linkHit = try await hit("a", in: web)
        let link = try XCTUnwrap(linkHit)
        presenter.show(link, in: web, over: container, theme: theme)
        XCTAssertTrue(presenter.isShowing)
        XCTAssertEqual(presenter.rows.map(\.title), ["Open Link", "Open in New Tile", "Copy Link"])
        XCTAssertEqual(presenter.host?.superview, container)
        presenter.rows[1].action()
        XCTAssertEqual(opened?.absoluteString, "https://example.com/next")
        presenter.perform(.copyLink, hit: link, in: web)
        XCTAssertEqual(AppPasteboard.board.string, "https://example.com/next")
        presenter.dismiss()
        XCTAssertFalse(presenter.isShowing)
        XCTAssertNil(container.subviews.first { $0.accessibilityIdentifier == "web-context-menu" })

        // Paste into the clicked field goes through the page's own editing (its input events fire).
        let fieldHit = try await hit("t", in: web)
        let field = try XCTUnwrap(fieldHit)
        AppPasteboard.board.string = "pasted"
        presenter.perform(.selectAll, hit: field, in: web)
        presenter.perform(.paste, hit: field, in: web)
        var value = ""
        let end = Date().addingTimeInterval(4)
        while value != "pasted", Date() < end {
            try await Task.sleep(for: .milliseconds(50))
            value = (try? await web.evaluateJavaScript("document.getElementById('t').value") as? String) ?? ""
        }
        XCTAssertEqual(value, "pasted")

        presenter.show(WebContextMenu.Hit(), in: web, over: container, theme: theme)
        XCTAssertEqual(presenter.rows.map(\.title), ["Reload", "Copy Page URL"])
        presenter.dismiss()
    }

    func testAppleMenusStayAwayFromASecondaryClickButNotFromKeys() throws {
        let web = TileWebView(frame: .zero, configuration: WKWebViewConfiguration())
        let copy = #selector(UIResponderStandardEditActions.copy(_:))
        web.secondaryPressAt = ProcessInfo.processInfo.systemUptime
        XCTAssertFalse(web.canPerformAction(copy, withSender: nil), "the edit menu after a right-click offers nothing")
        let command = UIKeyCommand(input: "c", modifierFlags: .command, action: copy)
        XCTAssertFalse(WebContextMenu.quietsEditMenu(secondaryAt: web.secondaryPressAt, now: ProcessInfo.processInfo.systemUptime,
                                                     fromCommand: (command as Any) is UICommand), "Cmd+C still copies")
        XCTAssertTrue(BrowserTile.Coordinator.instancesRespond(
            to: #selector(WKUIDelegate.webView(_:contextMenuConfigurationForElement:completionHandler:))),
                      "the tile answers WebKit's context menu (with none)")
    }
}
