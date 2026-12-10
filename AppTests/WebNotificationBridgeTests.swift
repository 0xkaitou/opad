import WebKit
import XCTest
@testable import OPad

/// A page's notifications: only its main frame may notify, a new site is asked to Allow or Block first, and the choice
/// is remembered per origin. Also the browser's safety settings and Clear Website Data.
@MainActor final class WebNotificationBridgeTests: XCTestCase {
    private var defaultsSuite = ""

    private func makeStore() -> WebNotificationPermissionStore {
        defaultsSuite = "web-notify-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: defaultsSuite)!
        addTeardownBlock { [suite = defaultsSuite] in UserDefaults().removePersistentDomain(forName: suite) }
        return WebNotificationPermissionStore(defaults: defaults)
    }

    private func until(_ what: String, timeout: TimeInterval = 6, _ condition: () -> Bool) async {
        let end = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > end { XCTFail("timed out waiting for \(what)"); return }
            try? await Task.sleep(for: .milliseconds(30))
        }
    }

    func testTheBridgeAsksOncePerSiteAndRemembers() {
        let store = makeStore()
        let prompter = WebNotificationPrompter()
        var asked: [String] = []
        var answer: ((WebMediaDecision?) -> Void)?
        prompter.present = { origin, done in asked.append(origin); answer = done }
        var shown: [String] = []
        let bridge = WebNotificationBridge(store: store, prompter: prompter) { message, _ in shown.append(message.title) }
        let origin = "https://chat.example.com"
        var replies: [String] = []
        let show = WebNotificationMessage(op: .show, title: "Hi")
        bridge.handle(show, isMainFrame: true, origin: origin, host: "chat.example.com") { replies.append($0) }
        bridge.handle(WebNotificationMessage(op: .show, title: "Again"), isMainFrame: true, origin: origin, host: nil) { replies.append($0) }
        XCTAssertEqual(asked, [origin], "one prompt per site at a time")
        XCTAssertTrue(shown.isEmpty, "nothing shows before the user answers")
        answer?(.allow)
        XCTAssertEqual(shown, ["Hi", "Again"])
        XCTAssertEqual(replies, ["granted", "granted"])
        XCTAssertEqual(store.decision(origin: origin), .allow)
        bridge.handle(WebNotificationMessage(op: .show, title: "Third"), isMainFrame: true, origin: origin, host: nil) { replies.append($0) }
        XCTAssertEqual(asked.count, 1, "remembered: no second prompt")
        XCTAssertEqual(shown.last, "Third")

        let blocked = "https://spam.example.net"
        bridge.handle(WebNotificationMessage(op: .request, title: ""), isMainFrame: true, origin: blocked, host: nil) { replies.append($0) }
        answer?(.deny)
        XCTAssertEqual(replies.last, "denied")
        bridge.handle(WebNotificationMessage(op: .show, title: "Buy"), isMainFrame: true, origin: blocked, host: nil) { replies.append($0) }
        XCTAssertFalse(shown.contains("Buy"))
        XCTAssertEqual(asked.count, 2)

        bridge.handle(WebNotificationMessage(op: .show, title: "From a frame"), isMainFrame: false, origin: origin, host: nil) { replies.append($0) }
        XCTAssertFalse(shown.contains("From a frame"), "a frame inside the page never notifies, even on an allowed site")
        XCTAssertEqual(replies.last, "denied")
    }

    func testAPageAndItsFramesThroughTheRealShim() async throws {
        let store = makeStore()
        let prompter = WebNotificationPrompter()
        var asked = 0
        prompter.present = { _, done in asked += 1; done(.allow) }
        var shown: [String] = []
        let bridge = WebNotificationBridge(store: store, prompter: prompter) { message, _ in shown.append(message.title) }
        let config = WKWebViewConfiguration()
        config.userContentController.addScriptMessageHandler(bridge, contentWorld: .page, name: WebNotificationMessage.handlerName)
        config.userContentController.addUserScript(WKUserScript(source: WebNotificationMessage.shimScript, injectionTime: .atDocumentStart,
                                                                forMainFrameOnly: false, in: .page))
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 400, height: 300), configuration: config)
        let frame = "<script>setTimeout(() => { new Notification('from frame'); "
            + "window.webkit.messageHandlers.opadNotify.postMessage({op:'show', title:'forged'}); }, 300);</script>"
        web.loadHTMLString("<html><body><p id=s></p><iframe srcdoc=\"\(frame)\"></iframe></body></html>",
                           baseURL: URL(string: "https://chat.example.com/"))
        await until("loaded") { !web.isLoading && web.url != nil }
        let before = try await web.evaluateJavaScript("Notification.permission") as? String
        XCTAssertEqual(before, "default", "a new site is not granted up front")
        let granted = try await web.callAsyncJavaScript("return await Notification.requestPermission();", contentWorld: .page) as? String
        XCTAssertEqual(granted, "granted")
        XCTAssertEqual(asked, 1)
        _ = try await web.evaluateJavaScript("new Notification('from page'); 0")
        await until("the page's notification") { shown.contains("from page") }
        try await Task.sleep(for: .milliseconds(700))
        XCTAssertEqual(shown, ["from page"], "the frame's notifications, shim or forged, never show")
    }

    func testPreSeededOriginSeesGrantedSynchronouslyAndDeliversFullBody() async throws {
        let store = makeStore()
        store.setDecision(origin: "https://messages.example.com", decision: .allow)
        let prompter = WebNotificationPrompter()
        var received: [WebNotificationMessage] = []
        let bridge = WebNotificationBridge(store: store, prompter: prompter) { message, _ in received.append(message) }
        let config = WKWebViewConfiguration()
        config.userContentController.addScriptMessageHandler(bridge, contentWorld: .page, name: WebNotificationMessage.handlerName)
        let script = WebNotificationMessage.shimScript(initialPermissions: store.initialPageStates())
        config.userContentController.addUserScript(WKUserScript(source: script, injectionTime: .atDocumentStart,
                                                                forMainFrameOnly: true, in: .page))
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 400, height: 300), configuration: config)
        let html = """
        <html><body><script>
        window.__syncPerm = Notification.permission;
        if (window.__syncPerm === 'granted') { new Notification('Sam', { body: 'On my way, code 482913' }); }
        </script></body></html>
        """
        web.loadHTMLString(html, baseURL: URL(string: "https://messages.example.com/"))
        await until("loaded") { !web.isLoading && web.url != nil }
        let syncPerm = try await web.evaluateJavaScript("window.__syncPerm") as? String
        XCTAssertEqual(syncPerm, "granted", "already-allowed origin must see granted synchronously on initial script tick")
        await until("notification delivered") { !received.isEmpty }
        XCTAssertEqual(received.first?.title, "Sam")
        XCTAssertEqual(received.first?.body, "On my way, code 482913")
    }

    func testTheBrowserWarnsOfFraudAndUpgradesKnownHosts() {
        let config = WKWebViewConfiguration()
        config.preferences.isFraudulentWebsiteWarningEnabled = false
        config.upgradeKnownHostsToHTTPS = false
        BrowserTile.applySafety(to: config)
        XCTAssertTrue(config.preferences.isFraudulentWebsiteWarningEnabled)
        XCTAssertTrue(config.upgradeKnownHostsToHTTPS)
    }

    func testClearWebsiteDataEmptiesTheStore() async throws {
        let store = WKWebsiteDataStore.nonPersistent()
        let cookie = try XCTUnwrap(HTTPCookie(properties: [.domain: "chat.example.com", .path: "/", .name: "session",
                                                            .value: "1", .secure: "TRUE"]))
        await store.httpCookieStore.setCookie(cookie)
        let before = await store.httpCookieStore.allCookies()
        XCTAssertEqual(before.count, 1)
        await WebsiteDataCleaner.clear(store)
        let after = await store.httpCookieStore.allCookies()
        XCTAssertTrue(after.isEmpty)
        let records = await store.dataRecords(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes())
        XCTAssertTrue(records.isEmpty)
    }
}
