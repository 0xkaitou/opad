import XCTest


/// Brave-grade Shields: filter-list conversion, sharding, tracking-param stripping, per-site switches.
/// Fixtures are short filter lines written for these tests (no list text is vendored).
final class AdblockListParserTests: XCTestCase {
    private func rules(_ line: String) -> [ContentRule] { AdblockListParser.networkRules(line) ?? [] }

    func testHostAnchorBecomesHostRegex() {
        let rule = rules("||ads.example.com^").first
        XCTAssertEqual(rule?.action.type, "block")
        XCTAssertEqual(rule?.trigger.urlFilter, "^[^:]+://+([^/]+\\.)?ads\\.example\\.com[^a-zA-Z0-9_.%-]")
        XCTAssertNil(rule?.trigger.resourceType)
    }

    func testOptionsMapToWebKitTriggers() {
        let rule = rules("||tracker.example^$script,image,third-party,domain=news.example|~sports.news.example").first
        XCTAssertEqual(rule?.trigger.resourceType, ["image", "script"])
        XCTAssertEqual(rule?.trigger.loadType, ["third-party"])
        XCTAssertEqual(rule?.trigger.ifDomain, ["*news.example"])
        XCTAssertNil(rule?.trigger.unlessDomain)
        let negated = rules("/banner/*$~third-party,~script,domain=~shop.example").first
        XCTAssertEqual(negated?.trigger.loadType, ["first-party"])
        XCTAssertFalse(negated?.trigger.resourceType?.contains("script") ?? true)
        XCTAssertEqual(negated?.trigger.unlessDomain, ["*shop.example"])
        XCTAssertEqual(negated?.trigger.urlFilter, "/banner/")
    }

    func testFramesOnlyMatchChildFrames() {
        let all = rules("||frames.example^$subdocument,script")
        XCTAssertEqual(all.count, 2)
        XCTAssertEqual(all[0].trigger.resourceType, ["document"])
        XCTAssertEqual(all[0].trigger.loadContext, ["child-frame"])
        XCTAssertEqual(all[1].trigger.resourceType, ["script"])
    }

    func testExceptionsNeverReachThePageItself() {
        let exception = rules("@@||cdn.example^$script").first
        XCTAssertEqual(exception?.action.type, "ignore-previous-rules")
        let plain = rules("@@||cdn.example/lib.js").first
        XCTAssertEqual(plain?.trigger.resourceType?.contains("document"), false)
        let page = rules("@@||intranet.example^$document").first
        XCTAssertEqual(page?.trigger.urlFilter, ".*")
        XCTAssertEqual(page?.trigger.ifDomain, ["*intranet.example"])
    }

    func testUnsupportedFiltersAreSkippedNotApproximated() {
        for line in ["/^https?:\\/\\/[a-z]{8}\\.com/$script", "||imasdk.example/ima3.js$script,redirect=google-ima.js",
                     "||example.com^$csp=script-src 'none'", "||example.com^$removeparam=utm_source", "*$popup",
                     "||example.com^$popup", "||ads.example^$document", "ad", "example.*##.ad"] {
            XCTAssertTrue((AdblockListParser.networkRules(line) ?? []).isEmpty || line.contains("##"), line)
        }
        XCTAssertNil(AdblockListParser.urlFilter("/re/"))
        XCTAssertNil(AdblockListParser.urlFilter("||bücher.example^"))
    }

    /// An entity-only scope (`kat.*`) can't be expressed; keeping just the `~` exclusions would block every
    /// first-party script on every other site, so the whole filter is dropped.
    func testUnexpressibleScopeNeverWidensToEverySite() {
        let line = "*$script,1p,domain=~kat.ai|~kickass.codes|kat.*|kickass.*"
        XCTAssertTrue((AdblockListParser.networkRules(line) ?? []).isEmpty)
        XCTAssertNil(AdblockListParser.domainList("~kat.ai|kat.*", separator: "|"))
        XCTAssertNil(AdblockListParser.cosmeticParts("~kat.ai,kat.*##.ad").flatMap { AdblockListParser.domainList($0.domains, separator: ",") })
        XCTAssertEqual(AdblockListParser.domainList("~a.example|b.example|c.*", separator: "|")?.positive, ["b.example"])
        XCTAssertEqual(AdblockListParser.domainList("~a.example", separator: "|")?.negative, ["a.example"])
        let catalogURLs = FilterListCatalog.sources.map(\.url.absoluteString)
        XCTAssertTrue(catalogURLs.contains { $0.contains("pgl.yoyo.org") && $0.contains("hostformat=adblockplus") },
                      "Peter Lowe's list must come as ||host^ rules, not bare names that match as substrings")
    }

