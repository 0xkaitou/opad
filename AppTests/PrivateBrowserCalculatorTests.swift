import XCTest
import SwiftUI
import UIKit
import WebKit
@testable import OPad

/// The Private browser and the Calculator through the real app types.
@MainActor final class PrivateBrowserCalculatorTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("privcalc-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    private func host<V: View>(_ view: V, size: CGSize = CGSize(width: 900, height: 600)) throws -> (UIWindow, UIHostingController<AnyView>) {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: size)
        let controller = UIHostingController(rootView: AnyView(view.frame(width: size.width, height: size.height)))
        window.rootViewController = controller
        window.makeKeyAndVisible()
        controller.view.layoutIfNeeded()
        return (window, controller)
    }

    private func menuApps(_ wm: WindowManager) -> [OmarchyMenuItem] {
        let ctx = OmarchyMenuContext(webApps: [], tuiApps: [], themes: [], activeThemeID: "builtin:tokyo-night", showsHeaders: true,
                                     animationsEnabled: true, barHidden: false, telemetryEnabled: false, waybarImportEnabled: false,
                                     scratchpadVisible: false, monocleActive: false, followFocus: false, fontFamily: .menlo,
                                     fontSizeDelta: 1, leader: .option, activeHostName: nil, customWidgets: [], extensions: nil)
        return OmarchyMenuCatalog.buildRoot(context: ctx).children?.first { $0.id == "root.apps" }?.children ?? []
    }

    // MARK: Private browser

    func testPrivateBrowserOpensFromChordMenuAndCatalog() throws {
        let wm = WindowManager(storage: dir)
        let chord = BindingKey.all.filter { $0.code == .keyboardB && $0.flags == [.alternate, .shift, .control] }
        XCTAssertEqual(chord.map(\.action), ["browser-private"])
        wm.run("browser-private")
        let tile = try XCTUnwrap(wm.currentTile)
        XCTAssertEqual(tile.kind, .web)
        XCTAssertTrue(tile.isIncognito)
        XCTAssertEqual(wm.editAddressID, tile.id, "it opens on the address bar")
        let item = try XCTUnwrap(menuApps(wm).first { $0.id == "apps.browser-private" })
        guard case .openPrivateBrowser = item.action else { return XCTFail() }
        AppGridRunner.run(.openPrivateBrowser, wm: wm)
        XCTAssertEqual(wm.desk.current.root?.tiles.filter(\.isIncognito).count, 2)
        XCTAssertEqual(KeybindingsCatalog.entries(leader: .option).first { $0.action == "browser-private" }?.title, "Private browser")
        XCTAssertTrue(ShellPanel.verbs.contains { $0.action == "browser-private" && $0.hint == "⌥ ⌃ ⇧ B" })
        wm.run("web")
        XCTAssertEqual(wm.currentTile?.isIncognito, false, "the plain browser stays on the shared store")
    }

    func testEphemeralStoreIsIsolatedPerPrivateTile() throws {
        let wm = WindowManager(storage: dir)
        func make(_ ephemeral: Bool) -> TileSurfaces {
            let surfaces = TileSurfaces()
            let view = BrowserTile(surfaces: surfaces, address: nil, preset: nil, ephemeral: ephemeral, palette: wm.theme,
                                   focus: {}, newTile: { _ in }, onURL: { _ in })
            _ = try? host(view)
            return surfaces
        }
        let a = make(true), b = make(true), plain = make(false)
        let storeA = try XCTUnwrap(a.web?.configuration.websiteDataStore)
        let storeB = try XCTUnwrap(b.web?.configuration.websiteDataStore)
        let shared = try XCTUnwrap(plain.web?.configuration.websiteDataStore)
        XCTAssertFalse(storeA.isPersistent)
        XCTAssertFalse(storeB.isPersistent)
        XCTAssertFalse(storeA === storeB, "each Private tile has its own throwaway store")
        XCTAssertTrue(shared.isPersistent)
        XCTAssertTrue(shared === WKWebsiteDataStore.default(), "a plain tile stays on the shared default store")
    }

    func testBadgeShowsInTheAddressBarOfPrivateOnly() throws {
        let wm = WindowManager(storage: dir)
        let chrome = BrowserChromeState()
        func png(_ badge: Bool) throws -> Data {
            let bar = WebAddressBar(chrome: chrome, theme: wm.theme, field: Color.clear, back: {}, forward: {}, reloadOrStop: {},
                                    copy: {}, shieldsOpen: false, toggleShields: {}, privateBadge: badge)
                .frame(width: 600, height: 26)
            let renderer = ImageRenderer(content: bar)
            renderer.scale = 1
            return try XCTUnwrap(renderer.uiImage?.pngData())
        }
        XCTAssertNotEqual(try png(true), try png(false), "the Private badge draws in the bar")
        XCTAssertEqual(try png(false), try png(false), "rendering is stable, so the difference is the badge")
        XCTAssertTrue(PrivateBrowsing.showsBadge(PrivateBrowsing.tile()))
        XCTAssertFalse(PrivateBrowsing.showsBadge(Tile(kind: .web)))
    }

    func testPrivateTileNeverWritesItsAddressBack() throws {
        let wm = WindowManager(storage: dir)
        wm.run("browser-private")
        let id = try XCTUnwrap(wm.currentTile?.id)
        // The onURL path: a private tile is skipped before the desk write.
        let tile = try XCTUnwrap(wm.desk.current.root?.tiles.first { $0.id == id })
        XCTAssertFalse(PrivateBrowsing.recordsAddress(tile))
        XCTAssertNil(tile.address)
    }

    // MARK: Calculator

    func testCalculatorOpensAsACompactFloat() throws {
        let wm = WindowManager(storage: dir)
        XCTAssertEqual(BindingKey.all.filter { $0.code == .keyboardQ && $0.flags == [.alternate, .shift] }.map(\.action), ["calculator"])
        wm.run("terminal")
        wm.run("calculator")
        let calc = try XCTUnwrap(wm.currentTile)
        XCTAssertEqual(calc.kind, .calculator)
        let space = wm.desk.current
        if !wm.isCompactLayout {
            let frame = space.isFloating
                ? space.floatingFrames(in: wm.area).first { $0.0.id == calc.id }?.1
                : space.popouts?.frames[calc.id]
            let f = try XCTUnwrap(frame, "the calculator floats")
            XCTAssertLessThanOrEqual(f.width, CalculatorLayout.size.width + 1)
            XCTAssertLessThanOrEqual(f.height, CalculatorLayout.size.height + 1)
        }
        let item = try XCTUnwrap(menuApps(wm).first { $0.id == "apps.calculator" })
        guard case .openCalculator = item.action else { return XCTFail() }
        XCTAssertEqual(KeybindingsCatalog.entries(leader: .option).first { $0.action == "calculator" }?.title, "Calculator")
        XCTAssertTrue(ShellPanel.verbs.contains { $0.action == "calculator" && $0.hint == "⌥ ⇧ Q" })
    }

    func testCalculatorKeysHistoryAndCopy() throws {
        let calc = CalculatorController()
        for ch in "2*(3+4)" { calc.apply(try XCTUnwrap(CalculatorState.key(characters: String(ch)))) }
        XCTAssertEqual(calc.state.preview, "14")
        calc.apply(.equals)
        XCTAssertEqual(calc.state.history.last?.result, "14")
        calc.apply(.insert("/0")); calc.apply(.equals)
        XCTAssertEqual(calc.state.error, "Division by zero")
        calc.apply(.clear)
        calc.recall(try XCTUnwrap(calc.state.history.first))
        XCTAssertEqual(calc.state.expression, "14")
        calc.apply(.copy)
        XCTAssertEqual(AppPasteboard.board.string, "14", "⌘C copies through AppPasteboard (the test board)")
        XCTAssertEqual(calc.status, "Copied 14")
    }

    func testCalculatorRendersAndCatchesKeys() throws {
        let wm = WindowManager(storage: dir)
        let id = try XCTUnwrap(wm.openCalculator())
        let tile = try XCTUnwrap(wm.desk.current.root?.tiles.first { $0.id == id })
        let (window, controller) = try host(CalculatorTile(wm: wm, tile: tile, focused: true), size: CGSize(width: 340, height: 500))
        XCTAssertNotNil(controller.view.window, "the tile renders in a window")
        let keyView = CalculatorKeyView()
        var got: [CalcKey] = []
        keyView.onKey = { got.append($0); return true }
        keyView.copy(nil)
        XCTAssertEqual(got, [.copy], "⌘C as an edit action copies")
        window.isHidden = true
    }
}
