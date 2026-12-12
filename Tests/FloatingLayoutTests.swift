import XCTest

final class FloatingLayoutTests: XCTestCase {
    let area = CGRect(x: 0, y: 0, width: 1400, height: 900)

    func testModeCycleAndParse() {
        XCTAssertEqual(WorkspaceLayoutMode.tiling.next(), .floating)
        XCTAssertEqual(WorkspaceLayoutMode.floating.next(), .scrolling)
        XCTAssertEqual(WorkspaceLayoutMode.scrolling.next(), .tiling)
        XCTAssertEqual(WorkspaceLayoutMode.tiling.next(backwards: true), .scrolling)
        XCTAssertEqual(WorkspaceLayoutMode.parse("floating"), .floating)
        XCTAssertEqual(WorkspaceLayoutMode.parse("scrolling"), .scrolling)
        XCTAssertEqual(WorkspaceLayoutMode.parse("dwindle"), .tiling)
        XCTAssertEqual(WorkspaceLayoutMode.parse(nil), .tiling)
    }

    func testOpenSizeCapsAndShares() {
        XCTAssertEqual(FloatingLayout.openSize(in: area), CGSize(width: 896, height: 612))
        let big = CGRect(x: 0, y: 0, width: 4000, height: 3000)
        XCTAssertEqual(FloatingLayout.openSize(in: big), CGSize(width: 1100, height: 760))
    }

    func testCascadeStepsDownRightAndWraps() {
        let a = FloatingLayout.openFrame(in: area, cascadeIndex: 0)
        let b = FloatingLayout.openFrame(in: area, cascadeIndex: 1)
        XCTAssertEqual(b.minX - a.minX, 36)
        XCTAssertEqual(b.minY - a.minY, 36)
        XCTAssertEqual(FloatingLayout.openFrame(in: area, cascadeIndex: 4), a)
        XCTAssertEqual(a.midX, area.midX, accuracy: 0.5)
    }

    func testFloatedKeepsTiledSpotInsetAndLowered() {
        let spot = CGRect(x: 0, y: 0, width: 600, height: 800)
        let f = FloatingLayout.floatedFrame(from: spot, in: area, cascadeIndex: 0)
        XCTAssertEqual(f, CGRect(x: 10, y: 40, width: 580, height: 750))
    }

    func testFloatedLoneWindowCentres() {
        let f = FloatingLayout.floatedFrame(from: area, in: area, cascadeIndex: 0)
        XCTAssertEqual(f.size, FloatingLayout.openSize(in: area))
    }

    func testClampKeepsTitlebarReachableAndMinSize() {
        let off = FloatingLayout.clamped(CGRect(x: -500, y: -500, width: 50, height: 50), in: area)
        XCTAssertEqual(off.minX, 0)
        XCTAssertEqual(off.minY, FloatingLayout.titlebarHeight)
        XCTAssertGreaterThanOrEqual(off.width, 160)
        XCTAssertGreaterThanOrEqual(off.height, 100)
        let far = FloatingLayout.clamped(CGRect(x: 5000, y: 5000, width: 300, height: 300), in: area)
        XCTAssertTrue(area.contains(far))
    }

    func testResizeHonoursMinSizeAndOppositeEdge() {
        let f = CGRect(x: 100, y: 100, width: 400, height: 300)
        let r = FloatingLayout.resized(f, edge: .left, by: CGSize(width: 1000, height: 0), in: area)
        XCTAssertEqual(r.maxX, f.maxX)
        XCTAssertEqual(r.width, 160)
        let g = FloatingLayout.resizedByKeys(f, dx: 100, dy: -25, in: area)
        XCTAssertEqual(g.size, CGSize(width: 500, height: 275))
        XCTAssertEqual(g.origin, f.origin)
    }

