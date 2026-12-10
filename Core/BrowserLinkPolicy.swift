import Foundation

enum BrowserLinkPolicy: Equatable {
    case allow, openTile, cancel

    private static let authHosts: Set<String> = [
        "accounts.google.com",
        "accounts.youtube.com",
        "consent.google.com",
        "consent.youtube.com",
        "myaccount.google.com",
        "appleid.apple.com",
        "idmsa.apple.com",
        "login.microsoftonline.com",
        "login.live.com",
        "login.windows.net",
        "auth.openai.com",
        "auth0.openai.com",
    ]

    private static let authHostSuffixes = [
        ".auth0.com",
        ".okta.com",
        ".oktapreview.com",
        ".onelogin.com",
        ".duosecurity.com",
        ".clerk.accounts.dev",
        ".amazoncognito.com",
    ]

    private static let authHostPrefixes = [
        "auth.",
        "oauth.",
        "login.",
        "signin.",
        "sso.",
        "accounts.",
        "identity.",
    ]

    private static let authPathMarkers = [
        "/login",
        "/signin",
        "/sign-in",
        "/sign_in",
        "/oauth",
        "/authorize",
        "/auth/",
        "/sso",
        "/servicelogin",
        "/accountchooser",
        "/v3/signin",
        "/i/flow/login",
        "/sessions/two-factor",
        "/u/login",
    ]

    static func isAuthURL(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        if authHosts.contains(host) { return true }
        if authHostSuffixes.contains(where: { host.hasSuffix($0) }) { return true }
        if authHostPrefixes.contains(where: { host.hasPrefix($0) }) { return true }
        let path = url.path.lowercased()
        if authPathMarkers.contains(where: { path.contains($0) }) { return true }
        if let query = url.query?.lowercased(),
           query.contains("oauth") || query.contains("redirect_uri=") || query.contains("response_type=") {
            return true
        }
        return false
    }

    static func shouldOpenPopup(url: URL?, hasWindowFeatures: Bool) -> Bool {
        guard let url else { return true }
        let raw = url.absoluteString.lowercased()
        if raw.isEmpty || raw == "about:blank" { return true }
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.host != nil else { return false }
        if hasWindowFeatures { return true }
        return isAuthURL(url)
    }

    /// Scheme, host and effective port: a link leaves the app only when its origin differs.
    static func sameOrigin(_ a: URL, _ b: URL?) -> Bool {
        guard let b, let hostA = a.host?.lowercased(), let hostB = b.host?.lowercased() else { return false }
        func port(_ url: URL) -> Int? { url.port ?? (url.scheme?.lowercased() == "https" ? 443 : url.scheme?.lowercased() == "http" ? 80 : nil) }
        return hostA == hostB && port(a) == port(b)
    }

    /// A configured web app's URL as written in the config ("app.example.com" or a full URL) as a URL with a host.
    static func home(_ raw: String?) -> URL? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        let url = URL(string: raw.contains("://") ? raw : "https://" + raw)
        return url?.host == nil ? nil : url
    }

    /// `home` is a configured web app's own URL: a link back to it from a page the app reached stays in place too.
    static func decide(url: URL?, current: URL?, newWindow: Bool, mainFrame: Bool,
                       userLink: Bool, commandClick: Bool, appTile: Bool = true, home: URL? = nil,
                       localGame: Bool = false) -> Self {
        guard let url else { return .cancel }
        if url.absoluteString == "about:blank" { return .allow }
        // A file URL only ever as a Game Vibes page (`GameVibes.isPlayable`), in the tile's own main frame.
        if url.isFileURL { return localGame && mainFrame && !newWindow ? .allow : .cancel }
        // srcdoc and blob: subframes are page-internal embeds (editors, previews); only a main-frame data: or similar leaves is blocked.
        if !mainFrame, url.absoluteString == "about:srcdoc" || url.scheme?.lowercased() == "blob" { return .allow }
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.host != nil else { return .cancel }
        if userLink && commandClick { return .openTile }
        if newWindow {
            return isAuthURL(url) ? .allow : .openTile
        }
        // Pinned web apps send a clicked link to another origin (host or port) to a new tile; a plain browser tile
        // navigates in place like Chromium. Redirects, form posts and script navigations (sign-in, SSO) stay put.
        if appTile && userLink && mainFrame && !sameOrigin(url, current) && !sameOrigin(url, home) {
            if isAuthURL(url) || current.map(isAuthURL) == true { return .allow }
            return .openTile
        }
        return .allow
    }
}

/// When a chromeless web app shows its small touch strip (Back, Reload, Close). Never with a keyboard attached: there
/// ⌥W, ⌘R and ⌘[ do it and the app stays fully chromeless, as on Omarchy. Never with a titlebar (it has Close), while
/// Cmd+L's address bar or find is up, or on a regular browser tile (its address bar has them).
enum WebTouchEscape {
    static func shows(kind: TileKind, webApp: Bool, keyboardAttached: Bool, titlebar: Bool, editingAddress: Bool, findOpen: Bool) -> Bool {
        kind == .web && webApp && !keyboardAttached && !titlebar && !editingAddress && !findOpen
    }
}
