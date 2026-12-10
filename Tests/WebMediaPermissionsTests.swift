import XCTest

final class WebMediaPermissionsTests: XCTestCase {
    private func store(_ suite: String = UUID().uuidString) -> (WebMediaPermissionStore, UserDefaults, String) {
        let d = UserDefaults(suiteName: suite)!
        return (WebMediaPermissionStore(defaults: d, key: "k"), d, suite)
    }
    func testOriginNormalization() {
        XCTAssertEqual(WebMediaPermissionStore.originKey(scheme: "HTTPS", host: "Example.COM", port: 443), "https://example.com")
        XCTAssertEqual(WebMediaPermissionStore.originKey(scheme: "http", host: "a.b", port: 80), "http://a.b")
        XCTAssertEqual(WebMediaPermissionStore.originKey(scheme: "https", host: "a.b", port: 8443), "https://a.b:8443")
        XCTAssertEqual(WebMediaPermissionStore.originKey(scheme: "https", host: "a.b", port: 0), "https://a.b")
        XCTAssertNil(WebMediaPermissionStore.originKey(scheme: "about", host: "", port: nil))
        XCTAssertEqual(WebMediaPermissionStore.displayHost("https://a.b:8443"), "a.b:8443")
    }
    func testKindMatching() {
        let (s, _, _) = store()
        let o = "https://x.com"
        XCTAssertNil(s.decision(origin: o, kind: .microphone))
        s.setDecision(origin: o, kind: .microphoneAndCamera, decision: .allow)
        XCTAssertEqual(s.decision(origin: o, kind: .microphone), .allow)
        XCTAssertEqual(s.decision(origin: o, kind: .camera), .allow)
        let (t, _, _) = store()
        t.setDecision(origin: o, kind: .microphone, decision: .allow)
        XCTAssertNil(t.decision(origin: o, kind: .microphoneAndCamera))
        XCTAssertNil(t.decision(origin: o, kind: .camera))
        t.setDecision(origin: o, kind: .camera, decision: .allow)
        XCTAssertEqual(t.decision(origin: o, kind: .microphoneAndCamera), .allow)
        t.setDecision(origin: o, kind: .camera, decision: .deny)
        XCTAssertEqual(t.decision(origin: o, kind: .microphoneAndCamera), .deny)
    }
    func testPersistsAcrossInstancesRevokeAndClear() {
        let (s, d, _) = store()
        s.setDecision(origin: "https://a.com", kind: .microphone, decision: .allow)
        s.setDecision(origin: "https://b.com", kind: .microphone, decision: .deny)
        let again = WebMediaPermissionStore(defaults: d, key: "k")
        XCTAssertEqual(again.decision(origin: "https://a.com", kind: .microphone), .allow)
        XCTAssertEqual(again.decision(origin: "https://b.com", kind: .microphone), .deny)
        XCTAssertEqual(again.grantedOrigins(), ["https://a.com", "https://b.com"])
        again.revoke(origin: "https://a.com")
        XCTAssertNil(WebMediaPermissionStore(defaults: d, key: "k").decision(origin: "https://a.com", kind: .microphone))
        again.clearAll()
        XCTAssertTrue(WebMediaPermissionStore(defaults: d, key: "k").grantedOrigins().isEmpty)
    }
    func testResolverRemembersWithoutAsking() {
        let (s, _, _) = store()
        let r = WebMediaRequestResolver(store: s)
        var asked = 0, replies: [Bool] = []
        r.resolve(origin: "https://x.com", kind: .microphone, ask: { done in asked += 1; done(.always) }, reply: { replies.append($0) })
        r.resolve(origin: "https://x.com", kind: .microphone, ask: { _ in asked += 1 }, reply: { replies.append($0) })
        XCTAssertEqual(asked, 1)
        XCTAssertEqual(replies, [true, true])
    }
    func testResolverOnceDenyAndExactlyOnce() {
        let (s, _, _) = store()
        let r = WebMediaRequestResolver(store: s)
        var replies: [Bool] = []
        r.resolve(origin: "https://x.com", kind: .microphone, ask: { done in done(.once); done(.deny) }, reply: { replies.append($0) })
        XCTAssertEqual(replies, [true])
        XCTAssertNil(s.decision(origin: "https://x.com", kind: .microphone))
        r.resolve(origin: "https://x.com", kind: .camera, ask: { done in done(.deny) }, reply: { replies.append($0) })
        XCTAssertEqual(replies, [true, false])
        // asker dropped without answering -> deny, once
        r.resolve(origin: "https://x.com", kind: .camera, ask: { _ in }, reply: { replies.append($0) })
        XCTAssertEqual(replies, [true, false, false])
        r.resolve(origin: nil, kind: .camera, ask: { _ in XCTFail() }, reply: { replies.append($0) })
        XCTAssertEqual(replies.count, 4)
    }
}
