import Foundation

/// Pure popup and redirect classifier behind the browser shield. The WebKit delegates feed it what they know
/// about a navigation; it decides whether an ad popup or a background redirect may take over the tile.
enum BrowserShield {
    enum Reason: String, Equatable {
        case adNetwork = "ad network"
        case noGesture = "popup without a click"
        case frameHijack = "ad frame redirect"
        case scheme = "app-store or unknown scheme"
        case scriptedPopup = "scripted popup"
    }

    enum Verdict: Equatable {
        case allow
        case block(Reason)
        var allowed: Bool { self == .allow }
    }

    /// How long after a trusted click or key a popup still counts as user-initiated (Chromium uses ~1 s).
    static let gestureWindow: TimeInterval = 1.0

    /// Hosts sign-in popups always come from, even without a recorded gesture.
    static let oauthHosts: [String] = [
        "accounts.google.com", "github.com", "appleid.apple.com", "login.microsoftonline.com", "login.live.com",
        "auth0.com", "okta.com", "oktapreview.com", "onelogin.com", "duosecurity.com", "x.com", "twitter.com",
        "api.twitter.com", "facebook.com", "discord.com", "slack.com", "gitlab.com", "bitbucket.org",
    ]

    /// Built-in destination domains allowed to open in a new tile on a user gesture even when opened via
    /// scripted `window.open` (e.g. canvas/Wasm web apps). Users and agents can extend this via `popupAllowlist`.
    static let defaultAllowedPopupHosts: [String] = [
        "tiktok.com",
    ]

    static func matches(_ host: String, _ domain: String) -> Bool {
        host == domain || host.hasSuffix("." + domain)
    }

    static func isAllowedPopupHost(_ host: String?, custom: [String] = []) -> Bool {
        guard let host = host?.lowercased(), !host.isEmpty else { return false }
        if defaultAllowedPopupHosts.contains(where: { matches(host, $0) }) { return true }
        return custom.contains(where: { matches(host, $0.lowercased()) })
    }

    static func isAdHost(_ host: String?) -> Bool {
        guard let host = host?.lowercased() else { return false }
        return ContentBlockerRules.blockedDomains.contains { matches(host, $0) }
    }

    static func isPopupNetwork(_ host: String?) -> Bool {
        guard let host = host?.lowercased() else { return false }
        return ContentBlockerRules.popupDomains.contains { matches(host, $0) }
    }

    static func isOAuth(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        if oauthHosts.contains(where: { matches(host, $0) }) { return true }
        return BrowserLinkPolicy.isAuthURL(url)
    }

    private static let multiPartSuffixes: Set<String> = [
        "co.uk", "org.uk", "ac.uk", "gov.uk", "com.au", "net.au", "org.au", "co.jp", "ne.jp", "or.jp", "co.kr",
        "or.kr", "co.nz", "com.br", "com.cn", "com.mx", "co.in", "co.za", "com.tr", "com.tw", "com.hk", "com.sg",
    ]

    /// Registrable domain ("eTLD+1"), close enough for same-site checks: `news.bbc.co.uk` → `bbc.co.uk`.
    static func site(_ host: String?) -> String? {
        guard let host = host?.lowercased(), !host.isEmpty else { return nil }
        if host.allSatisfy({ $0.isNumber || $0 == "." || $0 == ":" }) || host.contains(":") { return host }
        let labels = host.split(separator: ".")
        guard labels.count > 2 else { return host }
        let lastTwo = labels.suffix(2).joined(separator: ".")
        return multiPartSuffixes.contains(lastTwo) ? labels.suffix(3).joined(separator: ".") : lastTwo
    }

    static func sameSite(_ a: String?, _ b: String?) -> Bool {
        guard let a = site(a), let b = site(b) else { return false }
        return a == b
    }

