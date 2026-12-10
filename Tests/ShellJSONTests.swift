import Foundation
import XCTest

final class ShellJSONTests: XCTestCase {
    private let upstream = """
    {"version":1,"idle":{"screensaver":150,"lock":300},
     "bar":{"position":"top","background":"None","layout":{"left":[{"id":"omarchy.menu"}]}},
     "dock":{"position":"left","visibility":"always","pinned":["folio",{"id":"omacalc"}]},
     "lock":{"biometric":false,"lockOnScreensaverWake":true},
     "wm":{"leader":"cmdOption","graveAsEscape":true,"workspaceLayout":"floating","windowOpacity":"glassy"},
     "plugins":[]}
    """

    private func temp() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("shelljson-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    func testMapsUpstreamKeys() {
        let c = ShellJSON.apply(Data(upstream.utf8), to: Config())
        XCTAssertEqual(c.bar?.background, "none")
        XCTAssertEqual(c.dock?.position, "left")
        XCTAssertEqual(c.dock?.visibility, "always")
        XCTAssertEqual(c.dock?.pinned, ["folio", "omacalc"])
        XCTAssertEqual(c.lock?.afterMinutes, 5)
        XCTAssertEqual(c.lock?.biometric, false)
        XCTAssertEqual(c.lock?.lockOnScreensaverWake, true)
        XCTAssertEqual(c.wm?.leader, .cmdOption)
        XCTAssertEqual(c.wm?.graveAsEscape, true)
        XCTAssertEqual(c.wm?.workspaceLayout, "floating")
        XCTAssertEqual(c.wm?.windowOpacity, "glassy")
    }

