import Foundation

/// Per-site Shields state: on everywhere by default, with a one-tap opt-out per site for anything that breaks.
enum ShieldsSettings {
    static let disabledSitesKey = "browser.shields.disabledSites"
    static let popupAllowlistKey = "browser.shields.popupAllowlist"
    static let popupAllowlistDidChange = Notification.Name("opad.shields.popupAllowlistDidChange")

    /// Hosts the shield never filters: the user's own machines, LAN/tailnet services and sign-in providers.
    static func isExempt(_ host: String?) -> Bool {
        guard let host = host?.lowercased(), !host.isEmpty else { return true }
        if host == "localhost" || host.hasSuffix(".localhost") || host.hasSuffix(".local") || host.hasSuffix(".ts.net") { return true }
        let parts = host.split(separator: ".").compactMap { Int($0) }
        if parts.count == 4, host.split(separator: ".").count == 4 {
            switch (parts[0], parts[1]) {
            case (10, _), (127, _), (192, 168), (169, 254): return true
            case (172, 16...31), (100, 64...127): return true
            default: return false
            }
        }
        return host.contains(":")   // IPv6 literal: local by assumption
    }

    /// Sign-in providers load with no lists so a filter can never break a login.
    static func isSignIn(_ host: String?) -> Bool {
        guard let host, let url = URL(string: "https://\(host)/") else { return false }
        return BrowserShield.isOAuth(url)
    }

    /// Changes whenever the page scripts a tile should carry change (global switch or a site toggle).
    static func scriptKey(_ defaults: UserDefaults = .standard) -> String {
        "\(ContentBlockerRules.isEnabled(defaults))|" + disabledSites(defaults).sorted().joined(separator: ",")
    }

    /// Page-script guard: the script returns early on hosts whose site the user switched Shields off for.
    static func gate(_ script: String, defaults: UserDefaults = .standard) -> String {
        let sites = disabledSites(defaults).sorted().map { "\"\($0)\"" }.joined(separator: ",")
        return """
        (() => {
          const h = location.hostname.toLowerCase(); const off = [\(sites)];
          if (off.some((s) => h === s || h.endsWith("." + s))) return;
        \(script)
        })();
        """
    }

    /// The registrable site a toggle applies to (`news.example.co.uk` → `example.co.uk`).
    static func site(_ host: String?) -> String? { BrowserShield.site(host) }

    static func disabledSites(_ defaults: UserDefaults = .standard) -> Set<String> {
        Set(defaults.stringArray(forKey: disabledSitesKey) ?? [])
    }

    /// Whether Shields filter pages on `host`: global switch on, site not opted out, host not exempt.
    static func isOn(for host: String?, _ defaults: UserDefaults = .standard) -> Bool {
        guard ContentBlockerRules.isEnabled(defaults), !isExempt(host), !isSignIn(host), let site = site(host) else { return false }
        return !disabledSites(defaults).contains(site)
    }

    static func setSite(_ host: String?, on: Bool, _ defaults: UserDefaults = .standard) {
        guard let site = site(host) else { return }
        var sites = disabledSites(defaults)
        if on { sites.remove(site) } else { sites.insert(site) }
        defaults.set(sites.sorted(), forKey: disabledSitesKey)
    }

    /// Normalizes a domain or URL string into a bare lowercase hostname (`https://vm.tiktok.com/x` -> `vm.tiktok.com`).
    static func normalizeHost(_ raw: String) -> String? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !s.isEmpty else { return nil }
        if s.contains("://") {
            guard let host = URL(string: s)?.host?.lowercased(), !host.isEmpty else { return nil }
            s = host
        } else {
            if s.hasPrefix("*.") { s = String(s.dropFirst(2)) }
            if let slash = s.firstIndex(of: "/") { s = String(s[..<slash]) }
            if let query = s.firstIndex(of: "?") { s = String(s[..<query]) }
            if let hash = s.firstIndex(of: "#") { s = String(s[..<hash]) }
            if let colon = s.firstIndex(of: ":") { s = String(s[..<colon]) }
        }
        s = s.trimmingCharacters(in: CharacterSet(charactersIn: "."))
        guard !s.isEmpty, s.count <= 253, s.contains(".") || s == "localhost" else { return nil }
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789.-")
        guard s.unicodeScalars.allSatisfy({ allowed.contains($0) }), !s.contains("..") else { return nil }
        return s
    }

    /// User/agent-configured domains allowed to open popups/new tiles on user gesture.
    static func popupAllowlist(_ defaults: UserDefaults = .standard) -> [String] {
        let raw = defaults.stringArray(forKey: popupAllowlistKey) ?? []
        return Array(Set(raw.compactMap(normalizeHost))).sorted()
    }

    @discardableResult
    static func setPopupAllowlist(_ raw: [String], _ defaults: UserDefaults = .standard) -> [String] {
        let clean = Array(Set(raw.compactMap(normalizeHost))).sorted()
        defaults.set(clean, forKey: popupAllowlistKey)
        NotificationCenter.default.post(name: popupAllowlistDidChange, object: nil)
        return clean
    }

    @discardableResult
    static func addPopupAllowedHost(_ raw: String, _ defaults: UserDefaults = .standard) -> [String]? {
        guard let host = normalizeHost(raw) else { return nil }
        var list = popupAllowlist(defaults)
        if !list.contains(host) { list.append(host) }
        return setPopupAllowlist(list, defaults)
    }

    @discardableResult
    static func removePopupAllowedHost(_ raw: String, _ defaults: UserDefaults = .standard) -> [String] {
        let target = normalizeHost(raw) ?? raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let list = popupAllowlist(defaults).filter { $0 != target }
        return setPopupAllowlist(list, defaults)
    }
}