    func testWildcardsSeparatorsAndAnchors() {
        XCTAssertEqual(AdblockListParser.urlFilter("|https://ads.*/pixel.gif|"), "^https://ads\\..*/pixel\\.gif$")
        XCTAssertEqual(AdblockListParser.urlFilter("*/adv/*"), "/adv/")
        XCTAssertEqual(AdblockListParser.urlFilter("&ad_id=(x)"), "&ad_id=\\(x\\)")
        XCTAssertEqual(AdblockListParser.hostsEntry("0.0.0.0 ads.example.net"), "ads.example.net")
        XCTAssertNil(AdblockListParser.hostsEntry("127.0.0.1 localhost"))
        XCTAssertEqual(rules("0.0.0.0 ads.example.net").first?.trigger.urlFilter,
                       "^[^:]+://+([^/]+\\.)?ads\\.example\\.net[^a-zA-Z0-9_.%-]")
    }

    func testPreprocessorKeepsSafariBranches() {
        let text = """
        ||always.example^
        !#if env_safari
        ||safari.example^
        !#else
        ||other.example^
        !#endif
        !#if env_chromium && !env_mobile
        ||chromium.example^
        !#endif
        !#if !ext_ubol
        ||notubol.example^
        !#endif
        !#include filters-2026.txt
        """
        let lines = AdblockListParser.activeLines(text).map(String.init)
        XCTAssertTrue(lines.contains("||always.example^"))
        XCTAssertTrue(lines.contains("||safari.example^"))
        XCTAssertFalse(lines.contains("||other.example^"))
        XCTAssertFalse(lines.contains("||chromium.example^"))
        XCTAssertTrue(lines.contains("||notubol.example^"))
        XCTAssertEqual(AdblockListParser.includes(in: text), ["filters-2026.txt"])
        let base = URL(string: "https://lists.example/filters/filters.txt")!
        XCTAssertEqual(FilterListCatalog.includeURL("filters-2026.txt", relativeTo: base)?.absoluteString,
                       "https://lists.example/filters/filters-2026.txt")
        XCTAssertNil(FilterListCatalog.includeURL("https://evil.example/x.txt", relativeTo: base))
        XCTAssertNil(FilterListCatalog.includeURL("../x.txt", relativeTo: base))
    }

    func testCosmeticFiltersBatchAndRespectExceptions() {
        let list = """
        ##.ad-banner
        ##.sponsor-box
        ##.promo-rail
        shop.example#@#.promo-rail
        news.example,blog.example##.inline-ad
        ~forum.example##.sidebar-ad
        ##.ad-banner
        #@#.sponsor-box
        example.com##div:has-text(Sponsored)
        example.com#?#.x:-abp-has(.y)
        example.com##+js(set-constant, x, y)
        """
        let result = AdblockListParser.convert([list])
        let selectors = result.cosmetics.map { $0.action.selector ?? "" }
        XCTAssertTrue(selectors.contains(".ad-banner"), "\(selectors)")
        XCTAssertFalse(selectors.joined().contains("sponsor-box"), "a generic #@# exception removes the selector")
        let promo = result.cosmetics.first { $0.action.selector == ".promo-rail" }
        XCTAssertEqual(promo?.trigger.unlessDomain, ["*shop.example"])
        let inline = result.cosmetics.first { $0.action.selector == ".inline-ad" }
        XCTAssertEqual(inline?.trigger.ifDomain, ["*news.example", "*blog.example"])
        let sidebar = result.cosmetics.first { $0.action.selector == ".sidebar-ad" }
        XCTAssertEqual(sidebar?.trigger.unlessDomain, ["*forum.example"])
        XCTAssertFalse(selectors.joined().contains("has-text"))
        XCTAssertFalse(AdblockListParser.convert([list], rejecting: [".ad-banner"]).cosmetics.contains { $0.action.selector?.contains(".ad-banner") == true })
    }

    func testBadfilterCancelsItsTargetAcrossLists() {
        let result = AdblockListParser.convert(["||cdn.example^$script\n||ads.example^", "||cdn.example^$script,badfilter"])
        XCTAssertEqual(result.blocks.count, 1)
        XCTAssertTrue(result.blocks[0].trigger.urlFilter.contains("ads"))
    }