    func testIdleLockSecondsRoundUpToMinutes() {
        let c = ShellJSON.apply(Data(#"{"idle":{"lock":90}}"#.utf8), to: Config())
        XCTAssertEqual(c.lock?.afterMinutes, 2)
    }

    func testIdleScreensaverSecondsAreReadForPull() {
        XCTAssertEqual(ShellJSON.screensaverSeconds(Data(#"{"idle":{"screensaver":300,"lock":600}}"#.utf8)), 300)
        XCTAssertEqual(ShellJSON.screensaverSeconds(Data(#"{"idle":{"screensaver":0}}"#.utf8)), 0, "0 is never, and is kept")
        XCTAssertEqual(ShellJSON.screensaverSeconds(Data(#"{"idle":{"screensaver":-5}}"#.utf8)), 0)
        XCTAssertNil(ShellJSON.screensaverSeconds(Data(#"{"idle":{"lock":600}}"#.utf8)))
        XCTAssertNil(ShellJSON.screensaverSeconds(Data(#"{"idle":{"screensaver":true}}"#.utf8)), "a bool is not seconds")
        XCTAssertNil(ShellJSON.screensaverSeconds(Data("garbage".utf8)))
    }

    func testScreensaverSurvivesPullThenPush() throws {
        let pulled = try XCTUnwrap(ShellJSON.screensaverSeconds(Data(#"{"idle":{"screensaver":420}}"#.utf8)))
        let pushed = try ShellJSON.merged(into: Data(#"{"idle":{"screensaver":420,"lock":600}}"#.utf8),
                                          ShellJSON.Owned(bar: nil, dock: nil, lockAfterMinutes: nil, screensaverSeconds: pulled))
        let idle = try XCTUnwrap((JSONSerialization.jsonObject(with: pushed) as? [String: Any])?["idle"] as? [String: Any])
        XCTAssertEqual(idle["screensaver"] as? Int, 420)
        XCTAssertEqual(idle["lock"] as? Int, 600)
    }

    func testOPadConfigOverridesShellJSON() throws {
        let dir = try temp()
        try Data(upstream.utf8).write(to: dir.appendingPathComponent("shell.json"))
        try Data(#"{"dock":{"position":"right"},"lock":{"afterMinutes":10},"wm":{"leader":"option"}}"#.utf8)
            .write(to: dir.appendingPathComponent("omarchy-pad.json"))
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -60)],
                                              ofItemAtPath: dir.appendingPathComponent("shell.json").path)
        let c = ShellJSON.load(at: dir).config
        XCTAssertEqual(c.dock?.position, "right")      // pad wins (it is the newer file)
        XCTAssertEqual(c.dock?.visibility, "always")   // shell fills the gap
        XCTAssertEqual(c.lock?.afterMinutes, 10)
        XCTAssertEqual(c.wm?.leader, .option)
        XCTAssertEqual(c.wm?.windowOpacity, "glassy")
    }

    func testShellJSONAloneWorksAndIsNeverRewritten() throws {
        let dir = try temp()
        let file = dir.appendingPathComponent("shell.json")
        try Data(upstream.utf8).write(to: file)
        let before = try Data(contentsOf: file)
        let result = ShellJSON.load(at: dir)
        XCTAssertNil(result.issue)
        XCTAssertEqual(result.config.dock?.position, "left")
        XCTAssertEqual(try Data(contentsOf: file), before)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("omarchy-pad.json").path))
    }

    func testGarbageShellJSONIsIgnored() throws {
        let dir = try temp()
        try Data("not json {".utf8).write(to: dir.appendingPathComponent("shell.json"))
        XCTAssertNil(ShellJSON.load(at: dir).config.dock)
        let bad = ShellJSON.apply(Data(#"{"dock":{"position":3,"pinned":"x"},"lock":{"timeout":true},"wm":{"leader":"nope"}}"#.utf8), to: Config())
        XCTAssertNil(bad.dock?.position)
        XCTAssertNil(bad.lock?.afterMinutes)
        XCTAssertNil(bad.wm?.leader)
    }
}

final class FontMenuTests: XCTestCase {
    func testFontSubmenuUnderStyleListsFamiliesAndSizes() {
        let ctx = OmarchyMenuContext(webApps: [], tuiApps: [], themes: [], activeThemeID: "builtin:tokyo-night", showsHeaders: true, animationsEnabled: true, barHidden: false, telemetryEnabled: false, waybarImportEnabled: false, scratchpadVisible: false, monocleActive: false, followFocus: false, fontFamily: .menlo, fontSizeDelta: 1, leader: .option, activeHostName: nil, customWidgets: [], extensions: nil)
        let root = OmarchyMenuCatalog.buildRoot(context: ctx)
        let style = (root.children ?? []).first { $0.id == "root.appearance" }?.children?.first { $0.id == "appearance.style" }
        let font = style?.children?.first { $0.id == "appearance.font" }
        XCTAssertNotNil(font)
        let kids = font?.children ?? []
        XCTAssertEqual(kids.filter { if case .setFontFamily = $0.action { return true } else { return false } }.count, FontFamily.allCases.count)
        XCTAssertEqual(kids.first { $0.id == "appearance.font.menlo" }?.checked, true)
        XCTAssertEqual(kids.first { $0.id == "appearance.font.size.1" }?.checked, true)
        XCTAssertEqual(kids.first { $0.id == "appearance.font.jetbrains-mono" }?.checked, false)
    }

    func testFontPreferencesPersistAndClamp() throws {
        var c = Config(); c.font = FontPreferences(family: "system-mono", sizeDelta: 2)
        let back = try Config.decode(JSONEncoder().encode(c))
        XCTAssertEqual(FontFamily.parse(back.font?.family), .systemMono)
        XCTAssertEqual(FontSizeStep.clamp(99), 4)
        XCTAssertEqual(FontFamily.parse("bogus"), .jetBrainsMono)
    }

    /// An unknown or wrong-typed dock / bar value falls back to its default; the rest of omarchy-pad.json still loads.
    func testUnknownOrWrongTypedDockAndBarValuesFallBackInsteadOfRejectingTheConfig() throws {
        let json = """
        {"theme":"tokyo-night",
         "hosts":[{"name":"box","hostname":"box.local","username":"me"}],
         "bar":{"position":"middle","background":"neon","hidden":"yes","layout":7},
         "dock":{"position":2,"visibility":"sometimes","autohide":"maybe","pinned":["terminal",5,{"id":"x"},"files"]}}
        """
        let config = try Config.decode(Data(json.utf8))
        XCTAssertEqual(config.theme, "tokyo-night")
        XCTAssertEqual(config.hosts?.first?.hostname, "box.local")
        XCTAssertEqual(BarPosition.normalized(config.bar?.position), .top)
        XCTAssertEqual(BarBackground.normalized(config.bar?.background), BarBackground.none)
        XCTAssertNil(config.bar?.hidden)
        XCTAssertNil(config.dock?.position)
        XCTAssertEqual(DockPosition.normalized(config.dock?.position), .bottom)
        XCTAssertEqual(DockVisibility.normalized(config.dock?.visibility, autohide: config.dock?.autohide), .firstApp)
        XCTAssertNil(config.dock?.autohide)
        XCTAssertEqual(config.dock?.pinned, ["terminal", "files"])

        let good = try Config.decode(Data(#"{"bar":{"position":"bottom","hidden":true},"dock":{"visibility":"always","autohide":true,"pinned":["web"]}}"#.utf8))
        XCTAssertEqual(BarPosition.normalized(good.bar?.position), .bottom)
        XCTAssertEqual(good.bar?.hidden, true)
        XCTAssertEqual(DockVisibility.normalized(good.dock?.visibility), .always)
        XCTAssertEqual(good.dock?.autohide, true)
        XCTAssertEqual(good.dock?.pinned, ["web"])
    }
}
