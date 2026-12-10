import XCTest

final class WebNotificationPermissionTests: XCTestCase {
    private func store() -> WebNotificationPermissionStore {
        let suite = "web-notify-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        return WebNotificationPermissionStore(defaults: defaults)
    }

    private func verdict(_ op: WebNotificationMessage.Op, main: Bool = true, origin: String? = "https://chat.example.com",
                         _ stored: WebMediaDecision?) -> WebNotificationPolicy.Verdict {
        WebNotificationPolicy.verdict(for: op, isMainFrame: main, origin: origin, stored: stored)
    }

    func testASubframeNeverNotifiesOrAsks() {
        for op in [WebNotificationMessage.Op.show, .close, .request, .permission] {
            for stored in [WebMediaDecision.allow, .deny, nil] {
                XCTAssertEqual(verdict(op, main: false, stored), .drop, "\(op) \(String(describing: stored))")
            }
        }
        XCTAssertEqual(verdict(.show, origin: nil, .allow), .drop, "an origin with no host never notifies")
    }

    func testASiteWithNoChoiceIsAskedNeverGrantedSilently() {
        XCTAssertEqual(verdict(.show, nil), .ask)
        XCTAssertEqual(verdict(.request, nil), .ask)
        XCTAssertEqual(verdict(.permission, nil), .deliver, "reading the permission only answers it")
        XCTAssertEqual(WebNotificationPolicy.pageState(nil), "default")
    }

    func testAllowedAndBlockedSitesAreAnsweredAtOnce() {
        XCTAssertEqual(verdict(.show, .allow), .deliver)
        XCTAssertEqual(verdict(.request, .allow), .deliver)
        XCTAssertEqual(verdict(.close, .allow), .deliver)
        XCTAssertEqual(verdict(.show, .deny), .drop)
        XCTAssertEqual(verdict(.request, .deny), .drop)
        XCTAssertEqual(verdict(.close, nil), .drop)
        XCTAssertEqual(WebNotificationPolicy.pageState(.allow), "granted")
        XCTAssertEqual(WebNotificationPolicy.pageState(.deny), "denied")
    }

    func testChoicesAreRememberedPerOrigin() {
        let suite = "web-notify-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = WebNotificationPermissionStore(defaults: defaults)
        first.setDecision(origin: "https://chat.example.com", decision: .allow)
        first.setDecision(origin: "https://ads.example.net", decision: .deny)
        let relaunched = WebNotificationPermissionStore(defaults: defaults)
        XCTAssertEqual(relaunched.decision(origin: "https://chat.example.com"), .allow)
        XCTAssertEqual(relaunched.decision(origin: "https://ads.example.net"), .deny)
        XCTAssertNil(relaunched.decision(origin: "https://chat.example.com:8443"), "another port is another origin")
        XCTAssertEqual(relaunched.origins(), ["https://ads.example.net", "https://chat.example.com"])
        relaunched.clearAll()
        XCTAssertNil(WebNotificationPermissionStore(defaults: defaults).decision(origin: "https://chat.example.com"))
        XCTAssertTrue(store().origins().isEmpty)
    }

    func testTheShimAsksForPermissionAndNeverClaimsItUpFront() {
        XCTAssertEqual(WebNotificationMessage.parse(["op": "permission"])?.op, .permission)
        XCTAssertEqual(WebNotificationMessage.parse(["op": "request"])?.op, .request)
        let shim = WebNotificationMessage.shimScript
        XCTAssertTrue(shim.contains("const initial = {};"))
        XCTAssertTrue(shim.contains("? seeded : 'default';"))
        XCTAssertFalse(shim.contains("permission() { return 'granted'; }"), "no silent grant")
        XCTAssertFalse(shim.contains("callback('granted')"))
    }

    func testInitialPageStatesPreSeedStoredOriginsOnly() {
        let s = store()
        XCTAssertTrue(s.initialPageStates().isEmpty)
        s.setDecision(origin: "https://chat.example.com", decision: .allow)
        s.setDecision(origin: "https://ads.example.net", decision: .deny)
        let states = s.initialPageStates()
        XCTAssertEqual(states, [
            "https://chat.example.com": "granted",
            "https://ads.example.net": "denied"
        ])
        let seeded = WebNotificationMessage.shimScript(initialPermissions: states)
        XCTAssertTrue(seeded.contains("chat.example.com"))
        XCTAssertTrue(seeded.contains("granted"))
        XCTAssertTrue(seeded.contains("denied"))
        XCTAssertTrue(seeded.contains("? seeded : 'default';"))
        XCTAssertFalse(seeded.contains("permission() { return 'granted'; }"))
    }

    func testPullSkipsAnAppAlreadyListedUnderAnotherSpelling() {
        let apps = [WebPreset(name: "Chat", url: "https://Chat.Example.com/"), WebPreset(name: "Mail", url: "https://mail.example.com/inbox")]
        func entry(_ name: String, _ url: String) -> WebAppDesktopEntry { WebAppDesktopEntry(name: name, url: url) }
        XCTAssertTrue(WebAppDesktopEntry.alreadyListed(entry("Chat Web", "https://chat.example.com"), in: apps))
        XCTAssertTrue(WebAppDesktopEntry.alreadyListed(entry("Mail 2", "https://mail.example.com:443/inbox/#all"), in: apps))
        XCTAssertTrue(WebAppDesktopEntry.alreadyListed(entry("Chat", "https://other.example.com"), in: apps), "same name")
        XCTAssertFalse(WebAppDesktopEntry.alreadyListed(entry("Docs", "https://docs.example.com"), in: apps))
        XCTAssertFalse(WebAppDesktopEntry.alreadyListed(entry("Chat Beta", "https://chat.example.com/beta"), in: apps))
    }
}
