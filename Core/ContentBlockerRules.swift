import Foundation

/// The browser shield's WebKit content-blocker list: third-party requests to ad, tracker and popup/malvertising
/// networks are blocked, and well-known ad slots are hidden with `display: none`.
///
/// Curated by hand for OPad (MIT) from the public ad-serving hostnames these networks document, not copied from a
/// licensed filter list. Matching is third-party only, so visiting one of these companies' own sites still works,
/// and nothing here touches YouTube playback (googlevideo.com), Google sign-in, GitHub, X or ordinary web apps.
enum ContentBlockerRules {
    /// Bump when the rules change so the compiled list in `WKContentRuleListStore` is rebuilt.
    static let identifier = "opad-shield-v5"
    static let preferenceKey = "browser.adBlock"

    /// Default ON: an absent key means the shield is enabled.
    static func isEnabled(_ defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: preferenceKey) as? Bool ?? true
    }

    /// Ad servers, exchanges and tracking pixels.
    static let adDomains: [String] = [
        // Google ad serving (not google.com, youtube.com, gstatic.com or googlevideo.com)
        "doubleclick.net", "googlesyndication.com", "googleadservices.com", "adservice.google.com",
        "googletagservices.com", "google-analytics.com", "imasdk.googleapis.com",
        // Native-ad / content-recommendation widgets
        "taboola.com", "taboolasyndication.com", "outbrain.com", "outbrainimg.com", "revcontent.com",
        "mgid.com", "zergnet.com", "content.ad", "nativo.com", "sharethrough.com", "triplelift.com",
        // Exchanges and SSPs
        "criteo.com", "criteo.net", "amazon-adsystem.com", "pubmatic.com", "openx.net", "rubiconproject.com",
        "adnxs.com", "adsrvr.org", "casalemedia.com", "indexww.com", "media.net", "yieldmo.com", "smartadserver.com",
        "33across.com", "sovrn.com", "lijit.com", "gumgum.com", "teads.tv", "contextweb.com", "bidswitch.net",
        "spotxchange.com", "springserve.com", "districtm.io", "adform.net", "adition.com", "yieldlab.net",
        "moatads.com", "doubleverify.com", "adsafeprotected.com", "serving-sys.com", "flashtalking.com",
        "advertising.com", "adtechus.com", "zedo.com", "adroll.com", "quantserve.com", "scorecardresearch.com",
        "bluekai.com", "krxd.net", "exelator.com", "demdex.net", "everesttech.net", "rlcdn.com", "agkn.com",
        "mathtag.com", "turn.com", "tapad.com", "adsymptotic.com", "yieldoptimizer.com",
        // Outstream / sticky video ad players and AdChoices overlays
        "connatix.com", "primis.tech", "vidazoo.com", "aniview.com", "minutemedia-prebid.com", "anyclip.com",
        "vidoomy.com", "ex.co", "playwire.com", "adingo.jp", "adskeeper.com", "adkernel.com", "undertone.com",
        "inmobi.com", "kargo.com", "ads.yahoo.com", "adblade.com", "justpremium.com", "onetag-sys.com",
        "cpmstar.com", "adthrive.com", "raptive.com", "mediavine.com", "ezoic.net", "ezodn.com", "freewheel.tv",
        "btloader.com", "adsco.re", "pub.network", "freestar.io", "unrulymedia.com", "trustarc.com", "privacy-center.org", "optad360.io",
        // Social / marketing pixels that are pure tracking (not the sites themselves)
        "ads-twitter.com", "ads.linkedin.com", "analytics.tiktok.com", "bat.bing.com", "ct.pinterest.com",
        "hotjar.com", "mouseflow.com", "fullstory.com", "crazyegg.com", "clarity.ms",
    ]

    /// Popup, popunder, push-spam and malvertising networks. Also used by `BrowserShield` to refuse popups and
    /// redirects to them outright, even on a user gesture.
    static let popupDomains: [String] = [
        "popads.net", "popcash.net", "propellerads.com", "propellerclick.com", "adsterra.com", "adsterratech.com",
        "exoclick.com", "exosrv.com", "juicyads.com", "trafficjunky.net", "trafficstars.com", "hilltopads.net",
        "hilltopads.com", "clickadu.com", "admaven.com", "ad-maven.com", "richpush.co", "pushame.com",
        "onclickads.net", "onclckmn.com", "onclicka.com", "adcash.com", "clksite.com", "zeropark.com",
        "popmyads.com", "galaksion.com", "a-ads.com", "monetag.com", "evadav.com", "pushground.com",
        "rollerads.com", "ad.plus", "dolohen.com", "highperformanceformat.com", "highcpmgate.com",
        "profitabledisplaynetwork.com", "profitablegatecpm.com", "effectiveratecpm.com", "realsrv.com",
        "tsyndicate.com", "adxpansion.com", "plugrush.com", "ero-advertising.com",
    ]

    /// Cosmetic hiding for ad containers left behind after their requests are blocked. Kept to selectors that
    /// only ad code uses, so ordinary layouts never lose content.
    static let cosmeticSelectors: [String] = [
        "ins.adsbygoogle", ".adsbygoogle", "[data-ad-slot]", "[data-google-query-id]",
        "[id^=\"div-gpt-ad\"]", "[id^=\"google_ads_iframe\"]", "iframe[src*=\"doubleclick.net\"]",
        "iframe[src*=\"googlesyndication.com\"]", "iframe[src*=\"amazon-adsystem.com\"]", "amp-ad",
        "amp-embed[type=\"taboola\"]", "amp-embed[type=\"outbrain\"]", "[id^=\"taboola-\"]",
        ".trc_related_container", ".trc_rbox_container", ".OUTBRAIN", ".ob-widget", ".ob-smartfeed-wrapper",
        "[id^=\"rcjsload\"]", ".adchoices", "[id*=\"adchoices\" i]", "[class*=\"adchoices\" i]", "[aria-label=\"AdChoices\" i]",
        "[id^=\"cnx-\"]", "[id^=\"connatix\"]", ".cnx-player", "[id^=\"primis\"]", "[id^=\"mediavine\"]",
        ".mv-ad-box", "[id^=\"ezoic-pub-ad\"]", ".ezoic-ad", "[id^=\"adthrive-\"]", ".adthrive-ad", "[data-aniview]",
        "[class*=\"sticky-ad\" i]", "[id*=\"sticky-ad\" i]", "[class*=\"video-ad\" i]", "[id*=\"video-ad\" i]",
        "[id^=\"rcjsload\"]", "[id^=\"mgid_\"]", ".mgbox", "[id^=\"criteo_\"]", "[id^=\"zergnet-widget\"]",
    ]

    /// App-SDK and phone-maker ad and telemetry endpoints. Browser filter lists skip them (they serve apps, not
    /// pages), but a page that calls one is only fingerprinting or advertising, and no one browses to them.
    static let telemetryDomains: [String] = [
        "unityads.unity3d.com", "ads.oppomobile.com", "adsfs.oppomobile.com", "adx.ads.oppomobile.com",
        "bdapi-ads.realmemobile.com", "bdapi-in-ads.realmemobile.com", "iot-logser.realme.com", "iot-eu-logser.realme.com",
        "data.mistat.xiaomi.com", "data.mistat.india.xiaomi.com", "data.mistat.rus.xiaomi.com", "tracking.rus.miui.com",
        "grs.hicloud.com", "open.oneplus.net", "log.byteoversea.com",
        "ads.tiktok.com", "ads-sg.tiktok.com", "ads-api.tiktok.com", "business-api.tiktok.com", "ads-api.twitter.com",
        "an.facebook.com", "adtech.yahooinc.com", "gemini.yahoo.com", "analytics.query.yahoo.com", "log.fc.yahoo.com",
        "udcm.yahoo.com", "adfstat.yandex.ru", "appmetrica.yandex.ru", "metrika.yandex.ru", "offerwall.yandex.net",
        "api-adservices.apple.com", "iadsdk.apple.com", "books-analytics-events.apple.com",
        "notes-analytics-events.apple.com", "weather-analytics-events.apple.com",
        "analytics.s3.amazonaws.com", "analyticsengine.s3.amazonaws.com",
    ]

    /// Every blocked host: ad, telemetry and popup networks together.
    static var blockedDomains: [String] { adDomains + telemetryDomains + popupDomains }

    /// WebKit's url-filter has no alternation, so each domain gets its own rule. The pattern anchors on the
    /// request host: `doubleclick.net` and `*.doubleclick.net`, never `notdoubleclick.net` or a path mention.
    static func hostFilter(_ domain: String) -> String {
        "^[^:]+://+([^:/]+\\.)?" + NSRegularExpression.escapedPattern(for: domain) + "[:/]"
    }

    static var rules: [[String: Any]] {
        var rules: [[String: Any]] = blockedDomains.map { domain in
            ["trigger": ["url-filter": hostFilter(domain), "load-type": ["third-party"]],
             "action": ["type": "block"]]
        }
        rules.append(["trigger": ["url-filter": ".*"],
                      "action": ["type": "css-display-none", "selector": cosmeticSelectors.joined(separator: ", ")]])
        rules.append(["trigger": ["url-filter": ".*", "if-domain": ShieldScriptlets.youTubeRule.trigger.ifDomain ?? []],
                      "action": ["type": "css-display-none", "selector": ShieldScriptlets.youTubeRule.action.selector ?? ""]])
        return rules
    }

    static func encodedRules() -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: rules, options: [.sortedKeys]),
              let json = String(data: data, encoding: .utf8) else { return "[]" }
        return json
    }
}
