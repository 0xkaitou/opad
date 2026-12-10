import XCTest

/// Style > Bar (position, background, visibility) and the dock's Off visibility and AppGrid pins, as pure Core rules.
final class BarDockSettingsTests: XCTestCase {
    private func find(_ id: String, in item: OmarchyMenuItem) -> OmarchyMenuItem? {
        if item.id == id { return item }
        for c in item.children ?? [] { if let f = find(id, in: c) { return f } }
        return nil
    }

    private func root(barHidden: Bool = false, position: BarPosition = .top, background: BarBackground = .none,
                      dock: DockVisibility = .firstApp) -> OmarchyMenuItem {
        let context = OmarchyMenuContext(webApps: [], tuiApps: [], themes: [], activeThemeID: "", showsHeaders: false, animationsEnabled: true,
                                         barHidden: barHidden, telemetryEnabled: false, waybarImportEnabled: false, scratchpadVisible: false,
                                         monocleActive: false, followFocus: false, dockVisibility: dock, barPosition: position,
                                         barBackground: background, leader: .option, activeHostName: nil, customWidgets: [], extensions: nil)
        return OmarchyMenuCatalog.buildRoot(context: context)
    }

    func testDefaultsStayTopBarStockBackgroundFirstAppDock() {
        XCTAssertEqual(BarSettings.position(nil), .top)
        XCTAssertEqual(BarSettings.background(nil), .none)
        XCTAssertFalse(BarSettings.hidden(nil))
        XCTAssertEqual(DockModel.visibility(nil), .firstApp)
        XCTAssertEqual(DockModel.position(nil), .bottom)
        XCTAssertEqual(BarSettings.position(BarPreferences(position: "sideways")), .top)
        XCTAssertEqual(BarSettings.background(BarPreferences(background: "mystery")), .none)
    }

    func testNormalizingAcceptsCaseAndAliases() {
        XCTAssertEqual(BarPosition.normalized(" Bottom "), .bottom)
        XCTAssertEqual(BarBackground.normalized("SOLID"), .opaque)
        XCTAssertEqual(BarBackground.normalized("blur"), .glassy)
        XCTAssertEqual(BarBackground.normalized("none"), .none)
        XCTAssertEqual(BarSettings.fillOpacity(.none), nil)
        XCTAssertEqual(BarSettings.fillOpacity(.opaque), 1)
        XCTAssertLessThan(BarSettings.fillOpacity(.glassy) ?? 1, 1)
    }

    func testDoubleClickCycleGoesNoneGlassyOpaqueAndBack() {
        XCTAssertEqual(BarBackground.none.next, .glassy)
        XCTAssertEqual(BarBackground.glassy.next, .opaque)
        XCTAssertEqual(BarBackground.opaque.next, .none)
        for b in BarBackground.allCases { XCTAssertEqual(b.next.next.next, b) }
    }

    func testSettersChangeOneKeyAndRoundTripThroughConfigJSON() throws {
        var bar = BarSettings.setting(position: .bottom, in: nil)
        bar = BarSettings.setting(background: .glassy, in: bar)
        bar = BarSettings.setting(hidden: true, in: bar)
        XCTAssertEqual(bar, BarPreferences(background: "glassy", position: "bottom", hidden: true))
        XCTAssertEqual(BarSettings.setting(position: .top, in: bar).background, "glassy")
        var config = Config()
        config.bar = bar
        let decoded = try JSONDecoder().decode(Config.self, from: JSONEncoder().encode(config))
        XCTAssertEqual(decoded.bar, bar)
        XCTAssertEqual(BarSettings.position(decoded.bar), .bottom)
        XCTAssertTrue(BarSettings.hidden(decoded.bar))
    }