/// Page scripts that do what network rules can't: YouTube's ads arrive inside the player's own JSON, so they are
/// pruned from that JSON before the player reads it (the approach Brave's and uBlock's scriptlets take).
enum ShieldScriptlets {
    static let youTubeHosts = ["youtube.com", "m.youtube.com", "music.youtube.com", "www.youtube.com", "youtube-nocookie.com", "www.youtube-nocookie.com"]

    /// Runs in the page world at document start in every frame; it does nothing outside YouTube.
    static let youTube = """
    (() => {
      const host = location.hostname;
      if (!/(^|\\.)youtube(-nocookie)?\\.com$/.test(host) || window.__opadYT) return;
      window.__opadYT = true;
      const AD_KEYS = ['adPlacements', 'playerAds', 'adSlots', 'adBreakHeartbeatParams'];
      const prune = (o) => {
        if (!o || typeof o !== 'object') return o;
        for (const k of AD_KEYS) if (k in o) { try { delete o[k]; } catch (e) {} }
        if (o.playerResponse && typeof o.playerResponse === 'object') prune(o.playerResponse);
        if (Array.isArray(o)) o.forEach(prune);
        return o;
      };
      const hasAds = (o) => o && typeof o === 'object' && (AD_KEYS.some((k) => k in o) || (o.playerResponse && AD_KEYS.some((k) => k in o.playerResponse)));
      const parse = JSON.parse;
      JSON.parse = function () {
        const value = parse.apply(this, arguments);
        try { if (hasAds(value)) prune(value); } catch (e) {}
        return value;
      };
      for (const name of ['ytInitialPlayerResponse', 'playerResponse']) {
        let stored;
        try {
          Object.defineProperty(window, name, {
            configurable: true,
            get() { return stored; },
            set(v) { stored = prune(v); },
          });
        } catch (e) {}
      }
      const playerCall = (url) => /\\/youtubei\\/v1\\/(player|next|reel)/.test(String(url || ''));
      const json = Response.prototype.json;
      Response.prototype.json = function () {
        return json.apply(this, arguments).then((v) => (playerCall(this.url) ? prune(v) : v));
      };
      const text = Response.prototype.text;
      Response.prototype.text = function () {
        return text.apply(this, arguments).then((t) => {
          if (!playerCall(this.url) || !/adPlacements|playerAds|adSlots/.test(t)) return t;
          try { return JSON.stringify(prune(parse(t))); } catch (e) { return t; }
        });
      };
      const xhrText = Object.getOwnPropertyDescriptor(XMLHttpRequest.prototype, 'responseText');
      if (xhrText && xhrText.get) {
        Object.defineProperty(XMLHttpRequest.prototype, 'responseText', {
          configurable: true,
          get() {
            const t = xhrText.get.call(this);
            if (!playerCall(this.responseURL) || !/adPlacements|playerAds|adSlots/.test(t)) return t;
            try { return JSON.stringify(prune(parse(t))); } catch (e) { return t; }
          },
        });
      }
      // Fallback: if an ad still plays, mute it, skip to its end and press Skip.
      const skip = () => {
        const player = document.querySelector('.html5-video-player.ad-showing, .ad-showing');
        if (!player) return;
        const video = player.querySelector('video');
        if (video) {
          video.muted = true;
          if (isFinite(video.duration) && video.duration > 0) video.currentTime = video.duration;
        }
        document.querySelectorAll('.ytp-ad-skip-button, .ytp-ad-skip-button-modern, .ytp-skip-ad-button, button[id^="skip-button"]').forEach((b) => b.click());
      };
      setInterval(skip, 300);
    })();
    """

    /// YouTube's own ad renderers (feed, sidebar, masthead, overlays) and its "ad blockers are not allowed" nag.
    static let youTubeSelectors = [
        "ytd-ad-slot-renderer", "ytd-in-feed-ad-layout-renderer", "ytd-promoted-sparkles-web-renderer",
        "ytd-promoted-sparkles-text-search-renderer", "ytd-display-ad-renderer", "ytd-banner-promo-renderer",
        "ytd-statement-banner-renderer", "ytd-video-masthead-ad-v3-renderer", "ytd-primetime-promo-renderer",
        "ytd-companion-slot-renderer", "ytd-action-companion-ad-renderer", "ytd-player-legacy-desktop-watch-ads-renderer",
        "ytd-engagement-panel-section-list-renderer[target-id=\"engagement-panel-ads\"]", "#player-ads", "#masthead-ad",
        ".ytp-ad-overlay-container", ".ytp-ad-image-overlay", ".ytd-merch-shelf-renderer", "ytd-merch-shelf-renderer",
        "ytd-rich-item-renderer:has(> #content > ytd-ad-slot-renderer)", "ytd-rich-section-renderer:has(ytd-statement-banner-renderer)",
        "ytm-promoted-sparkles-web-renderer", "ytm-companion-ad-renderer", "ad-slot-renderer", "ytm-promoted-video-renderer",
        "tp-yt-paper-dialog:has(ytd-enforcement-message-view-model)", "ytd-enforcement-message-view-model",
    ]

    /// Baseline cosmetic rule list for YouTube (MIT, written here), compiled with the built-in shield.
    static var youTubeRule: ContentRule {
        .hide(youTubeSelectors.joined(separator: ", "), ifDomain: ["*youtube.com", "*youtube-nocookie.com"])
    }
}

/// R24b w-NEW-3: the Shields popover header. The site action keeps its full label; the host wraps on its own line.
enum ShieldsPopoverLayout {
    static let maxWidth: CGFloat = 320
    static let hostLines = 2
}
