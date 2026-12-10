import XCTest

/// DHH's Omarchy 4.6 floating/tiling demo: tile one window at a time, float it back, workspace stays floating.
final class FloatTilingUXTests: XCTestCase {
    let area = CGRect(x: 0, y: 0, width: 1400, height: 900)

    private func floatingWorkspace(_ count: Int) -> (Workspace, [Tile]) {
        var ws = Workspace()
        var tiles: [Tile] = []
        for kind in [TileKind.terminal, .web, .notes, .pencil].prefix(count) {
            let t = Tile(kind: kind); ws.add(t, in: area); tiles.append(t)
        }
        ws.setMode(.floating, in: area)
        return (ws, tiles)
    }

    func testTilingOneWindowKeepsWorkspaceFloatingAndDropsItsTitlebar() {
        var (ws, t) = floatingWorkspace(3)
        XCTAssertTrue(ws.tileFloating(t[0].id))
        XCTAssertTrue(ws.isFloating)
        XCTAssertTrue(ws.isTiledOnFloating(t[0].id))
        XCTAssertEqual(Set(ws.floatingFrames(in: area).map(\.0.id)), [t[1].id, t[2].id], "only the others keep titlebars")
        let lone = ws.floatingTiledFrames(in: area)
        XCTAssertEqual(lone.map(\.0.id), [t[0].id])
        XCTAssertEqual(lone[0].1, area, "a single tiled window fills the area")
    }

    func testSecondTiledWindowSplitsFiftyFifty() {
        var (ws, t) = floatingWorkspace(3)
        ws.tileFloating(t[0].id); ws.tileFloating(t[1].id)
        let frames = ws.floatingTiledFrames(in: area)
        XCTAssertEqual(frames.count, 2)
        XCTAssertEqual(frames[0].1.width, frames[1].1.width, accuracy: 1)
        XCTAssertEqual(ws.floatingFrames(in: area).map(\.0.id), [t[2].id])
        XCTAssertTrue(ws.isFloating)
    }

    func testFloatingBackRestoresPreviousRect() {
        var (ws, t) = floatingWorkspace(2)
        let custom = CGRect(x: 300, y: 200, width: 500, height: 400)
        ws.setFloatingFrame(t[0].id, custom, in: area)
        ws.tileFloating(t[0].id)
        XCTAssertTrue(ws.floatTiled(t[0].id, in: area))
        XCTAssertFalse(ws.isTiledOnFloating(t[0].id))
        XCTAssertEqual(ws.floatingFrames(in: area).first { $0.0.id == t[0].id }?.1, custom)
        XCTAssertEqual(ws.floatingFrames(in: area).last?.0.id, t[0].id, "raised on top")
    }

    func testToggleFloatSingleFlipsBothWays() {
        var (ws, t) = floatingWorkspace(2)
        ws.toggleFloatSingle(t[1].id, in: area)
        XCTAssertTrue(ws.isTiledOnFloating(t[1].id))
        ws.toggleFloatSingle(t[1].id, in: area)
        XCTAssertFalse(ws.isTiledOnFloating(t[1].id))
    }

    func testFloatTiledWithoutPriorRectPlacesInsetOrCascade() {
        var (ws, t) = floatingWorkspace(2)
        ws.tileFloating(t[0].id)
        ws.floating?.lastFrames = nil
        ws.floatTiled(t[0].id, in: area)
        let frame = ws.floatingFrames(in: area).first { $0.0.id == t[0].id }!.1
        XCTAssertTrue(area.contains(frame))
        XCTAssertGreaterThanOrEqual(frame.minY, FloatingLayout.titlebarHeight)
    }

    func testInPlaceInsetVersusLoneWindowCascade() {
        let spot = CGRect(x: 0, y: 0, width: 690, height: 900)
        let inset = FloatingLayout.floatedFrame(from: spot, in: area, cascadeIndex: 0)
        XCTAssertEqual(inset, CGRect(x: 10, y: 40, width: 670, height: 850))
        let lone = FloatingLayout.floatedFrame(from: area, in: area, cascadeIndex: 1)
        XCTAssertEqual(lone.width, min(1100, (1400 * 0.64).rounded(.down)))
        XCTAssertEqual(lone.height, min(760, (900 * 0.68).rounded(.down)))
        XCTAssertEqual(lone.minX, area.midX - lone.width / 2 + 36, accuracy: 0.5)
    }

