import XCTest

/// R20-B: menu key behaviour, pickers and window/terminal chrome.
final class R20MenusChromeTests: XCTestCase {
    private func root() -> OmarchyMenuItem {
        OmarchyMenuCatalog.buildRoot(context: OmarchyMenuContext(
            webApps: [], tuiApps: [],
            themes: [.init(id: "builtin:tokyo-night", name: "Tokyo Night")],
            activeThemeID: "builtin:tokyo-night", showsHeaders: true, animationsEnabled: true, barHidden: false,
            telemetryEnabled: false, waybarImportEnabled: false, scratchpadVisible: false, monocleActive: false,
            followFocus: false, leader: .option, activeHostName: nil, customWidgets: [], extensions: nil))
    }

    // MARK: menu (B09-B14, B30)

    func testLearnPrecedesSystem() {
        let labels = (root().children ?? []).map(\.label)
        XCTAssertEqual(labels.suffix(2), ["Learn", "System"])
        XCTAssertEqual(labels.first, "Apps")
    }

    func testMoveWrapsModuloBothWays() {
        var nav = OmarchyMenuNavigator(root: root())
        let count = nav.visibleItems.count
        nav.move(-1)
        XCTAssertEqual(nav.selectedIndex, count - 1)
        nav.move(1)
        XCTAssertEqual(nav.selectedIndex, 0)
    }

    func testPageStepIsSixAndClamped() {
        var nav = OmarchyMenuNavigator(root: root())
        nav.page(1)
        XCTAssertEqual(nav.selectedIndex, 6)
        nav.page(-1); nav.page(-1)
        XCTAssertEqual(nav.selectedIndex, 0)
    }

    func testEscapeClearsQueryThenCancels() {
        var nav = OmarchyMenuNavigator(root: root())
        nav.query = "term"
        XCTAssertEqual(nav.escape(), .clearedQuery)
        XCTAssertEqual(nav.query, "")
        XCTAssertEqual(nav.escape(), .cancelled)
    }

    func testRowHeightAndParentPathOnlyWhileSearching() {
        var nav = OmarchyMenuNavigator(root: root())
        XCTAssertEqual(nav.rowHeight, 50)
        nav.query = "keybindings"
        XCTAssertEqual(nav.rowHeight, 58)
        let item = try? XCTUnwrap(nav.visibleItems.first { $0.id == "learn.keybindings" })
        XCTAssertEqual(item.flatMap { nav.parentPath(of: $0) }, "Learn")
    }

    func testThemeBackgroundEmojiAreLeavesThatOpenPickers() {
        var nav = OmarchyMenuNavigator(root: root())
        nav.query = "background"
        XCTAssertEqual(nav.activateSelected(), .openPanel("Backgrounds"))
        nav.query = "emoji"
        XCTAssertEqual(nav.activateSelected(), .openPanel("Emojis"))
        nav.query = "cycle wallpaper"
        XCTAssertTrue(nav.visibleItems.allSatisfy { $0.label != "Cycle wallpaper" })
    }

    // MARK: window chrome (C4-C11)

    func testSiblingGapAndTerminalPadding() {
        XCTAssertEqual(ShellGeometry.innerGap, 10)
        XCTAssertEqual(ShellGeometry.terminalPadding, 14)
    }

    func testGlassyIsThreeQuartersWithBlur() {
        XCTAssertEqual(WindowOpacityMode.glassy.levels.active, 0.75)
        XCTAssertEqual(WindowOpacityMode.glassy.levels.inactive, 0.75)
        XCTAssertGreaterThan(WindowOpacityMode.glassy.blurRadius, 0)
        XCTAssertEqual(WindowOpacityMode.stock.blurRadius, 0)
    }

    func testHyprlandBorderParsing() throws {
        let lua = [
            #"local active_border_color = { colors = { "rgba(798186ee)", "rgba(caccccee)" }, angle = 45 }"#,
            #"local inactive_border_color = "rgb(1e1e1e)""#,
            "hl.config({", "  decoration = {", "    rounding = 6,", "    rounding_power = 3,", "  },", "})"
        ].joined(separator: "\n")
        let solitude = HyprlandBorderStyle.parse(lua)
        XCTAssertEqual(solitude.active?.count, 2)
        XCTAssertEqual(solitude.active?.first?.rgb, 0x798186)
        XCTAssertEqual(solitude.angle, 45)
        XCTAssertEqual(solitude.inactive?.rgb, 0x1e1e1e)
        XCTAssertEqual(solitude.rounding, 6)
        XCTAssertEqual(HyprlandBorderStyle.parse("-- nothing").isEmpty, true)
        XCTAssertEqual(HyprlandBorderStyle.stockInactive.rgb, 0x595959)
    }

