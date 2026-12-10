import XCTest
import WebKit
@testable import OPad

/// Shields in real WebKit: converted shards compile in `WKContentRuleListStore`, the rule-list delegate reports real
/// blocked loads (the address-bar counter), YouTube's player JSON loses its ads, and site toggles detach the lists.
@MainActor final class ShieldsIntegrationTests: XCTestCase {
    private final class Nav: NSObject, WKNavigationDelegate {
        var finished: (() -> Void)?
        var blocked: [String] = []
        func webView(_ w: WKWebView, didFinish n: WKNavigation!) { finished?() }
        @objc(_webView:contentRuleListWithIdentifier:performedAction:forURL:)
        func ruleAction(_ web: WKWebView, identifier: String, performedAction action: NSObject, forURL url: URL) {
            if action.responds(to: NSSelectorFromString("blockedLoad")), (action.value(forKey: "blockedLoad") as? Bool) == true {
                blocked.append(url.host ?? "")
            }
        }
    }

    private func compile(_ id: String, _ json: String) async throws -> WKContentRuleList {
        let store = try XCTUnwrap(WKContentRuleListStore.default())
        let list = try await store.compileContentRuleList(forIdentifier: id, encodedContentRuleList: json)
        return try XCTUnwrap(list)
    }

    private func load(_ web: WKWebView, _ nav: Nav, html: String, base: String) async {
        let done = expectation(description: "loaded \(base)")
        nav.finished = { done.fulfill() }
        web.loadHTMLString(html, baseURL: URL(string: base))
        await fulfillment(of: [done], timeout: 15)
    }

    private func eval(_ web: WKWebView, _ script: String, world: WKContentWorld = .page) async throws -> Any? {
        try await web.callAsyncJavaScript(script, contentWorld: world)
    }

    func testConvertedShardsAndBaselineCompileInTheRealStore() async throws {
        let list = """
        ||ads.example^
        ||tracker.example^$script,third-party
        /banner/*$image,domain=news.example
        @@||cdn.example^$script
        ##.ad-banner
        news.example##.sponsor-rail
        example.com#@#.ad-banner
        """
        let result = AdblockListParser.convert([list])
        let shards = AdblockListParser.shards(result)
        XCTAssertEqual(shards.first?.last?.action.type, "ignore-previous-rules")
        for (index, shard) in shards.enumerated() {
            _ = try await compile("opad-test-shard-\(index)", AdblockListParser.encode(shard))
        }
        _ = try await compile("opad-test-baseline", ContentBlockerRules.encodedRules())
        let invalid = await SelectorValidator.invalid([".ok", "div:has-text(x)", "a[href^=\"/ad\"]", "##bad"])
        XCTAssertEqual(invalid, ["div:has-text(x)", "##bad"])
    }

    func testBlockedLoadsReachTheCounterAndSiteToggleDetaches() async throws {
        let rules = try await compile("opad-test-counter", AdblockListParser.encode(AdblockListParser.convert(["||ads.blocked.test^"]).blocks))
        let config = WKWebViewConfiguration()
        config.userContentController.add(rules)
        let web = WKWebView(frame: .init(x: 0, y: 0, width: 300, height: 300), configuration: config)
        let nav = Nav()
        web.navigationDelegate = nav
        await load(web, nav, html: "<img src='https://ads.blocked.test/pixel.gif'><p>page</p>", base: "https://news.example/")
        let deadline = Date().addingTimeInterval(5)
        while nav.blocked.isEmpty && Date() < deadline { try await Task.sleep(nanoseconds: 100_000_000) }
        XCTAssertEqual(nav.blocked.first, "ads.blocked.test", "WebKit must report blocked loads to the navigation delegate")

        let defaults = UserDefaults.standard
        let saved = defaults.stringArray(forKey: ShieldsSettings.disabledSitesKey)
        defer { defaults.set(saved, forKey: ShieldsSettings.disabledSitesKey) }
        let controller = WKUserContentController()
        ContentBlockerStore.shared.attach(to: controller) {}
        ShieldsSettings.setSite("www.news.example", on: false)
        XCTAssertFalse(ContentBlockerStore.shared.apply(to: controller, host: "www.news.example"))
        XCTAssertFalse(ContentBlockerStore.shared.isOn(controller))
        XCTAssertFalse(ContentBlockerStore.shared.apply(to: controller, host: "100.64.0.1"), "tailnet hosts are never filtered")
        XCTAssertFalse(ContentBlockerStore.shared.apply(to: controller, host: "accounts.google.com"))
        ShieldsSettings.setSite("www.news.example", on: true)
        XCTAssertTrue(ContentBlockerStore.shared.apply(to: controller, host: "www.news.example"))
        XCTAssertTrue(ContentBlockerStore.shared.isOn(controller))
    }

    func testYouTubeScriptletPrunesPlayerAdsOnlyOnYouTube() async throws {
        let config = WKWebViewConfiguration()
        config.userContentController.addUserScript(WKUserScript(source: ShieldScriptlets.youTube, injectionTime: .atDocumentStart,
                                                                forMainFrameOnly: false, in: .page))
        let web = WKWebView(frame: .init(x: 0, y: 0, width: 300, height: 300), configuration: config)
        let nav = Nav()
        web.navigationDelegate = nav
        let probe = """
        const r = JSON.parse('{"adPlacements":[1],"playerAds":[2],"videoDetails":{"videoId":"x"}}');
        window.ytInitialPlayerResponse = {adSlots: [1], streamingData: {}};
        return [Object.keys(r).join(','), Object.keys(window.ytInitialPlayerResponse).join(',')].join('|');
        """
        await load(web, nav, html: "<p>watch</p>", base: "https://www.youtube.com/watch?v=x")
        let pruned = try await eval(web, probe) as? String
        XCTAssertEqual(pruned, "videoDetails|streamingData")
        await load(web, nav, html: "<p>sign in</p>", base: "https://accounts.google.com/")
        let untouched = try await eval(web, probe) as? String
        XCTAssertEqual(untouched, "adPlacements,playerAds,videoDetails|adSlots,streamingData")
    }
}