    func testModeToggleLeavesUnclaimedPopoutsFloating() {
        var ws = Workspace()
        let a = Tile(kind: .terminal), b = Tile(kind: .web), c = Tile(kind: .notes)
        for t in [a, b, c] { ws.add(t, in: area) }
        ws.popOut(b.id, in: area)
        ws.setMode(.floating, in: area)
        XCTAssertNotNil(ws.popouts, "pop-out stays recorded while the mode floats everything")
        ws.setMode(.tiling, in: area)
        XCTAssertTrue(ws.isPopped(b.id), "unclaimed window is still floating when the mode ends")
        XCTAssertFalse(ws.isPopped(a.id))
        XCTAssertEqual(Set(ws.tiledFrames(in: area).map(\.0.id)), [a.id, c.id])
    }

    func testTilingAPoppedWindowOnFloatingWorkspaceRetilesIt() {
        var ws = Workspace()
        let a = Tile(kind: .terminal), b = Tile(kind: .web)
        for t in [a, b] { ws.add(t, in: area) }
        ws.popOut(b.id, in: area)
        ws.setMode(.floating, in: area)
        ws.tileFloating(b.id)
        ws.setMode(.tiling, in: area)
        XCTAssertFalse(ws.isPopped(b.id))
        XCTAssertEqual(ws.tiledFrames(in: area).count, 2)
    }

    func testNewWindowUnmaximizesMaximizedSiblingAndCascades() {
        var (ws, t) = floatingWorkspace(1)
        ws.toggleMaximized(t[0].id, in: area)
        XCTAssertTrue(ws.isMaximized(t[0].id))
        let n = Tile(kind: .web)
        ws.add(n, in: area); ws.floatNewTile(n.id, in: area)
        XCTAssertFalse(ws.isMaximized(t[0].id))
        let opened = ws.floatingFrames(in: area).first { $0.0.id == n.id }!.1
        XCTAssertEqual(opened.size, FloatingLayout.openSize(in: area))
    }

    func testDoubleTapMaximizeAndMinimizeRestore() {
        var (ws, t) = floatingWorkspace(2)
        ws.toggleMaximized(t[0].id, in: area)
        XCTAssertEqual(ws.floatingFrames(in: area).first { $0.0.id == t[0].id }?.1, FloatingLayout.maximized(in: area))
        ws.toggleMaximized(t[0].id, in: area)
        XCTAssertFalse(ws.isMaximized(t[0].id))
        ws.setMinimized(t[1].id, true)
        XCTAssertEqual(ws.floatingFrames(in: area).map(\.0.id), [t[0].id])
        ws.setMinimized(t[1].id, false)
        XCTAssertEqual(ws.floatingFrames(in: area).last?.0.id, t[1].id)
    }

    func testClosingTiledWindowPrunesBookkeepingAndStateRoundTrips() throws {
        var (ws, t) = floatingWorkspace(2)
        ws.tileFloating(t[0].id)
        let back = try JSONDecoder().decode(Workspace.self, from: JSONEncoder().encode(ws))
        XCTAssertTrue(back.isTiledOnFloating(t[0].id))
        ws.focus = t[0].id; ws.close()
        XCTAssertNil(ws.floating?.tiled)
        XCTAssertNil(ws.floating?.lastFrames)
    }

    func testOneTimeHintCopyMatchesUpstream() {
        XCTAssertTrue(WindowTileHint.shouldShow(hinted: false))
        XCTAssertFalse(WindowTileHint.shouldShow(hinted: true))
        XCTAssertEqual(WindowTileHint.title, "Window tiled")
        XCTAssertEqual(WindowTileHint.body(), "Float it again using Option + Ctrl + T.")
        XCTAssertEqual(WindowTileHint.glyph, "\u{F106C}")
    }
}
