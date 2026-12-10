import XCTest

/// Track 3: finger-follow workspace drag, floating maximize/restore, dock pin toggle, browser shortcuts in the catalog.
final class BrowserTouchTests: XCTestCase {
    let area = CGRect(x: 0, y: 0, width: 1400, height: 900)

    // MARK: Workspace drag

    func testDragFollowsFingerOneToOneOnceHorizontal() {
        var drag = WorkspaceDrag(width: 1000, hasPrevious: true, hasNext: true)
        XCTAssertNil(drag.offset(for: CGPoint(x: -4, y: 1)), "inside the slop nothing moves")
        XCTAssertEqual(drag.offset(for: CGPoint(x: -40, y: 3)), -40)
        XCTAssertEqual(drag.axis, .horizontal)
        XCTAssertEqual(drag.offset(for: CGPoint(x: -312, y: 60)), -312, "once horizontal, vertical drift never stops the follow")
        XCTAssertEqual(drag.offset(for: CGPoint(x: 250, y: 0)), 250)
        XCTAssertEqual(drag.offset(for: CGPoint(x: -1600, y: 0)), -1000, "never past one workspace")
    }

    func testVerticalIntentLocksOut() {
        var drag = WorkspaceDrag(width: 1000, hasPrevious: true, hasNext: true)
        XCTAssertNil(drag.offset(for: CGPoint(x: 6, y: 14)))
        XCTAssertEqual(drag.axis, .vertical)
        XCTAssertNil(drag.offset(for: CGPoint(x: -400, y: 14)))
        XCTAssertNil(drag.settle(translation: CGPoint(x: -400, y: 14), velocity: CGPoint(x: -2000, y: 0)))
    }

    func testEdgeRubberBandsAndNeverCommits() {
        var drag = WorkspaceDrag(width: 1000, hasPrevious: false, hasNext: true)
        let small = drag.offset(for: CGPoint(x: 100, y: 0))!
        XCTAssertGreaterThan(small, 0)
        XCTAssertLessThan(small, 100, "past the first workspace the strip resists")
        let big = drag.offset(for: CGPoint(x: 900, y: 0))!
        XCTAssertGreaterThan(big, small)
        XCTAssertLessThan(big, 1000 * 0.4, "rubber band stays gentle")
        XCTAssertNil(drag.settle(translation: CGPoint(x: 900, y: 0), velocity: CGPoint(x: 3000, y: 0)), "nothing before ws 1")
        XCTAssertEqual(WorkspaceDrag.rubberBanded(-100, width: 1000), -small, accuracy: 0.001)
    }

    func testSettleSnapsByDistanceOrFlick() {
        var drag = WorkspaceDrag(width: 1000, hasPrevious: true, hasNext: true)
        _ = drag.offset(for: CGPoint(x: -20, y: 0))
        XCTAssertNil(drag.settle(translation: CGPoint(x: -200, y: 0), velocity: .zero), "short, slow: back home")
        XCTAssertEqual(drag.settle(translation: CGPoint(x: -320, y: 0), velocity: .zero), .next)
        XCTAssertEqual(drag.settle(translation: CGPoint(x: 320, y: 0), velocity: .zero), .previous)
        XCTAssertEqual(drag.settle(translation: CGPoint(x: -40, y: 0), velocity: CGPoint(x: -900, y: 0)), .next, "fast flick")
        XCTAssertNil(drag.settle(translation: CGPoint(x: -500, y: 0), velocity: CGPoint(x: 900, y: 0)), "thrown back: cancel")
    }

    // MARK: Floating maximize / restore

    func testTitlebarDoubleClickMaximizesAndRestores() {
        var ws = Workspace()
        let a = Tile(kind: .terminal), b = Tile(kind: .web)
        ws.add(a, in: area); ws.add(b, in: area)
        ws.setMode(.floating, in: area)
        let before = ws.floatingFrames(in: area).first { $0.0.id == a.id }!.1
        ws.toggleMaximized(a.id, in: area)
        XCTAssertTrue(ws.isMaximized(a.id))
        XCTAssertEqual(ws.focus, a.id)
        XCTAssertEqual(ws.floating?.order.last, a.id, "maximized window is raised")
        XCTAssertEqual(ws.floatingFrames(in: area).first { $0.0.id == a.id }!.1,
                       CGRect(x: 0, y: FloatingLayout.titlebarHeight, width: 1400, height: 900 - FloatingLayout.titlebarHeight))
        ws.toggleMaximized(a.id, in: area)
        XCTAssertFalse(ws.isMaximized(a.id))
        XCTAssertNil(ws.floating?.restore)
        XCTAssertEqual(ws.floatingFrames(in: area).first { $0.0.id == a.id }!.1, before)
    }

    func testDraggingMaximizedWindowForgetsRestoreAndPruneDropsClosed() {
        var ws = Workspace()
        let a = Tile(kind: .terminal), b = Tile(kind: .web)
        ws.add(a, in: area); ws.add(b, in: area)
        ws.setMode(.floating, in: area)
        ws.toggleMaximized(a.id, in: area)
        ws.setFloatingFrame(a.id, CGRect(x: 40, y: 80, width: 500, height: 400), in: area)
        XCTAssertFalse(ws.isMaximized(a.id))
        ws.toggleMaximized(b.id, in: area)
        ws.focus = b.id
        ws.close()
        ws.pruneFloating()
        XCTAssertNil(ws.floating?.restore)
    }

    func testFloatingStateDecodesWithoutRestoreKey() throws {
        let json = #"{"frames":[],"order":[],"minimized":[],"opened":2}"#
        let state = try JSONDecoder().decode(FloatingState.self, from: Data(json.utf8))
        XCTAssertNil(state.restore)
        XCTAssertEqual(state.opened, 2)
    }

    // MARK: Dock pin toggle

    func testDockPinToggleKeepsOtherKeysAndOrder() {
        let config = DockConfig(position: "left", visibility: "always", autohide: nil, pinned: nil)
        let unpinned = DockModel.togglingPin("notes", in: config)
        XCTAssertEqual(unpinned.pinned, ["terminal", "web", "files", "pencil", "settings"])
        XCTAssertEqual(unpinned.position, "left")
        XCTAssertEqual(unpinned.visibility, "always")
        let repinned = DockModel.togglingPin("notes", in: unpinned)
        XCTAssertEqual(repinned.pinned, ["terminal", "web", "files", "pencil", "settings", "notes"])
        XCTAssertEqual(DockModel.togglingPin("share", in: nil).pinned, DockModel.defaultPinned + ["share"])
    }

    // MARK: Browser shortcuts documented

    func testCatalogListsFindAndLinkSplit() {
        let entries = KeybindingsCatalog.sections(query: "", leader: .option).flatMap(\.items)
        XCTAssertEqual(entries.first { $0.id == "web-find" }?.shortcut, "⌘ F")
        XCTAssertEqual(entries.first { $0.id == "web-url" }?.shortcut, "⌘ L")
        XCTAssertNotNil(entries.first { $0.id == "web-link-split" })
        XCTAssertFalse(KeybindingsCatalog.sections(query: "split", leader: .option).isEmpty)
    }
}