    func testShardsCarryEveryExceptionAfterTheirBlocks() throws {
        var lines = (0..<2_500).map { "||ads\($0).example^" }
        lines += ["@@||ok.example^$script", "@@||fine.example^$image"]
        let result = AdblockListParser.convert([lines.joined(separator: "\n")])
        let shards = AdblockListParser.shards(result, limit: 1_002)
        XCTAssertEqual(shards.count, 3)
        for shard in shards {
            XCTAssertLessThanOrEqual(shard.count, 1_002)
            XCTAssertEqual(shard.suffix(2).map(\.action.type), ["ignore-previous-rules", "ignore-previous-rules"])
        }
        let json = AdblockListParser.encode(shards[0])
        let decoded = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [[String: Any]]
        let trigger = decoded?.first?["trigger"] as? [String: Any]
        XCTAssertNotNil(trigger?["url-filter"])
        XCTAssertTrue(json.allSatisfy(\.isASCII))
    }
}

final class TrackingParamStripperTests: XCTestCase {
    func testStripsClickTrackersAndKeepsRealParameters() {
        let url = URL(string: "https://shop.example/item?id=42&utm_source=x&utm_medium=y&fbclid=abc&q=shoes&gclid=1")!
        XCTAssertEqual(TrackingParamStripper.strip(url)?.absoluteString, "https://shop.example/item?id=42&q=shoes")
        XCTAssertEqual(TrackingParamStripper.strip(URL(string: "https://a.example/?msclkid=1&mc_eid=2")!)?.absoluteString, "https://a.example/")
        XCTAssertNil(TrackingParamStripper.strip(URL(string: "https://a.example/?q=1&page=2")!))
        XCTAssertEqual(TrackingParamStripper.removedCount(url, TrackingParamStripper.strip(url)!), 4)
    }

    func testShareTrackersOnlyOnTheirOwnSites() {
        XCTAssertEqual(TrackingParamStripper.strip(URL(string: "https://www.youtube.com/watch?v=abc&si=XYZ")!)?.absoluteString,
                       "https://www.youtube.com/watch?v=abc")
        XCTAssertNil(TrackingParamStripper.strip(URL(string: "https://docs.example/page?si=units")!))
    }

    func testSignInURLsAreNeverRewritten() {
        XCTAssertNil(TrackingParamStripper.strip(URL(string: "https://accounts.google.com/o/oauth2/v2/auth?utm_source=x&state=1")!))
    }
}

final class ShieldsSettingsTests: XCTestCase {
    private func defaults() -> UserDefaults {
        let name = "shields-\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        d.removePersistentDomain(forName: name)
        return d
    }

    func testOnByDefaultWithPerSiteOptOut() {
        let d = defaults()
        XCTAssertTrue(ShieldsSettings.isOn(for: "www.news.example", d))
        ShieldsSettings.setSite("m.news.example", on: false, d)
        XCTAssertFalse(ShieldsSettings.isOn(for: "www.news.example", d), "a toggle covers the whole site")
        XCTAssertTrue(ShieldsSettings.isOn(for: "other.example", d))
        ShieldsSettings.setSite("news.example", on: true, d)
        XCTAssertTrue(ShieldsSettings.isOn(for: "www.news.example", d))
        d.set(false, forKey: ContentBlockerRules.preferenceKey)
        XCTAssertFalse(ShieldsSettings.isOn(for: "other.example", d))
    }

    func testLocalTailnetAndPrivateHostsAreExempt() {
        for host in ["localhost", "127.0.0.1", "10.0.0.5", "192.168.1.20", "172.20.0.1", "100.64.0.1", "box.local", "mac.example.ts.net", "169.254.1.1"] {
            XCTAssertTrue(ShieldsSettings.isExempt(host), host)
        }
        for host in ["8.8.8.8", "172.32.0.1", "100.128.0.1", "example.com"] {
            XCTAssertFalse(ShieldsSettings.isExempt(host), host)
        }
    }

    func testSignInHostsAndSiteScriptGate() {
        let d = defaults()
        XCTAssertFalse(ShieldsSettings.isOn(for: "accounts.google.com", d))
        XCTAssertFalse(ShieldsSettings.isOn(for: "appleid.apple.com", d))
        let before = ShieldsSettings.scriptKey(d)
        ShieldsSettings.setSite("www.news.example", on: false, d)
        XCTAssertNotEqual(ShieldsSettings.scriptKey(d), before)
        let gated = ShieldsSettings.gate("run();", defaults: d)
        XCTAssertTrue(gated.contains("[\"news.example\"]"), gated)
        XCTAssertTrue(gated.contains("run();"))
    }

    func testYouTubeScriptletIsScopedToYouTube() {
        XCTAssertTrue(ShieldScriptlets.youTube.contains("youtube(-nocookie)?\\.com$"))
        XCTAssertTrue(ShieldScriptlets.youTube.contains("adPlacements"))
        XCTAssertEqual(ShieldScriptlets.youTubeRule.trigger.ifDomain, ["*youtube.com", "*youtube-nocookie.com"])
    }
}
