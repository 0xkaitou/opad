import XCTest

final class BrowserLinkPolicyTests: XCTestCase {
    let origin = URL(string:"https://example.org/page")!
    func decision(_ next: String, newWindow: Bool = false, main: Bool = true, link: Bool = true, cmd: Bool = false) -> BrowserLinkPolicy {
        BrowserLinkPolicy.decide(url:URL(string:next),current:origin,newWindow:newWindow,mainFrame:main,userLink:link,commandClick:cmd)
    }
    func testSameOriginAndSubframeStayInsideWebView() {
        XCTAssertEqual(decision("https://EXAMPLE.org/next"),.allow)
        XCTAssertEqual(decision("https://example.net/embed",main:false),.allow)
        XCTAssertEqual(decision("https://example.net/redirect",link:false),.allow)
    }
    func testSrcdocAndBlobSubframesRenderButMainFrameDataStaysBlocked() {
        XCTAssertEqual(decision("about:srcdoc", main: false, link: false), .allow)
        XCTAssertEqual(decision("blob:https://example.org/1234", main: false, link: false), .allow)
        XCTAssertEqual(decision("data:text/html,hi", main: true, link: false), .cancel)
        XCTAssertEqual(decision("about:srcdoc", main: true, link: false), .cancel)
        XCTAssertEqual(decision("blob:https://example.org/1234", main: true, link: false), .cancel)
    }
    func testExternalAndRequestedWindowsGetTheirOwnTile() {
        XCTAssertEqual(decision("https://example.net/page"),.openTile)
        XCTAssertEqual(decision("https://example.org/other",newWindow:true),.openTile)
        XCTAssertEqual(decision("https://example.org/other",cmd:true),.openTile)
    }
    func testOnlyWebLinksAndInternalStartPageAreAllowed() {
        for url in ["mailto:user@example.org","file:///example","custom://link","about:config","https:invalid"] {
            XCTAssertEqual(decision(url,newWindow:true),.cancel)
        }
        XCTAssertEqual(decision("about:blank"),.allow)
    }
    func testOAuthAndSignInNavigationsStayInPlace() {
        let youtube = URL(string: "https://www.youtube.com/watch?v=dQw4w9WgXcQ")!
        let googleAuth = URL(string: "https://accounts.google.com/ServiceLogin?continue=https%3A%2F%2Fwww.youtube.com%2F")!
        // Clicking "Sign in" on YouTube -> accounts.google.com stays in the same tile.
        XCTAssertEqual(
            BrowserLinkPolicy.decide(url: googleAuth, current: youtube, newWindow: false, mainFrame: true, userLink: true, commandClick: false),
            .allow
        )
        // Returning from accounts.google.com back to youtube.com stays in the same tile.
        XCTAssertEqual(
            BrowserLinkPolicy.decide(url: youtube, current: googleAuth, newWindow: false, mainFrame: true, userLink: true, commandClick: false),
            .allow
        )
        // Cross-host OAuth providers stay in-place on click.
        for auth in [
            "https://appleid.apple.com/auth/authorize?client_id=test",
            "https://github.com/login/oauth/authorize?client_id=test",
            "https://login.microsoftonline.com/common/oauth2/v2.0/authorize",
            "https://auth.openai.com/authorize?response_type=code",
            "https://x.com/i/flow/login",
        ] {
            XCTAssertEqual(decision(auth), .allow, "Expected in-place auth navigation for \(auth)")
            // target="_blank" to an auth provider proceeds to createWebViewWith so window.opener stays intact.
            XCTAssertEqual(decision(auth, newWindow: true), .allow, "Expected popup handoff for \(auth)")
        }
        // Explicit Cmd+Click still opens a new OPad tile even for OAuth links.
        XCTAssertEqual(
            BrowserLinkPolicy.decide(url: googleAuth, current: youtube, newWindow: false, mainFrame: true, userLink: true, commandClick: true),
            .openTile
        )
        XCTAssertEqual(
            BrowserLinkPolicy.decide(url: googleAuth, current: youtube, newWindow: true, mainFrame: true, userLink: true, commandClick: true),
            .openTile
        )
    }
    func testPopupDecisionDetectsScriptedAndOAuthPopups() {
        XCTAssertTrue(BrowserLinkPolicy.shouldOpenPopup(url: nil, hasWindowFeatures: false))
        XCTAssertTrue(BrowserLinkPolicy.shouldOpenPopup(url: URL(string: "about:blank"), hasWindowFeatures: false))
        XCTAssertTrue(BrowserLinkPolicy.shouldOpenPopup(url: URL(string: "https://example.org/dialog"), hasWindowFeatures: true))
        XCTAssertTrue(BrowserLinkPolicy.shouldOpenPopup(url: URL(string: "https://accounts.google.com/o/oauth2/v2/auth"), hasWindowFeatures: false))
        XCTAssertTrue(BrowserLinkPolicy.shouldOpenPopup(url: URL(string: "https://github.com/login"), hasWindowFeatures: false))
        XCTAssertTrue(BrowserLinkPolicy.shouldOpenPopup(url: URL(string: "https://auth.example.org/start"), hasWindowFeatures: false))
        // Ordinary unsized links open as normal OPad tiles, not popups.
        XCTAssertFalse(BrowserLinkPolicy.shouldOpenPopup(url: URL(string: "https://example.org/other"), hasWindowFeatures: false))
        XCTAssertFalse(BrowserLinkPolicy.shouldOpenPopup(url: URL(string: "mailto:user@example.org"), hasWindowFeatures: true))
    }
}
