import Darwin
import Foundation

/// Pure display-title resolver for `.web` tiles in Waybar Workspace Hover Preview.
/// Ensures WebApps and Browser tabs display clean app/tab/site names instead of raw URLs or bare IP addresses.
enum WorkspacePreviewTitle {
    /// Resolves a `.web` tile's preview title in strict priority order:
    /// 1. Configured WebApp (`wm.config.webApps`) or Stock WebApp (`StockWebApps.bundled`) name
    ///    matched by explicit preset name/title or normalized URL / `host:port` origin.
    /// 2. Live browser tab title (when non-empty and not a raw URL, bare IP, or generic placeholder).
    /// 3. Clean website domain (`github.com`, `youtube.com`) stripped of scheme, `www.`, path/query, and `:port`.
    ///    If the host is a bare numeric IPv4/IPv6 with no matched WebApp and no page title yet,
    ///    returns `"Web App"` (when `isWebApp == true`) or `"Browser"`.
    static func resolveWebTitle(
        address: String?,
        liveURL: String? = nil,
        livePageTitle: String? = nil,
        explicitTitle: String? = nil,
        isWebApp: Bool = false,
        isIncognito: Bool = false,
        configuredWebApps: [WebPreset] = [],
        stockWebApps: [WebPreset] = StockWebApps.bundled
    ) -> String {
        if isIncognito { return "Private Web" }

        let trimmedExplicit = explicitTitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let candidateURLs = [address, liveURL]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        // 1. Configured WebApps first, then Stock WebApps (by explicit name OR normalized URL / host+port)
        if let configured = matchWebAppName(explicitTitle: trimmedExplicit, urls: candidateURLs, in: configuredWebApps) {
            return configured
        }
        if let stock = matchWebAppName(explicitTitle: trimmedExplicit, urls: candidateURLs, in: stockWebApps) {
            return stock
        }

        // 1b. Non-empty explicit title (when not a raw URL / bare IP)
        if isUsablePageTitle(trimmedExplicit) {
            return trimmedExplicit
        }

        // 2. Live WKWebView / browser tab title
        let trimmedLiveTitle = livePageTitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if isUsablePageTitle(trimmedLiveTitle) {
            return trimmedLiveTitle
        }

        // 3. Clean website host (strip scheme, www., path/query, :port); never expose bare IPs
        for raw in candidateURLs {
            if let host = cleanWebsiteHost(from: raw) {
                return host
            }
        }

        return isWebApp ? "Web App" : "Browser"
    }

    // MARK: - Helpers

    /// Parses a URL string (tolerating scheme-less hosts like `"github.com/foo"` or `"192.168.1.5:8080/app"`).
    static func parseURL(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let url = URL(string: trimmed), let host = url.host, !host.isEmpty {
            return url
        }
        if !trimmed.contains("://") {
            if let url = URL(string: "https://" + trimmed), let host = url.host, !host.isEmpty {
                return url
            }
        }
        return nil
    }

    /// Returns true if `host` is a bare numeric IPv4 or IPv6 address (with or without IPv6 brackets).
    static func isBareIPAddress(_ host: String) -> Bool {
        var candidate = host.trimmingCharacters(in: .whitespacesAndNewlines)
        if candidate.hasPrefix("[") && candidate.hasSuffix("]") && candidate.count >= 2 {
            candidate = String(candidate.dropFirst().dropLast())
        }
        guard !candidate.isEmpty else { return false }
        var ipv4 = in_addr()
        if candidate.withCString({ inet_pton(AF_INET, $0, &ipv4) }) == 1 {
            return true
        }
        var ipv6 = in6_addr()
        if candidate.withCString({ inet_pton(AF_INET6, $0, &ipv6) }) == 1 {
            return true
        }
        return false
    }

    /// Strips scheme, `www.`, path/query, and `:port` to produce a clean domain name, or `nil` for bare IPs / invalid URLs.
    static func cleanWebsiteHost(from raw: String) -> String? {
        guard let url = parseURL(raw), let rawHost = url.host?.lowercased(), !rawHost.isEmpty else {
            return nil
        }
        let cleaned = stripWWW(rawHost)
        guard !cleaned.isEmpty, !isBareIPAddress(cleaned) else {
            return nil
        }
        return cleaned
    }

