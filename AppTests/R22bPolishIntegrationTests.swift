import XCTest
import UIKit
import SwiftUI
@testable import OPad

/// R22b P2 polish: driven through the real WindowManager and the hosted ShellView.
@MainActor final class R22bPolishIntegrationTests: XCTestCase {
    private var dir: URL!

    override func setUp() {
        super.setUp()
        dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: dir)
        super.tearDown()
    }

    /// w-NEW-3 / d-N10: ⌥⌃M on a tiled workspace explains itself instead of doing nothing silently.
    func testMinimizeOnATiledWorkspaceShowsTheHint() throws {
        let wm = WindowManager(storage: dir)
        wm.desk.current = Workspace()
        _ = try XCTUnwrap(wm.open(.terminal))
        wm.run("minimize")
        XCTAssertTrue(wm.notifications.state.visible.contains { $0.title == MinimizeNotice.floatingOnly })
        XCTAssertNil(wm.desk.current.floating?.minimized.first)
    }

    /// NEW-4: Esc closes an open floating titlebar menu before anything else.
    func testEscapeClosesTheTitlebarMenu() throws {
        let wm = WindowManager(storage: dir)
        wm.desk.current = Workspace()
        let id = try XCTUnwrap(wm.open(.terminal))
        wm.titlebarMenu = id
        wm.run("escape")
        XCTAssertNil(wm.titlebarMenu)
        XCTAssertEqual(wm.desk.current.root?.tiles.count, 1, "Esc only closed the menu")
    }

    /// p-N5: a bar message clears itself instead of covering the clock for minutes.
    func testBarNoticeClearsItself() async throws {
        let wm = WindowManager(storage: dir)
        wm.notice = "Screensaver: no SSH host"
        XCTAssertFalse(wm.notice.isEmpty)
        try await Task.sleep(for: .seconds(BarNotice.status + 0.5))
        XCTAssertEqual(wm.notice, "")
    }
}
