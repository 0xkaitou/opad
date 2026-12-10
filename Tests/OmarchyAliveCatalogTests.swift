import XCTest

final class OmarchyAliveCatalogTests: XCTestCase {
    func testStockWebAppsBundleContainsExact19UpstreamHTTPSApps() {
        let bundled = StockWebApps.loadBundled(from: Bundle(for: Self.self))
        XCTAssertEqual(bundled.count, 21)
        let expectedNames = [
            "ChatGPT", "DeepSeek", "Discord", "Google Contacts", "Google Maps",
            "Google Messages", "Google Photos", "HEY", "Netflix", "Spotify",
            "WhatsApp", "X", "YouTube", "Zoom", "Basecamp", "Qwen", "Amap", "Bilibili", "Weibo",
            "GeForce NOW", "Xbox Cloud Gaming"
        ]
        XCTAssertEqual(bundled.map(\.name), expectedNames)
        XCTAssertTrue(bundled.allSatisfy { StockWebApps.isHTTPS($0.url) })
        XCTAssertEqual(bundled.first { $0.name == "HEY" }?.url, "https://app.hey.com")
        XCTAssertEqual(bundled.first { $0.name == "Zoom" }?.url, "https://zoom.us/signin")
        XCTAssertEqual(bundled.first { $0.name == "GeForce NOW" }?.url, "https://play.geforcenow.com")
        XCTAssertEqual(bundled.first { $0.name == "Xbox Cloud Gaming" }?.url, "https://www.xbox.com/play")

        // User override replaces by entry name; removals filter out.
        let custom = [
            WebPreset(name: "ChatGPT", url: "https://chat.openai.com"),
            WebPreset(name: "Docs", url: "https://docs.example.org")
        ]
        let merged = StockWebApps.merged(stock: bundled, userApps: custom, removed: ["Weibo"])
        XCTAssertEqual(merged.count, 21)
        XCTAssertEqual(merged.first { $0.name == "ChatGPT" }?.url, "https://chat.openai.com")
        XCTAssertFalse(merged.contains { $0.name == "Weibo" })
        XCTAssertTrue(merged.contains { $0.name == "Docs" })
    }

    func testTUIAppCatalogCommandBuilderAndExitDisposition() {
        let stock = TUIAppCatalog.loadBundled(from: Bundle(for: Self.self))
        XCTAssertEqual(stock.first?.name, "Activity Monitor")
        XCTAssertEqual(stock.first?.command, "btop")
        XCTAssertEqual(stock.first?.appID, "org.omarchy.btop")
        for expected in ["nvim", "lazygit", "lazydocker", "yazi", "htop", "k9s"] {
            XCTAssertTrue(stock.contains { $0.command == expected }, "Missing curated TUI: \(expected)")
        }
        XCTAssertTrue(stock.contains { $0.name == "Fastfetch" && $0.command.contains("fastfetch") })

        XCTAssertEqual(TUICommandBuilder.appID(for: "FOO=1 /usr/bin/lazygit --path ."), "org.omarchy.lazygit")
        XCTAssertEqual(TUICommandBuilder.loginExecCommand(for: "btop"), "sh -lc 'btop'")
        XCTAssertEqual(TUICommandBuilder.loginExecCommand(for: "echo 'hi'"), "sh -lc 'echo '\"'\"'hi'\"'\"''")

        XCTAssertEqual(TUIExitDisposition.evaluate(exitCode: 0, elapsedSeconds: 0.1), .autoClose)
        XCTAssertEqual(TUIExitDisposition.evaluate(exitCode: 0, elapsedSeconds: 42.0), .autoClose)
        XCTAssertEqual(TUIExitDisposition.evaluate(exitCode: 127, elapsedSeconds: 0.3), .keepOpenWithError(exitCode: 127))
        XCTAssertEqual(TUIExitDisposition.evaluate(exitCode: 130, elapsedSeconds: 5.0), .autoClose)
    }

    func testDesktopTUILaunchOrFocusAndCloseByID() {
        var desk = Desktop(config: Config(workspaces: [[.terminal]]))
        let bounds = CGRect(origin: .zero, size: ShellGeometry.areaSize(for: CGSize(width: 1194, height: 834), quickKeys: false))
        let tui = Tile(kind: .terminal, address: "u@h:22", tuiCommand: "lazygit", tuiAppID: "org.omarchy.lazygit", tuiTitle: "Lazygit")
        XCTAssertTrue(desk.spaces[2].add(tui, in: bounds))

        let found = desk.findTUITile(appID: "org.omarchy.lazygit", hostID: "u@h:22")
        XCTAssertEqual(found?.workspace, 2)
        XCTAssertEqual(found?.isScratchpad, false)
        XCTAssertEqual(found?.tile.id, tui.id)

        XCTAssertTrue(desk.closeTile(id: tui.id))
        XCTAssertNil(desk.findTUITile(appID: "org.omarchy.lazygit"))
        XCTAssertNil(desk.spaces[2].root)
    }