    func testShellJSONFillsBarPositionButOwnConfigWins() {
        let upstream = Data(#"{"bar":{"position":"Bottom","background":"opaque"}}"#.utf8)
        let filled = ShellJSON.apply(upstream, to: Config())
        XCTAssertEqual(BarSettings.position(filled.bar), .bottom)
        XCTAssertEqual(BarSettings.background(filled.bar), .opaque)
        var own = Config(); own.bar = BarPreferences(position: "top")
        XCTAssertEqual(BarSettings.position(ShellJSON.apply(upstream, to: own).bar), .top)
        XCTAssertNil(ShellJSON.apply(Data(#"{"bar":{}}"#.utf8), to: Config()).bar)
    }

    func testBottomBarPanelsOpenUpwardAndTheirBackdropStopsAboveTheBar() {
        let size = CGSize(width: 1000, height: 700)
        let h = ShellGeometry.waybarHeight
        XCTAssertEqual(BarPanelLayout.dismissRect(in: size, barVisible: true), CGRect(x: 0, y: h, width: 1000, height: 700 - h))
        XCTAssertEqual(BarPanelLayout.dismissRect(in: size, barVisible: true, position: .bottom), CGRect(x: 0, y: 0, width: 1000, height: 700 - h))
        XCTAssertEqual(BarPanelLayout.dismissRect(in: size, barVisible: false, position: .bottom), CGRect(origin: .zero, size: size))
        XCTAssertEqual(BarPanelLayout.bottomClearance(iconMinY: 670, screenHeight: 700), 35)
        XCTAssertEqual(BarPanelLayout.bottomClearance(iconMinY: 900, screenHeight: 700), 0)
    }

    func testStyleBarMenuReflectsAndSetsEverySetting() throws {
        let menu = root(barHidden: true, position: .bottom, background: .glassy)
        let style = try XCTUnwrap(find("appearance.style", in: menu))
        XCTAssertEqual(style.children?.first?.id, "appearance.style.bar", "Style > Bar")
        let visible = try XCTUnwrap(find("appearance.style.bar.visible", in: menu))
        XCTAssertEqual(visible.checked, false)
        XCTAssertEqual(visible.action, .toggleBarHidden(hide: false))
        XCTAssertEqual(find("appearance.style.bar.visible", in: root())?.action, .toggleBarHidden(hide: true))
        XCTAssertEqual(find("appearance.style.bar.position.bottom", in: menu)?.checked, true)
        XCTAssertEqual(find("appearance.style.bar.position.top", in: menu)?.action, .setBarPosition(.top))
        for b in BarBackground.allCases {
            let item = try XCTUnwrap(find("appearance.style.bar.background.\(b.rawValue)", in: menu))
            XCTAssertEqual(item.checked, b == .glassy)
            XCTAssertEqual(item.action, .setBarBackground(b))
        }
    }

    func testDockVisibilityMenuOffersOff() {
        let menu = root(dock: .off)
        XCTAssertEqual(find("setup.dock.visibility.off", in: menu)?.checked, true)
        XCTAssertEqual(find("setup.dock.visibility.off", in: menu)?.action, .setDockVisibility(.off))
        XCTAssertEqual(find("setup.dock.visibility.firstApp", in: menu)?.checked, false)
        XCTAssertEqual(DockModel.visibility(DockModel.setting(visibility: .off, in: nil)), .off)
        XCTAssertTrue(DockModel.isTucked(.off, workspaceOccupied: false, fullscreen: false, revealed: true))
    }

    func testAppGridPinIDsCoverOwnAppsOnly() {
        XCTAssertEqual(DockModel.pinID(for: .openTerminal), "terminal")
        XCTAssertEqual(DockModel.pinID(for: .openBrowser(url: nil)), "web")
        XCTAssertEqual(DockModel.pinID(for: .openSketch), "pencil")
        XCTAssertEqual(DockModel.pinID(for: .openNotes), "notes")
        XCTAssertEqual(DockModel.pinID(for: .openFiles), "files")
        XCTAssertEqual(DockModel.pinID(for: .openCalculator), "calculator")
        XCTAssertNil(DockModel.pinID(for: .openPrivateBrowser))
        XCTAssertNil(DockModel.pinID(for: .openWebApp(name: "Example", url: "https://example.com")))
        let pinned = DockModel.togglingPin("calculator", in: nil)
        XCTAssertEqual(DockModel.normalizedPins(pinned).last, "calculator")
        XCTAssertFalse(DockModel.normalizedPins(DockModel.togglingPin("calculator", in: pinned)).contains("calculator"))
    }
}
