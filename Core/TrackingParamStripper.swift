import Foundation

/// Removes click-tracking query parameters from top-level navigations (`?utm_source=…&fbclid=…`), the way Brave's
/// query filter does. Only parameters that exist purely to follow a click are removed; anything a page may need
/// (ids, search terms, OAuth `state`/`code`) is left alone, and sign-in hosts are never rewritten.
enum TrackingParamStripper {
    static let exact: Set<String> = [
        "fbclid", "gclid", "gclsrc", "dclid", "gbraid", "wbraid", "msclkid", "mc_cid", "mc_eid", "yclid", "igshid", "igsh",
        "twclid", "ttclid", "li_fat_id", "epik", "_hsenc", "_hsmi", "__hssc", "__hstc", "__hsfp", "hsctatracking",
        "oly_anon_id", "oly_enc_id", "vero_id", "vero_conv", "rb_clickid", "s_cid", "mkt_tok", "srsltid", "_openstat",
        "wickedid", "ss_email_id", "bsft_clkid", "bsft_uid", "bsft_eid", "ml_subscriber", "ml_subscriber_hash",
        "_kx", "ncid", "sc_cid", "irclickid", "cvid", "ymclid", "_ga", "_gl",
    ]
    static let prefixes = ["utm_", "pk_", "mtm_", "hmb_", "trk_"]
    /// Parameters only removed on the sites that add them as share trackers (`si` is a real parameter elsewhere).
    static let perHost: [String: Set<String>] = [
        "youtube.com": ["si", "pp", "feature"], "youtu.be": ["si", "feature"], "music.youtube.com": ["si"],
        "open.spotify.com": ["si", "context"], "instagram.com": ["igsh", "img_index"], "x.com": ["s", "t"],
        "twitter.com": ["s", "t"], "linkedin.com": ["trk", "trackingid", "lipi"], "amazon.com": ["ref_", "pd_rd_r", "pd_rd_w", "pd_rd_wg", "pf_rd_p", "pf_rd_r"],
    ]

    static func isTracking(_ name: String, host: String) -> Bool {
        let key = name.lowercased()
        if exact.contains(key) || prefixes.contains(where: key.hasPrefix) { return true }
        let bare = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        for (site, names) in perHost where bare == site || bare.hasSuffix("." + site) {
            if names.contains(key) { return true }
        }
        return false
    }

    /// The URL without tracking parameters, or nil when there is nothing to strip.
    static func strip(_ url: URL) -> URL? {
        guard let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = url.host?.lowercased(), !BrowserShield.isOAuth(url),
              var parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let items = parts.queryItems, !items.isEmpty else { return nil }
        let kept = items.filter { !isTracking($0.name, host: host) }
        guard kept.count < items.count else { return nil }
        parts.queryItems = kept.isEmpty ? nil : kept
        return parts.url
    }

    /// How many query parameters `strip` took off (for the Shields counter).
    static func removedCount(_ original: URL, _ cleaned: URL) -> Int {
        let count = { (url: URL) in URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.count ?? 0 }
        return max(0, count(original) - count(cleaned))
    }
}
