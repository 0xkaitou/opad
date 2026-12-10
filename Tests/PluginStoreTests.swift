import XCTest

final class PluginStoreTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("opad-plugin-store-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    private func bundledCatalogURL() throws -> URL {
        if let url = PluginStoreController.resolveBundledCatalogURL() {
            return url
        }
        let repoFallback = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("catalog/plugins.json")
        XCTAssertTrue(FileManager.default.fileExists(atPath: repoFallback.path), "Bundled or repo catalog/plugins.json missing")
        return repoFallback
    }

    func testBundledCatalogParsesAllStarterCategories() throws {
        let url = try bundledCatalogURL()
        let raw = try String(contentsOf: url, encoding: .utf8)
        let catalog = try parsePluginCatalog(rawJson: raw)
        XCTAssertEqual(catalog.schemaVersion, 1)
        XCTAssertGreaterThanOrEqual(catalog.plugins.count, 8)
        let themes = catalog.plugins.filter { $0.kind == .theme }
        let widgets = catalog.plugins.filter { $0.kind == .widget }
        let webApps = catalog.plugins.filter { $0.kind == .webApp }
        XCTAssertGreaterThanOrEqual(themes.count, 3)
        XCTAssertGreaterThanOrEqual(widgets.count, 2)
        XCTAssertGreaterThanOrEqual(webApps.count, 2)
        for theme in themes {
            XCTAssertNotNil(theme.colorsToml)
            XCTAssertNoThrow(try OmarchyPalette(theme.colorsToml ?? ""))
        }
    }

    func testRejectsMaliciousSlugsAndInvalidColorsToml() {
        for badSlug in ["", "..", "../etc/passwd", "foo/bar", "UpperCase", "-lead", "trail-"] {
            XCTAssertThrowsError(try validatePluginSlug(slug: badSlug), "Expected \(badSlug) to fail")
        }
        XCTAssertEqual(try? validatePluginSlug(slug: "dracula"), "dracula")
        XCTAssertThrowsError(try validateColorsToml(tomlText: "background = \"#112233\"\n"))
    }

    @MainActor
    func testControllerInstallAndRemoveThemeWidgetWebAppLosslessly() throws {
        let seedConfig = """
        {
          "theme": "Tokyo Night",
          "hosts": [{ "name": "box", "hostname": "10.0.0.2", "username": "dev" }],
          "widgets": { "telemetry": true, "items": [{ "name": "existing", "exec": "echo ok" }] },
          "plugins": { "workspacePreviewEnabled": true }
        }
        """
        let configURL = tempDir.appendingPathComponent(Config.fileName)
        try Data(seedConfig.utf8).write(to: configURL)

        let controller = PluginStoreController(bundledURL: try bundledCatalogURL())
        XCTAssertGreaterThanOrEqual(controller.plugins.count, 8)
        controller.syncInstalled(from: tempDir)
        XCTAssertTrue(controller.installedSlugs.isEmpty)

        // 1. Install Theme
        let dracula = try XCTUnwrap(controller.plugins.first { $0.slug == "dracula" })
        let themeRes = try controller.install(dracula, in: tempDir)
        XCTAssertEqual(themeRes.themeSlug, "dracula")
        XCTAssertTrue(controller.isInstalled("dracula"))
        let themeFile = tempDir.appendingPathComponent("Themes/dracula/colors.toml")
        XCTAssertTrue(FileManager.default.fileExists(atPath: themeFile.path))
        let writtenToml = try String(contentsOf: themeFile, encoding: .utf8)
        XCTAssertNoThrow(try OmarchyPalette(writtenToml))

        // 2. Install Widget
        let docker = try XCTUnwrap(controller.plugins.first { $0.slug == "docker-count" })
        _ = try controller.install(docker, in: tempDir)
        XCTAssertTrue(controller.isInstalled("docker-count"))

        // 3. Install Web App
        let github = try XCTUnwrap(controller.plugins.first { $0.slug == "github" })
        _ = try controller.install(github, in: tempDir)
        XCTAssertTrue(controller.isInstalled("github"))

        // Verify Config decodes cleanly and preserves unrelated user settings
        let decoded = try Config.load(at: tempDir)
        XCTAssertEqual(decoded.hosts?.first?.name, "box")
        XCTAssertEqual(decoded.widgets?.telemetry, true)
        XCTAssertEqual(decoded.widgets?.items.count, 2)
        XCTAssertEqual(decoded.webApps?.contains(where: { $0.name == "GitHub" }), true)
        XCTAssertEqual(decoded.plugins?.workspacePreviewEnabled, true)
        XCTAssertEqual(Set(decoded.plugins?.installed ?? []), Set(["dracula", "docker-count", "github"]))

        // 4. Filter by category & query
        XCTAssertEqual(controller.filteredPlugins(category: .themes, query: "drac").map(\.slug), ["dracula"])
        XCTAssertEqual(controller.filteredPlugins(category: .builtIn, query: "").count, 0)

        // 5. Remove all three cleanly
        _ = try controller.remove(dracula, in: tempDir)
        XCTAssertFalse(FileManager.default.fileExists(atPath: themeFile.path))
        _ = try controller.remove(docker, in: tempDir)
        _ = try controller.remove(github, in: tempDir)
        let afterRemove = try Config.load(at: tempDir)
        XCTAssertEqual(afterRemove.hosts?.first?.name, "box")
        XCTAssertEqual(afterRemove.widgets?.items.map(\.name), ["existing"])
        XCTAssertEqual(afterRemove.webApps?.isEmpty, true)
        XCTAssertTrue(controller.installedSlugs.isEmpty)
    }

    func testOmarchyMenuExposesPluginStoreInInstallAndSetupPlugins() {
        let context = OmarchyMenuContext(
            webApps: [],
            tuiApps: [],
            themes: [],
            activeThemeID: "builtin:tokyo-night",
            showsHeaders: true,
            animationsEnabled: true,
            barHidden: false,
            telemetryEnabled: false,
            waybarImportEnabled: false,
            scratchpadVisible: false,
            monocleActive: false,
            followFocus: false,
            leader: .option,
            activeHostName: nil,
            customWidgets: [],
            extensions: nil,
            workspacePreviewEnabled: true
        )
        let root = OmarchyMenuCatalog.buildRoot(context: context)
        let install = root.children?.first { $0.id == "root.install" }
        let installItems = install?.children ?? []
        XCTAssertTrue(installItems.contains(where: { $0.id == "install.plugin-store" && $0.action == .openPanel("Plugin Store") }))
        let setup = root.children?.first { $0.id == "root.setup" }
        let plugins = setup?.children?.first { $0.id == "setup.plugins" }
        let pluginItems = plugins?.children ?? []
        XCTAssertTrue(pluginItems.contains(where: { $0.id == "setup.plugins.store" && $0.action == .openPanel("Plugin Store") }))
        XCTAssertTrue(pluginItems.contains(where: { $0.id == "setup.plugins.workspace-preview" && $0.checked == true && $0.action == .toggleWorkspacePreview }))
    }
}
