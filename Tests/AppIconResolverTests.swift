import XCTest

final class AppIconResolverTests: XCTestCase {
    /// The Apps group the AppGrid shows, built from the bundled stock catalogs.
    static func stockApps(bundle: Bundle, webApps extraWeb: [WebPreset] = [], extensions: OmarchyMenuExtension? = nil) -> [OmarchyMenuItem] {
        let context = OmarchyMenuContext(
            webApps: StockWebApps.loadBundled(from: bundle) + extraWeb, tuiApps: TUIAppCatalog.loadBundled(from: bundle),
            themes: [], activeThemeID: "", showsHeaders: false, animationsEnabled: true, barHidden: false,
            telemetryEnabled: false, waybarImportEnabled: false, scratchpadVisible: false, monocleActive: false,
            followFocus: false, leader: .option, activeHostName: nil, customWidgets: [], extensions: extensions)
        let root = OmarchyMenuCatalog.buildRoot(context: context)
        return (root.children?.first { $0.id == "root.apps" }?.children ?? []).filter { $0.action != nil }
    }

    /// The generic globe and terminal glyphs every app used to share.
    static let generic: Set<String> = ["\u{F059F}", "\u{F07B7}", "\u{F018D}", "\u{F00FB}"]   // md-web, md-console-line, md-console, fallback

    func testEveryStockAppHasARealIconNeverTheGenericGlobeOrTerminal() {
        let apps = Self.stockApps(bundle: Bundle(for: Self.self))
        XCTAssertEqual(apps.count, 15 + 8 + 21, "built-ins (with Codex + Game Vibes + 4 Game Stream presets + Local Linux) + stock TUI + stock web apps")
        for app in apps {
            switch AppIconResolver.icon(for: app) {
            case .image(let name)?:
                XCTAssertTrue(name.hasPrefix("appicon-"), app.label)
            case .glyph(let glyph)?:
                XCTAssertNotNil(AppIconResolver.known(app: app.label == "Linux GUI app…" ? "Linux GUI app" : app.label), app.label)
                XCTAssertFalse(Self.generic.contains(glyph), "\(app.label) fell back to a generic glyph")
            case .monogram?, .file?, nil:
                XCTFail("\(app.label) has no real icon")
            }
        }
    }

    func testUpstreamPNGMapping() {
        let expected: [String: String] = [
            "Amap": "appicon-amap", "Basecamp": "appicon-basecamp", "Bilibili": "appicon-bilibili",
            "ChatGPT": "appicon-chatgpt", "Lazydocker": "appicon-docker", "Google Contacts": "appicon-google-contacts",
            "Google Maps": "appicon-google-maps", "Google Messages": "appicon-google-messages",
            "Google Photos": "appicon-google-photos", "HEY": "appicon-hey", "Netflix": "appicon-netflix",
            "Weibo": "appicon-weibo", "WhatsApp": "appicon-whatsapp", "X": "appicon-x", "YouTube": "appicon-youtube",
            "Zoom": "appicon-zoom", "Browser": "appicon-omarchy-browser", "Discord": "appicon-omarchy-discord",
            "Spotify": "appicon-omarchy-spotify", "Terminal": "appicon-omarchy-terminal",
            "Qwen": "appicon-omarchy-agent-qwen", "DeepSeek": "appicon-omarchy-agent-dsh"
        ]
        for (app, image) in expected { XCTAssertEqual(AppIconResolver.icon(app: app), .image(image), app) }
        XCTAssertEqual(AppIconResolver.bundledImageNames.count, expected.count)
    }

    func testFallbackGlyphsAreDistinct() {
        let glyphs = AppIconResolver.glyphCodepoints.values
        XCTAssertEqual(Set(glyphs).count, glyphs.count)
        XCTAssertEqual(AppIconResolver.icon(app: "Neovim"), .glyph("\u{E6AE}"))
        XCTAssertEqual(AppIconResolver.icon(app: "k9s"), .glyph("\u{F10FE}"))
    }

    func testCustomAppsGetAnInitialTileAndOtherRowsKeepTheirGlyph() {
        let apps = Self.stockApps(bundle: Bundle(for: Self.self), webApps: [WebPreset(name: "docs portal", url: "https://docs.example.org")],
                                  extensions: OmarchyMenuExtension(sections: ["Apps": [OmarchyMenuExtensionItem(icon: "\u{F01EE}", label: "Mail", action: "aerc"),
                                                                                        OmarchyMenuExtensionItem(icon: "", label: "Feeds", action: "newsboat")]]))
        XCTAssertEqual(AppIconResolver.icon(for: apps.first { $0.label == "docs portal" }!), .monogram("D"))
        XCTAssertEqual(AppIconResolver.icon(for: apps.first { $0.label == "Mail" }!), .glyph("\u{F01EE}"))
        XCTAssertEqual(AppIconResolver.icon(for: apps.first { $0.label == "Feeds" }!), .monogram("F"))
        XCTAssertEqual(AppIconResolver.icon(for: OmarchyMenuItem(id: "learn.hyprland", icon: "󰖲", label: "Hyprland")), .glyph("󰖲"))
        XCTAssertNil(AppIconResolver.icon(for: OmarchyMenuItem(id: "system.lock", label: "Lock")))
        XCTAssertEqual(AppIconResolver.monogram("  #42 club"), "4")
        XCTAssertEqual(AppIconResolver.monogram("…"), "?")
    }

    func testWebAppWindowsResolveByHost() {
        XCTAssertEqual(AppIconResolver.icon(webURL: "https://app.hey.com/imbox"), .image("appicon-hey"))
        XCTAssertEqual(AppIconResolver.icon(webURL: "https://www.youtube.com/watch?v=1"), .image("appicon-youtube"))
        XCTAssertEqual(AppIconResolver.icon(webURL: "https://launchpad.37signals.com"), .image("appicon-basecamp"))
        XCTAssertNil(AppIconResolver.icon(webURL: "https://notx.com"))
        XCTAssertNil(AppIconResolver.icon(webURL: nil))
        for app in StockWebApps.loadBundled(from: Bundle(for: Self.self)) {
            XCTAssertEqual(AppIconResolver.icon(webURL: app.url), AppIconResolver.known(app: app.name), app.name)
        }
    }
}