    func testOmarchyMenuHierarchyNavigationBreadcrumbsAndExtensions() throws {
        let extJSONC = """
        {
          // Upstream omarchy-menu.jsonc extension
          "provider": "ignored-off-host",
          "Apps": [
            {
              "icon": "󰈸",
              "label": "Deploy Dashboard",
              "action": "deploy-tui",
              "aliases": ["ship", "prod"],
              "description": "Live release monitor",
              "when": "ignored"
            }
          ],
          "items": [
            { "label": "Quick Status", "action": "status-cmd" }
          ]
        }
        """
        let ext = try OmarchyMenuExtension.parse(jsonc: extJSONC)
        let webApps = StockWebApps.loadBundled(from: Bundle(for: Self.self))
        let tuiApps = TUIAppCatalog.loadBundled(from: Bundle(for: Self.self))
        let context = OmarchyMenuContext(
            webApps: webApps,
            tuiApps: tuiApps,
            themes: [
                .init(id: "builtin:tokyo-night", name: "Tokyo Night"),
                .init(id: "builtin:gruvbox", name: "Gruvbox")
            ],
            activeThemeID: "builtin:tokyo-night",
            showsHeaders: false,
            animationsEnabled: true,
            barHidden: false,
            telemetryEnabled: true,
            waybarImportEnabled: false,
            scratchpadVisible: false,
            monocleActive: false,
            followFocus: false,
            leader: .option,
            activeHostName: "devbox",
            customWidgets: [],
            extensions: ext
        )
        let root = OmarchyMenuCatalog.buildRoot(context: context)
        XCTAssertEqual(root.label, "Go")
        let rootLabels = (root.children ?? []).prefix(9).map(\.label)
        XCTAssertEqual(rootLabels, ["Apps", "Appearance", "Trigger", "Setup", "Install", "Remove", "Update", "Learn", "System"])

        var nav = OmarchyMenuNavigator(root: root)
        XCTAssertEqual(nav.breadcrumb, "Go")
        XCTAssertTrue(nav.isAtRoot)

        // Upstream omarchy-menu.jsonc: selecting Apps opens the full AppGrid overlay (not a text submenu),
        // while searching still matches apps inside it.
        XCTAssertEqual(nav.selectedItem?.id, "root.apps")
        XCTAssertEqual(nav.selectedItem?.isSubmenu, false)
        XCTAssertEqual(nav.activateSelected(), .openPanel("AppGrid"))
        nav.query = "game vibes"
        XCTAssertEqual(nav.visibleItems.first?.id, "apps.gamevibes")
        nav.query = ""

        // Enter Appearance -> Theme and verify breadcrumb + checked row.
        nav.move(1)
        XCTAssertEqual(nav.selectedItem?.label, "Appearance")
        XCTAssertNil(nav.activateSelected())
        XCTAssertEqual(nav.breadcrumb, "Go › Appearance")
        XCTAssertTrue(nav.visibleItems.map(\.label).contains("Style"))
        XCTAssertTrue(nav.visibleItems.map(\.label).contains("Theme"))

        // Theme is a leaf that opens the image-picker carousel (R20 B04).
        nav.query = "theme"
        XCTAssertEqual(nav.visibleItems.first?.label, "Theme")
        XCTAssertEqual(nav.activateSelected(), .openPanel("Themes"))
        nav.query = ""

        XCTAssertTrue(nav.goBack())
        XCTAssertEqual(nav.breadcrumb, "Go")
        XCTAssertFalse(nav.goBack())

        // Search from root finds stock web apps, TUI apps, and extension alias.
        nav.query = "ship"
        XCTAssertEqual(nav.visibleItems.first?.label, "Deploy Dashboard")
        XCTAssertEqual(nav.activateSelected(), .extensionCommand(label: "Deploy Dashboard", command: "deploy-tui"))

        // Destructive System commands require confirmation first.
        nav.query = "reboot"
        XCTAssertEqual(nav.visibleItems.first?.label, "Reboot")
        XCTAssertNil(nav.activateSelected())
        XCTAssertEqual(nav.pendingConfirm?.label, "Reboot")
        XCTAssertEqual(nav.activateSelected(), .hostSystemCommand(label: "Reboot", command: "systemctl reboot"))
    }

    func testOptionShiftSpaceChordRegisteredForOmarchyMenu() {
        XCTAssertTrue(
            BindingKey.all.contains {
                $0.code == .keyboardSpacebar && $0.flags == .alternate && $0.action == "Omarchy Menu"
            }
        )
    }
}
