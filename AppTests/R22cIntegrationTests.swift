import XCTest
import UIKit
@testable import OPad

/// R22c: send and layout fixes driven through the real WindowManager.
@MainActor final class R22cIntegrationTests: XCTestCase {
    private var dir: URL!

    override func setUp() {
        super.setUp()
        dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: dir)
        super.tearDown()
    }

    /// w-NEW-W1: ⌥⇧N with nothing focused, or aimed at this workspace, is a quiet no-op, not a dead "send2" palette.
    func testSendWithNothingToMoveOpensNoPalette() throws {
        let wm = WindowManager(storage: dir)
        wm.desk.current = Workspace()
        XCTAssertNil(wm.currentTile)
        wm.run("send2")
        XCTAssertNil(wm.panel)
        XCTAssertEqual(wm.desk.active, 0)

        let id = try XCTUnwrap(wm.open(.terminal))
        wm.run("send\(wm.desk.active + 1)")
        XCTAssertNil(wm.panel, "sending to the current workspace does nothing")
        XCTAssertEqual(wm.desk.current.root?.tiles.map(\.id), [id])
    }

    func testSendWithEveryWindowMinimizedOpensNoPalette() throws {
        let wm = WindowManager(storage: dir)
        wm.desk.current = Workspace()
        _ = try XCTUnwrap(wm.open(.terminal))
        wm.desk.current.setMode(.floating, in: wm.area)
        wm.run("minimize")
        XCTAssertNil(wm.currentTile)
        wm.run("send3")
        XCTAssertNil(wm.panel)
    }

    /// w-NEW-W2: leaving an all-minimized floating workspace focuses a visible tile again.
    func testLayoutSwitchFromAllMinimizedReseedsFocus() throws {
        for steps in 1...2 { // floating → scrolling, floating → scrolling → tiling
            let wm = WindowManager(storage: dir)
            wm.desk.current = Workspace()
            let ids = [try XCTUnwrap(wm.open(.terminal)), try XCTUnwrap(wm.open(.terminal))]
            wm.desk.current.setMode(.floating, in: wm.area)
            wm.run("minimize"); wm.run("minimize")
            XCTAssertNil(wm.desk.current.focus)
            for _ in 0..<steps { wm.run("layout") }
            XCTAssertFalse(wm.desk.current.isFloating)
            let focus = try XCTUnwrap(wm.desk.current.focus, "a tiled layout always has a focused window")
            XCTAssertTrue(ids.contains(focus))
            XCTAssertNotNil(wm.currentTile)
        }
    }
}
