import XCTest
import SwiftUI
import UIKit
@testable import OPad

/// Bar and dock customization through the real WindowManager: live changes, saved and restored on relaunch.
@MainActor final class BarDockCustomizationTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("bardock-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    func testFreshInstallKeepsStockDefaults() {
        let wm = WindowManager(storage: dir)
        XCTAssertEqual(wm.barPosition, .top)
        XCTAssertEqual(wm.barBackground, .none)
        XCTAssertFalse(wm.barHidden)
        XCTAssertEqual(DockModel.visibility(wm.config.dock), .firstApp)
        XCTAssertEqual(DockModel.position(wm.config.dock), .bottom)
    }

    func testToggleBarChordActionAndMenuPersistAcrossRelaunch() throws {
        let chord = BindingKey.all.filter { $0.code == .keyboardSpacebar && $0.flags == [.alternate, .shift, .control] }
        XCTAssertEqual(chord.map(\.action), [BarSettings.toggleAction])
        XCTAssertTrue(ShellPanel.verbs.contains { $0.action == "toggle-bar" && $0.hint == "⌥ ⌃ ⇧ Space" })
        XCTAssertEqual(KeybindingsCatalog.entries(leader: .option).first { $0.action == "toggle-bar" }?.shortcut.isEmpty, false)

        let wm = WindowManager(storage: dir)
        wm.run("toggle-bar")
        XCTAssertTrue(wm.barHidden)
        XCTAssertTrue(WindowManager(storage: dir).barHidden, "hidden bar survives a relaunch")
        wm.run("toggle-bar")
        XCTAssertFalse(wm.barHidden)
        XCTAssertFalse(WindowManager(storage: dir).barHidden)
    }

    func testBarPositionAndBackgroundApplyLiveAndPersist() {
        let wm = WindowManager(storage: dir)
        wm.setBarPosition(.bottom)
        wm.setBarBackground(.glassy)
        XCTAssertEqual(wm.barPosition, .bottom)
        XCTAssertEqual(wm.barBackground, .glassy)
        XCTAssertEqual(ShellSight.areaOrigin(wm).y, ShellGeometry.outerGap, "a bottom bar leaves the tile area at the top")
        let relaunched = WindowManager(storage: dir)
        XCTAssertEqual(relaunched.barPosition, .bottom)
        XCTAssertEqual(relaunched.barBackground, .glassy)
        relaunched.setBarPosition(.top)
        XCTAssertEqual(ShellSight.areaOrigin(relaunched).y, ShellGeometry.waybarHeight + ShellGeometry.outerGap)
    }

    func testDoubleClickCycleStepsBackgroundAndPersists() {
        let wm = WindowManager(storage: dir)
        XCTAssertEqual(wm.barBackground, .none)
        wm.cycleBarBackground()
        XCTAssertEqual(wm.barBackground, .glassy)
        XCTAssertEqual(WindowManager(storage: dir).barBackground, .glassy, "glassy survives a relaunch")
        wm.cycleBarBackground()
        XCTAssertEqual(wm.barBackground, .opaque)
        XCTAssertEqual(WindowManager(storage: dir).barBackground, .opaque, "opaque survives a relaunch")
        wm.cycleBarBackground()
        XCTAssertEqual(wm.barBackground, .none)
        XCTAssertEqual(WindowManager(storage: dir).barBackground, .none)
    }

    func testDockOffAndPinsFromDockAndAppGridPersist() {
        let wm = WindowManager(storage: dir)
        wm.setDock(DockModel.setting(visibility: .off, in: wm.config.dock))
        wm.setDock(DockModel.setting(position: .left, in: wm.config.dock))
        XCTAssertFalse(wm.isDockPinned("calculator"))
        wm.toggleDockPin("calculator")      // AppGrid "Keep in Dock"
        XCTAssertTrue(wm.isDockPinned("calculator"))
        wm.toggleDockPin("notes")           // dock "Remove from Dock"
        XCTAssertFalse(wm.isDockPinned("notes"))
        let relaunched = WindowManager(storage: dir)
        XCTAssertEqual(DockModel.visibility(relaunched.config.dock), .off)
        XCTAssertEqual(DockModel.position(relaunched.config.dock), .left)
        XCTAssertTrue(relaunched.isDockPinned("calculator"))
        XCTAssertFalse(relaunched.isDockPinned("notes"))
        let items = DockModel.items(pinned: DockModel.normalizedPins(relaunched.config.dock), windows: [])
        XCTAssertTrue(items.contains { $0.id == "pin:calculator" })
    }

    func testBarBackgroundsRenderDifferently() throws {
        func png(_ background: BarBackground, _ position: BarPosition = .top) throws -> Data {
            let wm = WindowManager(storage: dir)
            wm.setBarBackground(background)
            wm.setBarPosition(position)
            let renderer = ImageRenderer(content: Waybar(wm: wm, wifi: wm.wifi).frame(width: 900, height: 90).background(Color.red))
            renderer.scale = 1
            return try XCTUnwrap(renderer.uiImage?.pngData())
        }
        let stock = try png(.none), opaque = try png(.opaque), glassy = try png(.glassy)
        XCTAssertNotEqual(stock, opaque)
        XCTAssertNotEqual(opaque, glassy)
        XCTAssertNotEqual(try png(.none, .bottom), stock, "the mist fades from the bottom edge for a bottom bar")
    }
}
