import XCTest
import WebKit
@testable import OPad

@MainActor final class WebWorldIsolationTests: XCTestCase {
    /// Google probes `window.webkit.messageHandlers`; handlers kept in an isolated world must stay invisible to page JS
    /// while still receiving messages from scripts in that same world.
    func testIsolatedWorldHidesHandlersFromPage() {
        final class Sink: NSObject, WKScriptMessageHandler {
            var got: [String] = []
            func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) { got.append(String(describing: m.body)) }
        }
        let sink = Sink()
        let config = WKWebViewConfiguration()
        config.userContentController.add(sink, contentWorld: WebConsole.world, name: "opadConsole")
        config.userContentController.addUserScript(WKUserScript(
            source: WebConsole.relayScript(token: "tok"), injectionTime: .atDocumentStart, forMainFrameOnly: true, in: WebConsole.world))
        config.userContentController.addUserScript(WKUserScript(
            source: WebConsole.script(token: "tok"), injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .page))
        let web = WKWebView(frame: .init(x: 0, y: 0, width: 200, height: 200), configuration: config)
        let loaded = expectation(description: "loaded")
        final class Nav: NSObject, WKNavigationDelegate {
            let done: () -> Void
            init(_ d: @escaping () -> Void) { done = d }
            func webView(_ w: WKWebView, didFinish n: WKNavigation!) { done() }
        }
        let nav = Nav { loaded.fulfill() }
        web.navigationDelegate = nav
        web.loadHTMLString("<script>console.log('hello-relay')</script>", baseURL: URL(string: "https://example.test/"))
        wait(for: [loaded], timeout: 10)
        let probed = expectation(description: "probed")
        var result = ""
        web.evaluateJavaScript("typeof window.webkit + '|' + String(!!(window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.opadConsole))") { v, _ in
            result = v as? String ?? ""; probed.fulfill()
        }
        wait(for: [probed], timeout: 5)
        XCTAssertEqual(result, "undefined|false", "page world must not see OPad handlers")
        let relayed = expectation(description: "relayed")
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { relayed.fulfill() }
        wait(for: [relayed], timeout: 3)
        XCTAssertTrue(sink.got.contains { $0.contains("hello-relay") }, "isolated relay must still deliver console output: \(sink.got)")
    }
}
