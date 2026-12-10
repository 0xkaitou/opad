import UIKit
import XCTest
@testable import OPad

/// The polish sweep against a live window manager: Control API actions keep the screensaver away while polling does
/// not, and the toast's inset comes from the real tile frames so it never overhangs the focused tile.
@MainActor final class P2PolishIntegrationTests: XCTestCase {
    private var dir: URL!
    override func setUp() async throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    override func tearDown() async throws { try? FileManager.default.removeItem(at: dir) }

    func testControlActionsRecordActivityAndStatusDoesNot() throws {
        let wm = WindowManager(storage: dir)
        wm.desk.current = Workspace()
        let before = wm.screensaver.state.lastActivity
        _ = wm.control.execute(.status)
        XCTAssertEqual(wm.screensaver.state.lastActivity, before, "polling status leaves the idle clock alone")
        _ = wm.control.execute(.toast("Build finished"))
        XCTAssertEqual(wm.screensaver.state.lastActivity, before, "a toast is not the user")
        _ = wm.control.execute(.openTerminal(host: nil))
        XCTAssertGreaterThan(wm.screensaver.state.lastActivity, before)
        let after = wm.screensaver.state.lastActivity
        _ = wm.control.execute(.runPaletteAction("not-a-real-action"))
        XCTAssertGreaterThanOrEqual(wm.screensaver.state.lastActivity, after)
        _ = wm.control.execute(.switchWorkspace(2))
        XCTAssertGreaterThanOrEqual(wm.screensaver.state.lastActivity, after)
    }

    func testToastInsetStaysFixedAcrossTilingAndFloating() throws {
        let wm = WindowManager(storage: dir)
        wm.desk.current = Workspace()
        _ = try XCTUnwrap(wm.open(.notes))
        _ = try XCTUnwrap(wm.open(.notes))
        let width = wm.area.maxX + ShellGeometry.outerGap
        let tiledInset = NotificationStackLayout.trailingInset(screenWidth: width, tiles: wm.activeTileFrames)
        wm.run("layout")
        let floatingInset = NotificationStackLayout.trailingInset(screenWidth: width, tiles: wm.activeTileFrames)
        XCTAssertEqual(tiledInset, NotificationStackLayout.trailingInset)
        XCTAssertEqual(floatingInset, NotificationStackLayout.trailingInset)
    }

    func testNotesSendButtonSaysWhatItDoes() {
        XCTAssertEqual(NotesFooter.sendLabel, "Type in terminal")
    }
}