    func testRaiseAndCycle() {
        let ids = (0..<3).map { _ in UUID() }
        XCTAssertEqual(FloatingLayout.raised(ids[0], in: ids), [ids[1], ids[2], ids[0]])
        XCTAssertEqual(FloatingLayout.cycled(from: ids[2], in: ids), ids[0])
        XCTAssertEqual(FloatingLayout.cycled(from: ids[0], in: ids, backwards: true), ids[2])
        XCTAssertNil(FloatingLayout.cycled(from: nil, in: []))
    }

    func testTitlebarSitsAboveFrame() {
        let t = FloatingLayout.titlebar(of: CGRect(x: 10, y: 100, width: 300, height: 200))
        XCTAssertEqual(t, CGRect(x: 10, y: 70, width: 300, height: 30))
    }

    // MARK: Workspace integration

    func twoTileWorkspace() -> (Workspace, Tile, Tile) {
        var ws = Workspace()
        let a = Tile(kind: .terminal), b = Tile(kind: .web)
        ws.add(a, in: area); ws.add(b, in: area)
        return (ws, a, b)
    }

    func testSetModeFloatsEveryTileAndRestores() {
        var (ws, a, b) = twoTileWorkspace()
        ws.setMode(.floating, in: area)
        XCTAssertTrue(ws.isFloating)
        let frames = ws.floatingFrames(in: area)
        XCTAssertEqual(Set(frames.map(\.0.id)), [a.id, b.id])
        XCTAssertEqual(frames.last?.0.id, b.id, "focused tile is on top")
        ws.setMode(.tiling, in: area)
        XCTAssertFalse(ws.isFloating)
        XCTAssertNil(ws.floating)
        XCTAssertEqual(ws.root?.tiles.count, 2, "BSP tree survives the round trip")
    }

    func testRaiseMinimizeRestoreAndPrune() {
        var (ws, a, b) = twoTileWorkspace()
        ws.setMode(.floating, in: area)
        ws.raiseFloating(a.id)
        XCTAssertEqual(ws.floatingFrames(in: area).last?.0.id, a.id)
        XCTAssertEqual(ws.focus, a.id)
        ws.setMinimized(a.id, true)
        XCTAssertEqual(ws.floatingFrames(in: area).map(\.0.id), [b.id])
        XCTAssertEqual(ws.focus, b.id)
        ws.setMinimized(a.id, false)
        XCTAssertEqual(ws.floatingFrames(in: area).last?.0.id, a.id)
        ws.focus = b.id
        ws.close()
        ws.pruneFloating()
        XCTAssertEqual(ws.floating?.order, [a.id])
    }

    func testNewTileOpensCascadedAndMoveClamps() {
        var (ws, _, _) = twoTileWorkspace()
        ws.setMode(.floating, in: area)
        let c = Tile(kind: .notes)
        ws.add(c, in: area)
        ws.floatNewTile(c.id, in: area)
        XCTAssertEqual(ws.floating?.order.last, c.id)
        XCTAssertEqual(ws.floating?.frames[c.id]?.size, FloatingLayout.openSize(in: area))
        ws.setFloatingFrame(c.id, CGRect(x: 9000, y: 9000, width: 300, height: 300), in: area)
        XCTAssertTrue(area.contains(ws.floating!.frames[c.id]!))
    }

    func testFloatingStateCodableRoundTrip() throws {
        var (ws, _, _) = twoTileWorkspace()
        ws.setMode(.floating, in: area)
        let back = try JSONDecoder().decode(Workspace.self, from: JSONEncoder().encode(ws))
        XCTAssertEqual(back, ws)
    }

    func testRaiseFloatingUnminimizesMinimizedTile() {
        var (ws, a, _) = twoTileWorkspace()
        ws.setMode(.floating, in: area)
        ws.setMinimized(a.id, true)
        XCTAssertTrue(ws.floating?.minimized.contains(a.id) == true)
        ws.raiseFloating(a.id)
        XCTAssertFalse(ws.floating?.minimized.contains(a.id) == true, "raising a minimized floating window must unminimize it instead of stranding focus on a hidden tile")
        XCTAssertEqual(ws.focus, a.id)
        XCTAssertEqual(ws.floatingFrames(in: area).last?.0.id, a.id)
    }
}