    /// A page asks for a new window (`window.open`, `target=_blank`).
    /// - Parameters:
    ///   - opener: the page asking.
    ///   - userGesture: a trusted click landed in the opener's main frame within `gestureWindow`.
    ///   - linkActivated: a real `<a target=_blank>` click. Only these may open a split; a scripted cross-site
    ///     `window.open` is blocked even right after a click (click-hijack overlays), and the tile offers it in a
    ///     "Popup blocked · Open" pill instead.
    static func popup(url: URL?, opener: URL?, userGesture: Bool, linkActivated: Bool = false,
                      allowedHosts: [String] = [], openerExempt: Bool = false) -> Verdict {
        guard let url, url.absoluteString != "about:blank", !url.absoluteString.isEmpty else {
            // Sign-in popups open about:blank and navigate it from a click; a gesture-less blank window is a popunder.
            return userGesture ? .allow : .block(.noGesture)
        }
        let scheme = url.scheme?.lowercased() ?? ""
        guard ["http", "https"].contains(scheme) else { return .block(.scheme) }
        if isPopupNetwork(url.host) { return .block(.adNetwork) }
        if isOAuth(url) { return .allow }
        if userGesture && (openerExempt || isAllowedPopupHost(url.host, custom: allowedHosts) || isAllowedPopupHost(opener?.host, custom: allowedHosts)) {
            return .allow
        }
        if isAdHost(url.host) { return linkActivated ? .allow : .block(.adNetwork) }
        if linkActivated || sameSite(url.host, opener?.host) { return .allow }
        return .block(.scriptedPopup)
    }

    /// Whether WebKit's request is the URL the user typed. WebKit normalizes what it was handed (an empty path
    /// becomes "/", the scheme and host lowercase), so compare the normalized forms.
    static func sameRequest(_ a: URL?, _ b: URL?) -> Bool {
        func normal(_ url: URL?) -> String? {
            guard let url, var parts = URLComponents(url: url.standardized, resolvingAgainstBaseURL: false) else { return nil }
            parts.scheme = parts.scheme?.lowercased()
            parts.host = parts.host?.lowercased()
            if parts.host != nil && parts.path.isEmpty { parts.path = "/" }
            return parts.string
        }
        guard let left = normal(a) else { return false }
        return left == normal(b)
    }

    /// The first real navigation of a popup that opened as `about:blank`. Sign-in buttons open a blank window and
    /// point it at the provider; popunders do the same with an ad. Only a sign-in provider or the opener's own site
    /// may load; anything else is a scripted popup the tile offers in its pill.
    static func blankPopupTarget(url: URL?, opener: URL?, allowedHosts: [String] = [], openerExempt: Bool = false) -> Verdict {
        guard let url, ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return .allow }
        if isPopupNetwork(url.host) { return .block(.adNetwork) }
        if isOAuth(url) || sameSite(url.host, opener?.host) || openerExempt
            || isAllowedPopupHost(url.host, custom: allowedHosts)
            || isAllowedPopupHost(opener?.host, custom: allowedHosts) {
            return .allow
        }
        return .block(.scriptedPopup)
    }

    /// A navigation of the tile's main frame.
    /// - Parameters:
    ///   - current: the page the tile shows now.
    ///   - sourceHost: host of the frame that started it (an iframe for ad frame-busting).
    ///   - sourceIsMainFrame: false when a subframe navigates `top`.
    ///   - userGesture: a link click, a trusted main-frame click within `gestureWindow`, or an address-bar load.
    ///   - linkActivated: a real anchor click (`target=_top` from an iframe).
    static func navigation(url: URL?, current: URL?, sourceHost: String?, sourceIsMainFrame: Bool,
                           userGesture: Bool, linkActivated: Bool = false) -> Verdict {
        guard let url else { return .allow }
        let scheme = url.scheme?.lowercased() ?? ""
        if ["itms-apps", "itms-appss", "itms-services", "intent", "market"].contains(scheme) && !userGesture {
            return .block(.scheme)
        }
        guard ["http", "https"].contains(scheme) else { return .allow }
        if isPopupNetwork(url.host) { return .block(.adNetwork) }
        if isOAuth(url) { return .allow }
        if !userGesture && isAdHost(url.host) && !sameSite(url.host, current?.host) { return .block(.adNetwork) }
        // A cross-site iframe rewriting `top` is the classic ad redirect hijack, click or not; only a real
        // `<a target=_top>` may do it.
        if !sourceIsMainFrame && !linkActivated, let current, current.scheme?.hasPrefix("http") == true,
           !sameSite(sourceHost, current.host), !sameSite(url.host, current.host) {
            return .block(.frameHijack)
        }
        return .allow
    }
}