    func testBundledThemeOverridesLoad() {
        let bundle = Bundle(for: Self.self)
        let app = Bundle.main
        for slug in ["kanagawa", "last-horizon", "lumon", "retro-82", "solitude"] {
            let found = [bundle, app].contains { $0.url(forResource: "hyprland", withExtension: "lua", subdirectory: "Themes/\(slug)") != nil }
            XCTAssertTrue(found, "\(slug) hyprland.lua is bundled")
        }
    }

    // MARK: pickers (B03-B08)

    func testGridNavigatorWrapsLeftRightClampsUpDown() {
        var grid = GridNavigator(columns: 8, count: 20)
        grid.step(-1)
        XCTAssertEqual(grid.selected, 19)
        grid.step(1)
        XCTAssertEqual(grid.selected, 0)
        grid.row(1); XCTAssertEqual(grid.selected, 8)
        grid.row(-3); XCTAssertEqual(grid.selected, 0)
        grid.page(1, visibleRows: 9); XCTAssertEqual(grid.selected, 19)
    }

    func testEmojiFilterColumnsAndLimit() {
        let data = Data(#"[{"e":"😀","k":"grinning face"},{"e":"🐶","k":"dog face"},{"e":"🍎","k":"red apple"}]"#.utf8)
        let all = EmojiCatalog.parse(data)
        XCTAssertEqual(all.count, 3)
        XCTAssertEqual(EmojiCatalog.filter(all, query: "FACE").map(\.e), ["😀", "🐶"])
        XCTAssertEqual(EmojiCatalog.filter(all, query: "zzz").count, 0)
        XCTAssertEqual(EmojiCatalog.filter(all, query: "", limit: 2).count, 2)
        XCTAssertEqual(EmojiCatalog.columns(cardWidth: 400), 8)
        XCTAssertEqual(EmojiCatalog.size(in: CGSize(width: 1000, height: 800)), CGSize(width: 400, height: 500))
    }

    func testBundledEmojiSetIsFull() throws {
        let bundles = [Bundle(for: Self.self), Bundle.main]
        let url = try XCTUnwrap(bundles.compactMap { $0.url(forResource: "emojis", withExtension: "json", subdirectory: "Catalog") ?? $0.url(forResource: "emojis", withExtension: "json") }.first)
        XCTAssertEqual(EmojiCatalog.parse(try Data(contentsOf: url)).count, 1870)
    }

    func testImagePickerOpensOnCurrentAndWraps() {
        let items = ["a", "b", "c"].map { ImagePickerModel.Item(id: $0, label: $0.uppercased(), imagePath: nil) }
        var model = ImagePickerModel(source: .themes, items: items, currentID: "b")
        XCTAssertEqual(model.selected?.id, "b")
        model.move(2)
        XCTAssertEqual(model.selected?.id, "a")
        model.move(-1)
        XCTAssertEqual(model.selected?.id, "c")
        model.setFilter("B")
        XCTAssertEqual(model.selected?.id, "b")
        XCTAssertTrue(model.clearFilter())
        XCTAssertFalse(model.clearFilter())
    }

    func testImagePickerGeometry() {
        XCTAssertEqual(ImagePickerModel.expanded, CGSize(width: 768, height: 475))
        XCTAssertEqual(ImagePickerModel.slice, CGSize(width: 108, height: 432))
        let width: CGFloat = 1400
        let x0 = ImagePickerModel.cardX(relative: 0, carouselWidth: width)
        XCTAssertEqual(x0, (width - 768) / 2)
        XCTAssertEqual(ImagePickerModel.cardX(relative: -1, carouselWidth: width), x0 - 78)
        XCTAssertEqual(ImagePickerModel.cardX(relative: 1, carouselWidth: width), x0 + 768 - 30)
    }

    func testKeybindingRowsAreFlatChordArrowTitle() {
        let entries = KeybindingsCatalog.entries(leader: .option)
        let rows = KeybindingMenuRows.rows(from: entries)
        XCTAssertFalse(rows.isEmpty)
        XCTAssertTrue(rows.allSatisfy { $0.text.contains(" → ") })
        XCTAssertEqual(KeybindingMenuRows.chord(from: "⌥ ⇧ /"), "⌥+⇧+/")
        XCTAssertTrue(KeybindingMenuRows.filter(rows, query: "zzzzqq").isEmpty)
    }

    func testBindingsRouteSpaceToMenuAndShiftSpaceToAppGrid() {
        XCTAssertTrue(BindingKey.all.contains { $0.code == .keyboardSpacebar && $0.flags == .alternate && $0.action == "Omarchy Menu" })
        XCTAssertTrue(BindingKey.all.contains { $0.code == .keyboardSpacebar && $0.flags == [.alternate, .shift] && $0.action == "AppGrid" })
        XCTAssertTrue(BindingKey.all.contains { $0.code == .keyboardE && $0.flags == [.alternate, .control] && $0.action == "Emojis" })
    }
}

final class R21FloatDockTests: XCTestCase {
    func testFloatingWorkspaceOfOnlyTiledWindowsIsOccupied() {
        let area = CGRect(x: 0, y: 0, width: 1000, height: 700)
        var ws = Workspace()
        let a = Tile(kind: .terminal)
        ws.add(a, in: area)
        ws.setMode(.floating, in: area)
        XCTAssertEqual(ws.visibleWindowCount(in: area), 1)
        XCTAssertTrue(ws.tileFloating(a.id))
        XCTAssertEqual(ws.floatingFrames(in: area).count, 0, "tiled windows leave the floating layer")
        XCTAssertEqual(ws.visibleWindowCount(in: area), 1, "but they are still on screen")
        XCTAssertTrue(DockModel.occupied(isFloating: true, tileCount: 1, visibleFloating: ws.visibleWindowCount(in: area)))
    }
}

final class R21bTests: XCTestCase {
    func testChordsJoinOnlyModifiersAndNeverProseOrLiteralPlus() {
        let c = KeybindingMenuRows.chord(from:)
        XCTAssertEqual(c("⌥ ⇧ /"), "⌥+⇧+/")
        XCTAssertEqual(c("tap ‹ on the bar"), "tap ‹ on the bar")
        XCTAssertEqual(c("⌘ [ / ] / R"), "⌘+[ / ] / R")
        XCTAssertEqual(c("⌘ C / ⌘ V"), "⌘+C / ⌘+V")
        XCTAssertEqual(c("⌥ ⇧ +"), "⌥+⇧+Plus")
        XCTAssertEqual(c("⌥ + 2-finger ← / →"), "⌥+2-finger ← / →")
        XCTAssertEqual(c("2-finger ← / → on bar"), "2-finger ← / → on bar")
        for row in KeybindingMenuRows.rows(from: KeybindingsCatalog.entries(leader: .option)) {
            XCTAssertFalse(row.chord.contains("+++"), row.chord)
            XCTAssertFalse(row.chord.contains("tap+"), row.chord)
        }
    }

