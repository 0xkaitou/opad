import Foundation
import XCTest

final class OmarchyPortabilityTests: XCTestCase {
    // MARK: shell.json

    private let upstream46 = """
    {"version":1,
     "bar":{"background":"none","position":"top",
            "layout":{"left":["omarchy.menu","workspaces"],"center":["clock"],"right":["audio"],"tray":["custom/updates"]},
            "experimental":{"glow":true}},
     "dock":{"pinned":["files",{"id":"terminal","label":"Term"}],"position":"bottom","visibility":"autohide"},
     "idle":{"lock":600,"screensaver":150,"dpms":900},
     "plugins":[{"id":"elsewhen","cities":["Lisbon","Tokyo"]}],
     "elsewhen":{"cities":["Lisbon"]}}
    """

    private func object(_ data: Data) throws -> [String: Any] {
        try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    func testShellJSONWriteBackChangesOnlyOPadKeysAndKeepsEveryUnknownKey() throws {
        let raw = Data(upstream46.utf8)
        var bar = BarPreferences()
        bar.position = "bottom"
        bar.layout = BarZoneLayout(left: [.menu], center: [.clock], right: [.audio, .network])
        let owned = ShellJSON.Owned(bar: bar, dock: DockConfig(position: "left", visibility: "always", autohide: nil,
                                                               pinned: ["terminal", "browser"]),
                                    lockAfterMinutes: 5, screensaverSeconds: 300)
        let out = try object(try ShellJSON.merged(into: raw, owned))
        let before = try object(raw)

        // Untouched: plugins, elsewhen, version, the layout's tray, bar extras, idle.dpms.
        XCTAssertEqual(out["version"] as? Int, 1)
        XCTAssertEqual(NSArray(array: out["plugins"] as? [Any] ?? []), NSArray(array: before["plugins"] as? [Any] ?? []))
        XCTAssertEqual((out["elsewhen"] as? [String: Any])?["cities"] as? [String], ["Lisbon"])
        let outBar = try XCTUnwrap(out["bar"] as? [String: Any])
        XCTAssertEqual((outBar["experimental"] as? [String: Any])?["glow"] as? Bool, true)
        XCTAssertEqual(outBar["background"] as? String, "none", "a value OPad does not set stays")
        let layout = try XCTUnwrap(outBar["layout"] as? [String: Any])
        XCTAssertEqual(layout["tray"] as? [String], ["custom/updates"])
        XCTAssertEqual((out["idle"] as? [String: Any])?["dpms"] as? Int, 900)

        // Written: OPad's bar, dock and idle values.
        XCTAssertEqual(outBar["position"] as? String, "bottom")
        XCTAssertEqual(BarZoneLayout.parse(layout), bar.layout)
        let dock = try XCTUnwrap(out["dock"] as? [String: Any])
        XCTAssertEqual(dock["position"] as? String, "left")
        XCTAssertEqual(dock["visibility"] as? String, "always")
        let pinned = try XCTUnwrap(dock["pinned"] as? [Any])
        XCTAssertEqual((pinned[0] as? [String: Any])?["label"] as? String, "Term", "a kept pin keeps its object form")
        XCTAssertEqual(pinned[1] as? String, "browser")
        XCTAssertEqual((out["idle"] as? [String: Any])?["lock"] as? Int, 300)
        XCTAssertEqual((out["idle"] as? [String: Any])?["screensaver"] as? Int, 300)

        // Read back through the upstream reader: OPad sees what it wrote.
        let read = ShellJSON.apply(try ShellJSON.merged(into: raw, owned), to: Config())
        XCTAssertEqual(read.bar?.position, "bottom")
        XCTAssertEqual(read.dock?.pinned, ["terminal", "browser"])
        XCTAssertEqual(read.lock?.afterMinutes, 5)
    }

    func testShellJSONRoundTripWithNothingOwnedIsLossless() throws {
        let raw = Data(upstream46.utf8)
        let out = try ShellJSON.merged(into: raw, ShellJSON.Owned())
        XCTAssertEqual(NSDictionary(dictionary: try object(out)), NSDictionary(dictionary: try object(raw)))
        // And a second pass changes nothing.
        XCTAssertEqual(try ShellJSON.merged(into: out, ShellJSON.Owned()), out)
    }

    func testShellJSONStartsAVersionOneDocumentAndRefusesToOverwriteGarbage() throws {
        let fresh = try object(try ShellJSON.merged(into: nil, ShellJSON.Owned(lockAfterMinutes: 0)))
        XCTAssertEqual(fresh["version"] as? Int, 1)
        XCTAssertEqual((fresh["idle"] as? [String: Any])?["lock"] as? Int, 0)
        XCTAssertThrowsError(try ShellJSON.merged(into: Data("[1,2]".utf8), ShellJSON.Owned()))
        XCTAssertThrowsError(try ShellJSON.merged(into: Data("not json".utf8), ShellJSON.Owned()))
    }

    func testANewerShellJSONIsNoLongerShadowedByOPadConfig() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("portability-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let pad = dir.appendingPathComponent("omarchy-pad.json")
        let shell = dir.appendingPathComponent("shell.json")
        try Data(#"{"dock":{"position":"right","visibility":"always"},"bar":{"position":"top"}}"#.utf8).write(to: pad)
        try Data(#"{"version":1,"dock":{"position":"left"},"bar":{"background":"opaque"}}"#.utf8).write(to: shell)
        let fm = FileManager.default
        try fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -120)], ofItemAtPath: pad.path)
        try fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -10)], ofItemAtPath: shell.path)

        var c = ShellJSON.load(at: dir).config
        XCTAssertEqual(c.dock?.position, "left", "the later shell.json edit applies")
        XCTAssertEqual(c.dock?.visibility, "always", "a key shell.json does not set stays OPad's")
        XCTAssertEqual(c.bar?.position, "top")
        XCTAssertEqual(c.bar?.background, "opaque")

        try fm.setAttributes([.modificationDate: Date()], ofItemAtPath: pad.path)
        try fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -300)], ofItemAtPath: shell.path)
        c = ShellJSON.load(at: dir).config
        XCTAssertEqual(c.dock?.position, "right", "a later OPad change wins back")

        XCTAssertFalse(ShellJSON.shellWins(shellModified: nil, configModified: Date()))
        XCTAssertTrue(ShellJSON.shellWins(shellModified: Date(), configModified: nil))
    }

    // MARK: .desktop web apps

    func testWebAppDesktopEntryReadsOnlyOmarchyLaunchers() throws {
        let entry = """
        [Desktop Entry]
        Version=1.0
        Name=Chat
        Comment=Chat
        Exec=omarchy-launch-webapp https://chat.example.com/app?x=1
        Terminal=false
        Type=Application
        Icon=/home/user/.local/share/applications/icons/Chat.png
        StartupNotify=true

        [Desktop Action New]
        Name=Other
        Exec=other
        """
        let parsed = try XCTUnwrap(WebAppDesktopEntry.parse(entry))
        XCTAssertEqual(parsed.name, "Chat")
        XCTAssertEqual(parsed.url, "https://chat.example.com/app?x=1")
        XCTAssertEqual(parsed.icon, "/home/user/.local/share/applications/icons/Chat.png")
        XCTAssertEqual(WebAppDesktopEntry.parse(entry.replacingOccurrences(of: "https://chat.example.com/app?x=1",
                                                                            with: "\"https://chat.example.com/\""))?.url,
                       "https://chat.example.com/")
        XCTAssertNil(WebAppDesktopEntry.parse("[Desktop Entry]\nName=Files\nExec=nautilus --new-window\n"))
        XCTAssertNil(WebAppDesktopEntry.parse("[Desktop Entry]\nName=Bad\nExec=omarchy-launch-webapp file:///etc/passwd\n"))
    }

    func testWebAppDesktopEntrySerializesInOmarchyLayoutAndRoundTrips() throws {
        let app = WebAppDesktopEntry(name: "Mail", url: "https://mail.example.com/", icon: "Mail")
        let text = try app.serialized()
        XCTAssertEqual(text, """
        [Desktop Entry]
        Version=1.0
        Name=Mail
        Exec=omarchy-launch-webapp https://mail.example.com/
        Terminal=false
        Type=Application
        Icon=Mail
        StartupNotify=true
        StartupWMClass=chrome-mail.example.com__-Default

        """)
        XCTAssertEqual(WebAppDesktopEntry.parse(text), app)
        XCTAssertThrowsError(try WebAppDesktopEntry(name: "X\nExec=evil", url: "https://a.example.com", icon: nil).serialized())
        XCTAssertThrowsError(try WebAppDesktopEntry(name: "X", url: "https://a.example.com/$(rm)", icon: nil).serialized())
        XCTAssertThrowsError(try WebAppDesktopEntry(name: "X", url: "javascript:alert(1)", icon: nil).serialized())
    }

    func testPushSkipsAWebAppTheHostHasUnderAnotherNameOrURLSpelling() {
        XCTAssertEqual(WebAppDesktopEntry.normalizedURL("HTTPS://Chat.Example.com:443/"), "https://chat.example.com")
        XCTAssertEqual(WebAppDesktopEntry.normalizedURL("https://chat.example.com/app/#inbox"), "https://chat.example.com/app")
        XCTAssertEqual(WebAppDesktopEntry.normalizedURL("https://chat.example.com/app?x=1"), "https://chat.example.com/app?x=1")
        XCTAssertNotEqual(WebAppDesktopEntry.normalizedURL("http://chat.example.com:8080/"), WebAppDesktopEntry.normalizedURL("http://chat.example.com/"))

        let apps = [
            WebAppDesktopEntry(name: "Chat", url: "https://chat.example.com/", icon: nil),          // host has it as "Team Chat"
            WebAppDesktopEntry(name: "Mail", url: "https://mail.example.com/", icon: nil),          // host has Mail.desktop
            WebAppDesktopEntry(name: "Docs", url: "https://docs.example.com/", icon: nil),          // new
            WebAppDesktopEntry(name: "Docs Again", url: "https://DOCS.example.com", icon: nil),     // same URL twice in OPad
            WebAppDesktopEntry(name: "Docs", url: "https://other.example.com/", icon: nil),         // same file name twice
        ]
        let missing = WebAppDesktopEntry.missing(apps, hostFiles: ["Mail.desktop", "Team Chat.desktop"],
                                                 hostURLs: ["https://Chat.example.com"])
        XCTAssertEqual(missing.map(\.name), ["Docs"])
        XCTAssertEqual(missing.first?.url, "https://docs.example.com/")
    }

    func testWebAppFileNamesRejectPathTraversal() throws {
        XCTAssertEqual(try WebAppDesktopEntry.fileName(for: "Chat App"), "Chat App.desktop")
        for bad in ["../evil", "a/b", "..", ".hidden", "", "  ", "a\\b", "x\u{0}y", "line\nbreak"] {
            XCTAssertThrowsError(try WebAppDesktopEntry.fileName(for: bad), "\(bad.debugDescription) must be refused")
        }
        let command = WebAppDesktopEntry(name: "It's", url: "https://a.example.com/", icon: nil).installCommand()
        XCTAssertEqual(command, #"'omarchy-webapp-install' 'It'\''s' 'https://a.example.com/' ''"#,
                       "an empty icon lets the installer fetch the site's icon; a guessed URL that 404s makes it exit 1")
        XCTAssertFalse(command.contains("apple-touch-icon"))
    }

    func testFallbackLauncherIsInOmarchy46FormAndKeepsPercentEscapes() throws {
        // Exec escapes a literal % as %%, and reading it back gives the URL OPad had.
        let encoded = WebAppDesktopEntry(name: "Docs", url: "https://docs.example.com/hello%20world", icon: nil)
        let text = try encoded.serialized()
        XCTAssertTrue(text.contains("Exec=omarchy-launch-webapp https://docs.example.com/hello%%20world\n"), text)
        XCTAssertEqual(WebAppDesktopEntry.parse(text)?.url, "https://docs.example.com/hello%20world")
        XCTAssertEqual(WebAppDesktopEntry.parse("[Desktop Entry]\nName=H\nExec=omarchy-launch-webapp https://h.example.com/hello%%20world\n")?.url,
                       "https://h.example.com/hello%20world")

        // Chromium's --app window class, so the dock ties the running window to the launcher.
        XCTAssertEqual(WebAppDesktopEntry.startupWMClass(for: "https://Chat.Example.com"), "chrome-chat.example.com__-Default")
        XCTAssertEqual(WebAppDesktopEntry.startupWMClass(for: "https://chat.example.com/"), "chrome-chat.example.com__-Default")
        XCTAssertEqual(WebAppDesktopEntry.startupWMClass(for: "https://app.example.com/team/inbox?x=1"),
                       "chrome-app.example.com__team_inbox-Default")
        XCTAssertTrue(text.contains("StartupWMClass=chrome-docs.example.com__hello%20world-Default\n"), text)

        // No icon of its own: a safe lowercase slug, never the raw name.
        XCTAssertTrue(try WebAppDesktopEntry(name: "My Chat App", url: "https://c.example.com/", icon: nil).serialized()
            .contains("\nIcon=my-chat-app\n"))
        XCTAssertEqual(WebAppDesktopEntry.iconSlug("../Évil $(x)"), "vil-x")
        XCTAssertEqual(WebAppDesktopEntry.iconSlug("!!!"), "web-app")
        XCTAssertEqual(WebAppDesktopEntry.fileMode, 0o755)
    }

    // MARK: Themes

    func testThemePathsTry46FirstThenFallBackTo3x() {
        XCTAssertEqual(OmarchyHostPaths.colorsCandidates(custom: nil),
                       ["~/.local/state/omarchy/current/theme/colors.toml", "~/.config/omarchy/current/theme/colors.toml"])
        XCTAssertEqual(OmarchyHostPaths.backgroundCandidates(custom: "~/.config/omarchy/current/background"),
                       ["~/.local/state/omarchy/current/background", "~/.config/omarchy/current/background"],
                       "the old stock default saved in a config is not a customisation")
        XCTAssertEqual(OmarchyHostPaths.colorsCandidates(custom: "~/themes/mine.toml"), ["~/themes/mine.toml"])
        XCTAssertEqual(OmarchyHostPaths.themeNameCandidates.first, "~/.local/state/omarchy/current/theme.name")
        XCTAssertEqual(OmarchyHostPaths.sftp("~/.config/omarchy/shell.json"), ".config/omarchy/shell.json")
        XCTAssertEqual(Host.stockColorsPath, "~/.local/state/omarchy/current/theme/colors.toml")
    }

    func testThemeSlugAndApplyCommandAreSafe() {
        XCTAssertEqual(OmarchyHostPaths.themeSlug("Tokyo Night"), "tokyo-night")
        XCTAssertEqual(OmarchyHostPaths.themeSlug("  Rosé Pine!! "), "ros-pine")
        XCTAssertEqual(OmarchyHostPaths.themeSlug("../../etc"), "etc")
        XCTAssertEqual(OmarchyHostPaths.themeSlug("$(x)"), "x")
        XCTAssertEqual(OmarchyHostPaths.themeSlug("!!!"), "opad-theme")
        XCTAssertTrue(OmarchyHostPaths.themeSetCommand("Tokyo Night").hasSuffix(#"omarchy-theme-set '\''tokyo-night'\'''"#))
    }

    // MARK: Host commands over a non-interactive SSH exec

    func testHostCommandsBootstrapTheDesktopSessionEnvironment() {
        let prelude = OmarchyHostPaths.environmentPrelude
        for line in [
            #"export OMARCHY_PATH="${OMARCHY_PATH:-$([ -d "$HOME/.local/share/omarchy" ] && printf %s "$HOME/.local/share/omarchy" || printf %s /usr/share/omarchy)}""#,
            #"export XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}""#,
            #"export PATH="$OMARCHY_PATH/bin:/usr/local/bin:/usr/bin:$PATH""#,
        ] {
            XCTAssertTrue(prelude.components(separatedBy: "\n").contains(line), "missing: \(line)")
        }
        // WAYLAND_DISPLAY: the first wayland-* socket that is not a .lock; Hyprland: the instance with .socket.sock.
        XCTAssertTrue(prelude.contains(#""$XDG_RUNTIME_DIR"/wayland-*"#))
        XCTAssertTrue(prelude.contains("*.lock) continue"))
        XCTAssertTrue(prelude.contains(#"export WAYLAND_DISPLAY="${s##*/}""#))
        XCTAssertTrue(prelude.contains(#""$XDG_RUNTIME_DIR"/hypr/*/"#))
        XCTAssertTrue(prelude.contains(#"[ -S "${d}.socket.sock" ]"#))
        XCTAssertTrue(prelude.contains(#"export HYPRLAND_INSTANCE_SIGNATURE="${d##*/}""#))
        XCTAssertFalse(prelude.contains("'"), "the prelude goes inside one single-quoted sh -c argument")

        let set = OmarchyHostPaths.themeSetCommand("Tokyo Night")
        XCTAssertTrue(set.hasPrefix("sh -c 'export OMARCHY_PATH="))
        XCTAssertTrue(set.contains("export PATH="), "omarchy-theme-set is found through $OMARCHY_PATH/bin")
        XCTAssertTrue(OmarchyHostPaths.webAppInstallerProbe.hasPrefix("sh -c 'export OMARCHY_PATH="))
        XCTAssertTrue(OmarchyHostPaths.webAppInstallerProbe.hasSuffix("command -v omarchy-webapp-install'"))
        XCTAssertTrue(OmarchyHostPaths.hostScript("echo 'a b'").hasSuffix(#"echo '\''a b'\'''"#),
                      "a quote in the body cannot end the sh -c argument")
    }

    func testAStockThemeTheHostShipsIsSetNotCopiedIntoUserThemes() {
        XCTAssertEqual(OmarchyHostPaths.hostSlug(themeID: "builtin:tokyo-night", name: "Tokyo Night"), "tokyo-night")
        XCTAssertEqual(OmarchyHostPaths.hostSlug(themeID: "builtin:catppuccin-latte", name: "Catppuccin Latte"), "catppuccin-latte")
        XCTAssertEqual(OmarchyHostPaths.hostSlug(themeID: "user:mine", name: "Tokyo Night (Imported)"), "tokyo-night-imported")

        let probe = OmarchyHostPaths.themePresenceCommand("tokyo-night")
        XCTAssertTrue(probe.contains(#"[ -d "$OMARCHY_PATH/themes/"'\''tokyo-night'\'' ]; then echo stock"#), probe)
        XCTAssertTrue(probe.contains(#"[ -d "$HOME/.config/omarchy/themes/"'\''tokyo-night'\'' ]; then echo user"#), probe)

        XCTAssertEqual(HostThemePresence.parse("stock\n"), .stock)
        XCTAssertEqual(HostThemePresence.parse(" user "), .user)
        XCTAssertEqual(HostThemePresence.parse("none\n"), HostThemePresence.none)
        XCTAssertEqual(HostThemePresence.parse("garbage"), HostThemePresence.none)

        XCTAssertFalse(HostThemePresence.shouldPush(themeID: "builtin:tokyo-night", presence: .stock))
        XCTAssertFalse(HostThemePresence.shouldPush(themeID: "builtin:tokyo-night", presence: .user))
        XCTAssertTrue(HostThemePresence.shouldPush(themeID: "builtin:tokyo-night", presence: HostThemePresence.none),
                      "a host without it gets a copy")
        XCTAssertFalse(HostThemePresence.shouldPush(themeID: "host:Work", presence: .user))
        for presence in [HostThemePresence.stock, .user, HostThemePresence.none] {
            XCTAssertTrue(HostThemePresence.shouldPush(themeID: "user:mine", presence: presence), "OPad's own themes always go over")
        }
    }

    func testHostCommandsFailOnlyOnANonzeroExitAndCarryStderr() throws {
        XCTAssertNoThrow(try HostCommandFailure.check("omarchy-theme-set", exitCode: 0, stderr: "warning: daemon restarted\n"),
                         "stderr chatter on success is not a failure")
        XCTAssertThrowsError(try HostCommandFailure.check("omarchy-theme-set", exitCode: 127,
                                                          stderr: "sh: 1: omarchy-theme-set: not found\n")) { error in
            XCTAssertEqual(error as? HostCommandFailure, HostCommandFailure(what: "omarchy-theme-set", exitCode: 127,
                                                                            stderr: "sh: 1: omarchy-theme-set: not found\n"))
            XCTAssertEqual(error.localizedDescription, "omarchy-theme-set exited with status 127: sh: 1: omarchy-theme-set: not found")
        }
        XCTAssertEqual(HostCommandFailure(what: "Theme check", exitCode: 1, stderr: "").localizedDescription,
                       "Theme check exited with status 1")
    }

    func testWallpaperIsNamedByItsBytesNotGuessedAsJPEG() {
        let webp = Data("RIFF".utf8) + Data([0x24, 0x00, 0x00, 0x00]) + Data("WEBPVP8 ".utf8)
        let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 13])
        let jpeg = Data([0xFF, 0xD8, 0xFF, 0xE0, 0, 16, 0x4A, 0x46, 0x49, 0x46, 0, 1])
        let heic = Data([0, 0, 0, 24]) + Data("ftypheic".utf8)
        XCTAssertEqual(OmarchyWallpaper.fileName(for: webp), "opad-background.webp", "WebP is never named .jpg")
        XCTAssertEqual(OmarchyWallpaper.fileName(for: png), "opad-background.png")
        XCTAssertEqual(OmarchyWallpaper.fileName(for: jpeg), "opad-background.jpg")
        XCTAssertEqual(OmarchyWallpaper.fileName(for: heic), "opad-background.heic")
        XCTAssertEqual(OmarchyWallpaper.fileName(for: webp, sourceName: "1-road.jpg"), "opad-background.webp", "the bytes win")
        XCTAssertEqual(OmarchyWallpaper.fileName(for: Data("????".utf8), sourceName: "x.JPEG"), "opad-background.jpg")
        XCTAssertNil(OmarchyWallpaper.fileName(for: Data("not an image".utf8), sourceName: "background"))
        XCTAssertNil(OmarchyWallpaper.fileName(for: Data()))
        XCTAssertNil(OmarchyWallpaper.imageExtension(Data("RIFF\0\0\0\0WAVE".utf8)), "a RIFF that is not WebP")
    }

    func testColorsTomlExportReadsBackAsTheSamePalette() throws {
        let source = """
        accent = "#7aa2f7"
        cursor = "#c0caf5"
        foreground = "#a9b1d6"
        background = "#1a1b26"
        selection_foreground = "#c0caf5"
        selection_background = "#33467c"
        """ + "\n" + (0..<16).map { "color\($0) = \"#\(String(format: "%06x", 0x101010 * ($0 % 15) + 0x050505))\"" }.joined(separator: "\n")
        let palette = try OmarchyPalette(source)
        let exported = OmarchyThemeExport.colorsTOML(palette)
        let again = try OmarchyPalette(exported)
        XCTAssertEqual(again, palette)
        XCTAssertTrue(exported.hasPrefix("accent = \"#7aa2f7\"\n"))
        XCTAssertTrue(exported.contains("color15 = "))
    }

    // MARK: Sketchpad SVG and the bundle

    func testSketchSVGWritesOneVectorPathPerStroke() {
        let svg = SketchSVG.document(width: 200, height: 100, background: 0xffffff, strokes: [
            SketchStroke(points: [.init(x: 10, y: 10, width: 2), .init(x: 50.256, y: 20, width: 4)],
                         red: 1, green: 0, blue: 0, alpha: 1),
            SketchStroke(points: [.init(x: 5, y: 5, width: 6)], red: 0, green: 0, blue: 1, alpha: 0.5),
            SketchStroke(points: [], red: 0, green: 0, blue: 0, alpha: 1),
        ])
        XCTAssertTrue(svg.hasPrefix("<?xml"))
        XCTAssertTrue(svg.contains(#"viewBox="0 0 200 100""#))
        XCTAssertTrue(svg.contains(##"<rect width="100%" height="100%" fill="#ffffff"/>"##))
        XCTAssertTrue(svg.contains(##"<path d="M10 10 L50.26 20" fill="none" stroke="#ff0000" stroke-width="3""##))
        XCTAssertTrue(svg.contains(##"<circle cx="5" cy="5" r="3" fill="#0000ff" fill-opacity="0.5"/>"##))
        XCTAssertEqual(svg.components(separatedBy: "<path").count - 1, 1)
        XCTAssertTrue(svg.hasSuffix("</svg>\n"))
        XCTAssertNotNil(XMLParser(data: Data(svg.utf8)).parse() ? 1 : nil, "well-formed XML")
    }

    func testPortableBundleLaysOutAHomeTreeAndDropsUnsafeNames() throws {
        let files = OmarchyBundle.files(
            shellJSON: Data("{}".utf8),
            themes: [(name: "My Theme", colors: "accent = \"#000000\"\n", background: (name: "wall.png", data: Data([1])))],
            webApps: [WebAppDesktopEntry(name: "Chat", url: "https://chat.example.com/", icon: nil),
                      WebAppDesktopEntry(name: "../x", url: "https://x.example.com/", icon: nil)],
            notes: [(name: "todo.md", text: "# Todo"), (name: "../escape.md", text: "x")],
            sketches: [(name: "Sketch-2026-12-08.svg", data: Data("<svg/>".utf8)), (name: "../Sketch-x.svg", data: Data()),
                       (name: "Sketch-2026-12-08.png", data: Data([1])), (name: "other.svg", data: Data())])
        XCTAssertEqual(files.map(\.path), [
            ".config/omarchy/shell.json",
            ".config/omarchy/themes/my-theme/colors.toml",
            ".config/omarchy/themes/my-theme/backgrounds/wall.png",
            ".local/share/applications/Chat.desktop",
            "Notes/todo.md",
            "Notes/Sketches/Sketch-2026-12-08.svg",
        ], "Sketchpad SVGs go where Push puts them; other files and unsafe names stay out")
        XCTAssertEqual(files.last?.data, Data("<svg/>".utf8))
        XCTAssertTrue(OmarchyBundle.isSketchSVG("Sketch-a.SVG"))
        XCTAssertFalse(OmarchyBundle.isSketchSVG("sketch-a.svg"))
    }
}

final class OmarchySyncMenuTests: XCTestCase {
    func testSetupMenuOffersTheFourSyncSteps() {
        let ctx = OmarchyMenuContext(webApps: [], tuiApps: [], themes: [], activeThemeID: "builtin:tokyo-night", showsHeaders: true, animationsEnabled: true, barHidden: false, telemetryEnabled: false, waybarImportEnabled: false, scratchpadVisible: false, monocleActive: false, followFocus: false, fontFamily: .menlo, fontSizeDelta: 0, leader: .option, activeHostName: nil, customWidgets: [], extensions: nil)
        let root = OmarchyMenuCatalog.buildRoot(context: ctx)
        let setup = (root.children ?? []).first { $0.id == "root.setup" }
        let sync = setup?.children?.first { $0.id == "setup.omarchySync" }
        XCTAssertEqual(sync?.label, "Omarchy Sync")
        XCTAssertEqual(sync?.children?.map(\.label), ["Pull from Host", "Push to Host", "Apply Theme on Host", "Export Bundle"])
        XCTAssertTrue(sync?.aliases.contains("portability") ?? false, "the old long name still finds it")
        XCTAssertTrue(sync?.children?.last?.aliases.contains("portable") ?? false)
        XCTAssertEqual(sync?.children?.compactMap(\.action), OmarchySyncStep.allCases.map { .omarchySync($0) })
    }
}

/// P0-1: a full Omarchy 4.6 shell.json survives Pull -> edit in OPad -> Push with nothing lost.
final class ShellJSONLosslessTests: XCTestCase {
    static let omarchy46 = #"""
    {
      "version": 1,
      "bar": {
        "position": "top",
        "background": "opaque",
        "layout": {
          "left": ["omarchy.menu", "omarchy.workspaces"],
          "centerBegin": ["omarchy.indicators"],
          "center": [{"id": "omarchy.clock", "format": "%A %H:%M", "formatAlt": "%d %B W%V %Y", "verticalFormat": "%H\n%M"}],
          "centerEnd": [
            {"id": "omarchy.elsewhen", "cities": ["Lisbon", "New York", "Tokyo", "Sydney", "Nairobi"]},
            {"id": "omarchy.weather", "units": "metric"},
            "omarchy.system-update"
          ],
          "right": ["omarchy.tray", "omarchy.keyboard-layout", "omarchy.agents", "omarchy.bluetooth", "omarchy.audio",
                    "omarchy.network", "omarchy.cpu", "omarchy.power", "omarchy.notifications"],
          "tray": []
        }
      },
      "dock": {
        "position": "bottom",
        "visibility": "always",
        "pinned": ["folio", "chromium", "foot", "omacalc", "omawrite", {"id": "x", "url": "https://x.example/"}, "youtube"]
      },
      "idle": {"screensaver": 150, "lock": 300, "dpms": 330},
      "plugins": [{"id": "elsewhen", "enabled": true}, {"id": "weather", "enabled": true}]
    }
    """#

    private func object(_ data: Data) throws -> [String: Any] {
        try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    func testFullOmarchy46ShellJSONLosesNothingAcrossPullEditPush() throws {
        let raw = Data(Self.omarchy46.utf8)
        let before = try object(raw)

        // Pull: OPad reads what it understands.
        let pulled = ShellJSON.apply(raw, to: Config())
        // Push with nothing edited: byte-for-byte the same JSON value.
        let same = try object(try ShellJSON.merged(into: raw, ShellJSON.Owned(bar: pulled.bar, dock: pulled.dock,
                                                                                lockAfterMinutes: pulled.lock?.afterMinutes,
                                                                                screensaverSeconds: 150)))
        XCTAssertEqual(NSDictionary(dictionary: same), NSDictionary(dictionary: before), "an unedited round trip is lossless")

        // Edit in OPad: bar to the bottom, dock to the left, pin Notes, drop the network module.
        var bar = try XCTUnwrap(pulled.bar)
        bar.position = "bottom"
        var layout = try XCTUnwrap(bar.layout)
        layout.right.removeAll { $0 == .network }
        bar.layout = layout
        var dock = try XCTUnwrap(pulled.dock)
        dock.position = "left"
        dock.pinned = (dock.pinned ?? []) + ["notes"]
        let out = try object(try ShellJSON.merged(into: raw, ShellJSON.Owned(bar: bar, dock: dock, lockAfterMinutes: 5,
                                                                               screensaverSeconds: 150)))

        XCTAssertEqual(out["version"] as? Int, 1)
        XCTAssertEqual(NSArray(array: out["plugins"] as? [Any] ?? []), NSArray(array: before["plugins"] as? [Any] ?? []))
        let outBar = try XCTUnwrap(out["bar"] as? [String: Any])
        let beforeLayout = try XCTUnwrap((before["bar"] as? [String: Any])?["layout"] as? [String: Any])
        let outLayout = try XCTUnwrap(outBar["layout"] as? [String: Any])
        XCTAssertEqual(outBar["position"] as? String, "bottom")
        XCTAssertEqual(outBar["background"] as? String, "opaque")
        XCTAssertEqual(outLayout["tray"] as? [Any] as NSArray?, [] as NSArray)
        // The clock keeps format / formatAlt / verticalFormat; centerEnd is untouched module for module.
        XCTAssertEqual(NSArray(array: outLayout["center"] as? [Any] ?? []), NSArray(array: beforeLayout["center"] as? [Any] ?? []))
        XCTAssertEqual(NSArray(array: outLayout["centerEnd"] as? [Any] ?? []), NSArray(array: beforeLayout["centerEnd"] as? [Any] ?? []))
        XCTAssertEqual(NSArray(array: outLayout["left"] as? [Any] ?? []), NSArray(array: beforeLayout["left"] as? [Any] ?? []))
        XCTAssertEqual(NSArray(array: outLayout["centerBegin"] as? [Any] ?? []), NSArray(array: beforeLayout["centerBegin"] as? [Any] ?? []))
        // Right: 8 of 9 in place; only the module removed in OPad is gone.
        XCTAssertEqual(outLayout["right"] as? [String], ["omarchy.tray", "omarchy.keyboard-layout", "omarchy.agents", "omarchy.bluetooth",
                                                         "omarchy.audio", "omarchy.cpu", "omarchy.power", "omarchy.notifications"])
        // Dock: every Linux pin stays, in place and in its own form; Notes is added.
        let outDock = try XCTUnwrap(out["dock"] as? [String: Any])
        XCTAssertEqual(outDock["position"] as? String, "left")
        XCTAssertEqual(outDock["visibility"] as? String, "always")
        let pinned = try XCTUnwrap(outDock["pinned"] as? [Any])
        let beforePinned = try XCTUnwrap((before["dock"] as? [String: Any])?["pinned"] as? [Any])
        XCTAssertEqual(NSArray(array: Array(pinned.prefix(beforePinned.count))), NSArray(array: beforePinned))
        XCTAssertEqual(pinned.last as? String, "notes")
        // Idle: lock written, screensaver and dpms kept.
        XCTAssertEqual(NSDictionary(dictionary: out["idle"] as? [String: Any] ?? [:]),
                       NSDictionary(dictionary: ["screensaver": 150, "lock": 300, "dpms": 330]))
        // Every top-level and bar key from before is still there.
        XCTAssertTrue(Set(before.keys).isSubset(of: Set(out.keys)))
        XCTAssertTrue(Set((before["bar"] as? [String: Any] ?? [:]).keys).isSubset(of: Set(outBar.keys)))
        XCTAssertTrue(Set(beforeLayout.keys).isSubset(of: Set(outLayout.keys)))
    }

    func testAModuleOPadMovesKeepsItsHostPropertiesAndAPinOPadRemovesGoesOnlyIfItIsOPads() throws {
        let raw = Data(Self.omarchy46.utf8)
        var layout = try XCTUnwrap(ShellJSON.apply(raw, to: Config()).bar?.layout)
        layout.center = []
        layout.left.append(.clock)
        var bar = BarPreferences(); bar.layout = layout
        let out = try object(try ShellJSON.merged(into: raw, ShellJSON.Owned(bar: bar)))
        let outLayout = try XCTUnwrap((out["bar"] as? [String: Any])?["layout"] as? [String: Any])
        let clock = try XCTUnwrap((outLayout["left"] as? [Any])?.last as? [String: Any])
        XCTAssertEqual(clock["formatAlt"] as? String, "%d %B W%V %Y")
        XCTAssertEqual((outLayout["center"] as? [Any])?.count, 0)

        let withTerminal = Data(Self.omarchy46.replacingOccurrences(of: #""folio", "chromium""#, with: #""folio", "terminal", "chromium""#).utf8)
        let dock = DockConfig(position: nil, visibility: nil, autohide: nil, pinned: ["folio", "chromium"])
        let pinned = try XCTUnwrap(((try object(try ShellJSON.merged(into: withTerminal, ShellJSON.Owned(dock: dock))))["dock"] as? [String: Any])?["pinned"] as? [Any])
        XCTAssertFalse(pinned.contains { ($0 as? String) == "terminal" }, "an OPad kind unpinned in OPad is unpinned on the host")
        XCTAssertEqual(pinned.compactMap { $0 as? String }, ["folio", "chromium", "foot", "omacalc", "omawrite", "youtube"])
    }

    // MARK: Omarchy Sync feedback and notes

    func testSyncFeedbackSaysWhatRunsAndWhatChanged() {
        typealias F = OmarchySyncFeedback
        XCTAssertEqual(F.progress(.push, host: "box"), "Pushing to box…")
        XCTAssertEqual(F.progress(.pull, host: "box"), "Pulling from box…")
        XCTAssertEqual(F.progress(.apply(theme: "Kanagawa"), host: "box"), "Applying Kanagawa on box…")
        XCTAssertEqual(F.title(.push, host: "box"), "Pushed to box")
        XCTAssertEqual(F.title(.pull, host: "box"), "Pulled from box")
        XCTAssertEqual(F.title(.apply(theme: "Kanagawa"), host: "box"), "Applied on box")
        XCTAssertEqual(F.failureTitle(.push, host: "box"), "Push to box failed")
        XCTAssertEqual(F.body(["shell.json", "theme Kanagawa", "2 web apps", "3 notes", "1 sketch"]),
                       "shell.json · theme Kanagawa · 2 web apps · 3 notes · 1 sketch")
        XCTAssertEqual(F.body([]), "Everything already up to date")
        XCTAssertEqual(F.count(1, "note", "notes"), "1 note")
        XCTAssertEqual(F.count(3, "note", "notes"), "3 notes")
        // A progress line gets the bar's long in-progress lifetime; it is cleared when the step ends.
        XCTAssertEqual(BarNotice.lifetime(for: F.progress(.push, host: "box")), BarNotice.inProgress)
    }

    func testIPadCopyNamesRoundTrip() {
        XCTAssertEqual(OmarchyNoteSync.ipadCopyName("My Note.md"), "My Note-ipad.md")
        XCTAssertEqual(OmarchyNoteSync.ipadCopyName("todo.MD"), "todo-ipad.md")
        XCTAssertEqual(OmarchyNoteSync.ipadCopyOriginal("My Note-ipad.md"), "My Note.md")
        XCTAssertNil(OmarchyNoteSync.ipadCopyOriginal("My Note.md"))
        XCTAssertNil(OmarchyNoteSync.ipadCopyOriginal("-ipad.md"))
    }

    func testPushNeverWritesOverAHostNoteChangedSinceTheLastSync() {
        let mine = Data("ipad edit".utf8), theirs = Data("host edit".utf8), synced = Data("synced".utf8)
        let base = OmarchyNoteSync.digest(synced)
        XCTAssertEqual(OmarchyNoteSync.pushTarget(name: "a.md", local: mine, host: nil, base: nil, hostCopy: nil), .write)
        XCTAssertEqual(OmarchyNoteSync.pushTarget(name: "a.md", local: mine, host: mine, base: nil, hostCopy: nil), .skip)
        // The host still holds what was synced: OPad's edit goes over it.
        XCTAssertEqual(OmarchyNoteSync.pushTarget(name: "a.md", local: mine, host: synced, base: base, hostCopy: nil), .write)
        // Both changed, or nothing is known about the host's copy: beside it, never over it.
        XCTAssertEqual(OmarchyNoteSync.pushTarget(name: "a.md", local: mine, host: theirs, base: base, hostCopy: nil), .copy("a-ipad.md"))
        XCTAssertEqual(OmarchyNoteSync.pushTarget(name: "a.md", local: mine, host: theirs, base: nil, hostCopy: nil), .copy("a-ipad.md"))
        XCTAssertEqual(OmarchyNoteSync.pushTarget(name: "a.md", local: mine, host: theirs, base: nil, hostCopy: mine), .skip)
    }

    func testPullTakesAHostEditOnlyWhenOPadsNoteIsUnchanged() {
        let mine = Data("ipad edit".utf8), theirs = Data("host edit".utf8), synced = Data("synced".utf8)
        let base = OmarchyNoteSync.digest(synced)
        XCTAssertEqual(OmarchyNoteSync.pullTarget(host: theirs, local: nil, base: nil, beside: nil), .write)
        XCTAssertEqual(OmarchyNoteSync.pullTarget(host: theirs, local: theirs, base: nil, beside: nil), .skip)
        XCTAssertEqual(OmarchyNoteSync.pullTarget(host: theirs, local: synced, base: base, beside: nil), .write)
        XCTAssertEqual(OmarchyNoteSync.pullTarget(host: theirs, local: mine, base: base, beside: nil), .beside)
        XCTAssertEqual(OmarchyNoteSync.pullTarget(host: theirs, local: mine, base: base, beside: theirs), .skip)
    }
}