    /// Rejects empty strings, generic placeholders, raw `http(s)://` URLs, and bare IP / `IP:port` strings.
    static func isUsablePageTitle(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let lower = trimmed.lowercased()
        if lower == "about:blank" || lower == "browser" || lower == "private web" || lower == "web app" {
            return false
        }
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") || lower.hasPrefix("file://") {
            return false
        }
        // Reject bare IP or bare IP:port (e.g. "100.64.1.2" or "100.64.1.2:8080/foo")
        if !trimmed.contains(" "), let url = parseURL(trimmed), let host = url.host, isBareIPAddress(host) {
            return false
        }
        return true
    }

    private static func matchWebAppName(
        explicitTitle: String,
        urls: [String],
        in apps: [WebPreset]
    ) -> String? {
        guard !apps.isEmpty else { return nil }

        // Explicit preset name match
        if !explicitTitle.isEmpty,
           let matched = apps.first(where: { $0.name.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare(explicitTitle) == .orderedSame }) {
            let clean = matched.name.trimmingCharacters(in: .whitespacesAndNewlines)
            if !clean.isEmpty { return clean }
        }

        for raw in urls {
            guard let targetURL = parseURL(raw), let targetOrigin = normalizedOrigin(targetURL) else { continue }
            let targetNormURL = normalizedURLKey(targetURL)
            let targetPath = normalizedPath(targetURL.path)

            // 1. Exact normalized URL match
            if let exact = apps.first(where: {
                guard let u = parseURL($0.url) else { return false }
                return normalizedURLKey(u) == targetNormURL
            }) {
                let clean = exact.name.trimmingCharacters(in: .whitespacesAndNewlines)
                if !clean.isEmpty { return clean }
            }

            // 2. Origin (`host:port` with www. normalized on domains) + longest matching path prefix
            let originMatches = apps.filter { preset in
                guard let u = parseURL(preset.url), let presetOrigin = normalizedOrigin(u) else { return false }
                return presetOrigin == targetOrigin
            }
            if !originMatches.isEmpty {
                let pathMatched = originMatches
                    .compactMap { preset -> (WebPreset, Int)? in
                        guard let u = parseURL(preset.url) else { return nil }
                        let pPath = normalizedPath(u.path)
                        guard !pPath.isEmpty else { return nil }
                        if targetPath == pPath || targetPath.hasPrefix(pPath + "/") {
                            return (preset, pPath.count)
                        }
                        return nil
                    }
                    .max(by: { $0.1 < $1.1 })?.0
                if let best = pathMatched ?? originMatches.first {
                    let clean = best.name.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !clean.isEmpty { return clean }
                }
            }
        }
        return nil
    }

    private static func stripWWW(_ host: String) -> String {
        host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    private static func normalizedOrigin(_ url: URL) -> String? {
        guard let rawHost = url.host?.lowercased(), !rawHost.isEmpty else { return nil }
        let host = isBareIPAddress(rawHost) ? rawHost : stripWWW(rawHost)
        let scheme = url.scheme?.lowercased() ?? "https"
        let port = url.port ?? (scheme == "http" ? 80 : 443)
        return "\(host):\(port)"
    }

    private static func normalizedPath(_ path: String) -> String {
        var trimmed = path.lowercased()
        while trimmed.hasSuffix("/") { trimmed.removeLast() }
        return trimmed
    }

    private static func normalizedURLKey(_ url: URL) -> String {
        let origin = normalizedOrigin(url) ?? ""
        let path = normalizedPath(url.path)
        return origin + path
    }
}


/// Pure anchor & Waybar-clearance resolver for `WorkspacePreviewOverlay`.
/// Guarantees the hover preview card (at `.zIndex(45)`) NEVER overlaps the Waybar strip (`.zIndex(10)`),
/// even when a dynamically added workspace pill (6–9) temporarily reports `CGRect.zero` or stale geometry.
enum WorkspacePreviewAnchor {
    static let barGap: CGFloat = 5
    static let defaultLeftOffset: CGFloat = 8 + 27 // leading padding + Omarchy launcher width

    struct Placement: Equatable, Sendable {
        let anchor: CGRect
        let topPadding: CGFloat
        let bottomPadding: CGFloat
    }

    static func isValid(_ rect: CGRect?) -> Bool {
        guard let rect else { return false }
        return rect.width >= 1 && rect.height >= 1
            && rect.minX.isFinite && rect.minY.isFinite
            && rect.maxX.isFinite && rect.maxY.isFinite
    }

    static func resolve(
        recorded: CGRect?,
        workspaceIndex: Int,
        stageSize: CGSize,
        barBottom: Bool,
        barHeight: CGFloat,
        cellWidth: CGFloat,
        cellSpacing: CGFloat
    ) -> Placement {
        let fallback = CGRect(
            x: defaultLeftOffset + CGFloat(max(0, workspaceIndex)) * (cellWidth + cellSpacing),
            y: barBottom ? max(0, stageSize.height - barHeight) : 0,
            width: cellWidth,
            height: barHeight
        )
        let anchor = isValid(recorded) ? recorded! : fallback
        let minClearance = barHeight + barGap
        if barBottom {
            let rawBottom = BarPanelLayout.bottomClearance(iconMinY: anchor.minY, screenHeight: stageSize.height)
            return Placement(anchor: anchor, topPadding: 0, bottomPadding: max(rawBottom, minClearance))
        } else {
            let rawTop = anchor.maxY + barGap
            return Placement(anchor: anchor, topPadding: max(rawTop, minClearance), bottomPadding: 0)
        }
    }
}