    func testFailedURLWinsOverThePageInFront() {
        let page = URL(string: "https://example.com/")
        let typo = URL(string: "https://exmaple.com/")
        XCTAssertEqual(AddressDisplay.text(page: page, failed: typo), "https://exmaple.com/")
        XCTAssertEqual(AddressDisplay.text(page: nil, failed: typo), "https://exmaple.com/")
        XCTAssertEqual(AddressDisplay.text(page: page, failed: nil), "https://example.com/")
        XCTAssertEqual(AddressDisplay.text(page: nil, failed: nil), "")
    }

    func testTiledWindowOnFloatingWorkspaceIgnoresMinimize() {
        let area = CGRect(x: 0, y: 0, width: 1000, height: 700)
        var ws = Workspace()
        let a = Tile(kind: .terminal), b = Tile(kind: .web)
        ws.add(a, in: area); ws.add(b, in: area)
        ws.setMode(.floating, in: area)
        XCTAssertTrue(ws.tileFloating(a.id))
        ws.setMinimized(a.id, true)
        XCTAssertEqual(ws.floating?.minimized ?? [], [], "a tiled window is never counted minimized")
        XCTAssertEqual(ws.visibleWindowCount(in: area), 2)
        ws.setMinimized(b.id, true) // a floating one still minimizes
        XCTAssertEqual(ws.floating?.minimized, [b.id])
    }
}
