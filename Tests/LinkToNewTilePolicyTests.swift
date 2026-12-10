import XCTest
import Foundation

/// A shared link opens in a new tile: from a streamed app only plain http(s) is accepted, and a configured web app
/// sends a clicked link to another origin (host or port) to a new tile while sign-in redirects and its own pages stay.
final class LinkToNewTilePolicyTests: XCTestCase {
    func testAStreamedAppsLinkIsOnlyHTTPOrHTTPSWithAHost() {
        for good in ["https://example.com/a?b=c#d", "http://example.org", "HTTPS://Example.com/x", " https://example.com/ "] {
            XCTAssertNotNil(RemoteDisplayURLPolicy.externalLink(good), good)
        }
        for bad: Any? in ["javascript:alert(1)", "JavaScript:alert(1)", "file:///etc/passwd", "data:text/html,<b>x</b>",
                          "ftp://example.com/f", "about:blank", "blob:https://example.com/1", "https:no-host", "https://",
                          "http://exa mple.com", "https://example.com/\u{0}x", "", nil, 42, ["url": "https://example.com"],
                          "https://example.com/" + String(repeating: "a", count: RemoteDisplayURLPolicy.externalLinkLimit)] {
            XCTAssertNil(RemoteDisplayURLPolicy.externalLink(bad), String(describing: bad))
        }
    }

    func testANewWindowFromTheStreamBecomesAWebTileOnlyForHTTP() {
        XCTAssertEqual(RemoteDisplayURLPolicy.decideNavigation(url: URL(string: "https://example.com"), streamPort: 6080,
                                                               isMainFrame: true, isNewWindow: true), .openWebTile)
        for bad in ["file:///etc/passwd", "javascript:alert(1)", "data:text/html,x"] {
            XCTAssertEqual(RemoteDisplayURLPolicy.decideNavigation(url: URL(string: bad), streamPort: 6080,
                                                                   isMainFrame: true, isNewWindow: true), .cancel, bad)
        }
    }

    private let app = URL(string: "https://app.example.com/inbox")!
    private func decide(_ next: String, current: URL? = nil, link: Bool = true, newWindow: Bool = false,
                        appTile: Bool = true, home: String? = "app.example.com") -> BrowserLinkPolicy {
        BrowserLinkPolicy.decide(url: URL(string: next), current: current ?? app, newWindow: newWindow, mainFrame: true,
                                 userLink: link, commandClick: false, appTile: appTile, home: BrowserLinkPolicy.home(home))
    }

    func testAWebAppsLinkToAnotherOriginOpensANewTile() {
        XCTAssertEqual(decide("https://news.example.net/story"), .openTile, "another host")
        XCTAssertEqual(decide("https://app.example.com:8443/x"), .openTile, "same host, another port")
        XCTAssertEqual(decide("https://example.org/", newWindow: true), .openTile, "target=_blank")
        XCTAssertEqual(decide("https://app.example.com/other", newWindow: true), .openTile, "target=_blank, same origin")
        XCTAssertEqual(decide("https://news.example.net/story", appTile: false), .allow, "a plain browser tile navigates")
    }

    func testSameOriginAndNonClickNavigationsStayInPlace() {
        XCTAssertEqual(decide("https://APP.example.com:443/thread/1"), .allow, "same origin, explicit default port")
        XCTAssertEqual(decide("https://news.example.net/story", link: false), .allow, "a redirect or form post")
        XCTAssertEqual(decide("https://accounts.example.net/login"), .allow, "a sign-in link")
        let sso = URL(string: "https://sso.example.net/start")!
        XCTAssertEqual(decide("https://app.example.com/callback?code=1", current: sso), .allow, "back from SSO")
        let cdn = URL(string: "https://files.example-cdn.com/view")!
        XCTAssertEqual(decide("https://app.example.com/inbox", current: cdn), .allow, "back to the app's own home")
        XCTAssertEqual(decide("https://news.example.net/story", current: cdn), .openTile)
    }

    func testTheConfiguredHomeAcceptsABareHostOrAFullURL() {
        XCTAssertEqual(BrowserLinkPolicy.home("app.example.com")?.host, "app.example.com")
        XCTAssertEqual(BrowserLinkPolicy.home("http://127.0.0.1:3000/x")?.port, 3000)
        XCTAssertNil(BrowserLinkPolicy.home(""))
        XCTAssertNil(BrowserLinkPolicy.home(nil))
        XCTAssertTrue(BrowserLinkPolicy.sameOrigin(URL(string: "http://h.example.com/a")!, URL(string: "http://h.example.com:80/b")))
        XCTAssertFalse(BrowserLinkPolicy.sameOrigin(URL(string: "http://h.example.com:3000/")!, URL(string: "http://h.example.com/")))
    }
}
