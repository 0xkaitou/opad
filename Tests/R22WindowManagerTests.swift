import XCTest

/// R22 fix A: close never kills a hidden window, minimize clears fullscreen, monocle is inert in Scrolling, and the
/// dock icon tap restores each minimized window in turn before cycling.
final class R22WindowManagerTests: XCTestCase {
    let area = CGRect(x: 10, y: 36, width: 1174, height: 780)

    private func floatingSpace(_ kinds: [TileKind]) -> (Workspace, [UUID]) {
        var ws = Workspace()
        for k in kinds { ws.add(Tile(kind: k), in: area) }
        ws.setMode(.floating, in: area)
        return (ws, ws.root?.tiles.map(\.id) ?? [])
    }

    func testCloseNeverKillsAMinimizedWindow() {
        var (ws, ids) = floatingSpace([.terminal, .web])
        ws.setMinimized(ids[0], true)
        ws.setMinimized(ids[1], true)
        let before = ws.root?.tiles.count
        ws.focus = ids[1] // even if a stale focus points at a hidden window
        ws.close()
        XCTAssertEqual(ws.root?.tiles.count, before, "closing with a hidden focus is a no-op")
    }

    func testClosingTheLastVisibleWindowLeavesNothingFocused() {
        var (ws, ids) = floatingSpace([.terminal, .web])
        ws.setMinimized(ids[0], true)
        ws.focus = ids[1]
        ws.close()
        XCTAssertEqual(ws.root?.tiles.map(\.id), [ids[0]])
        XCTAssertNil(ws.focus)
        ws.close()
        XCTAssertEqual(ws.root?.tiles.count, 1, "a second close cannot reach the hidden window")
        ws.setMinimized(ids[0], false)
        XCTAssertEqual(ws.focus, ids[0])
    }

    func testMinimizingAFullscreenWindowClearsFullscreen() {
        var (ws, ids) = floatingSpace([.terminal, .web])
        ws.focus = ids[1]
        ws.toggleFullscreen()
        XCTAssertTrue(ws.isFullscreen)
        ws.setMinimized(ids[1], true)
        XCTAssertFalse(ws.isFullscreen)
    }

    func testMonocleIsInertInScrollingAndNeverFiresLater() {
        var ws = Workspace()
        ws.add(Tile(kind: .web), in: area); ws.add(Tile(kind: .terminal), in: area)
        ws.setMode(.floating, in: area); ws.setMode(.scrolling, in: area)
        XCTAssertFalse(ws.toggleMonocle())
        XCTAssertFalse(ws.monocle)
        ws.setMode(.tiling, in: area)
        XCTAssertFalse(ws.monocle, "no delayed surprise after switching back to tiling")
        XCTAssertTrue(ws.toggleMonocle())
        XCTAssertTrue(ws.monocle)
    }

    func testDockTapRestoresMinimizedOneByOneThenCycles() {
        let a = UUID(), b = UUID(), c = UUID(), other = UUID()
        let tiles: [(id: UUID, kind: TileKind)] = [(a, .terminal), (other, .web), (b, .terminal), (c, .terminal)]
        XCTAssertEqual(DockModel.tapTarget(kind: .terminal, tiles: tiles, minimized: [b, a], focus: other), b)
        XCTAssertEqual(DockModel.tapTarget(kind: .terminal, tiles: tiles, minimized: [a], focus: b), a)
        // all visible: cycle in strip order, wrapping
        XCTAssertEqual(DockModel.tapTarget(kind: .terminal, tiles: tiles, minimized: [], focus: a), b)
        XCTAssertEqual(DockModel.tapTarget(kind: .terminal, tiles: tiles, minimized: [], focus: c), a)
        XCTAssertEqual(DockModel.tapTarget(kind: .terminal, tiles: tiles, minimized: [], focus: other), c)
        XCTAssertNil(DockModel.tapTarget(kind: .notes, tiles: tiles, minimized: [], focus: a))
    }
}

/// Opt+F fullscreen and Opt+Ctrl+F monocle on every kind of floating window.
final class R22ExpandedFloatingTests: XCTestCase {
    let area = CGRect(x: 10, y: 36, width: 1174, height: 780)

    private func tiling(_ kinds: [TileKind]) -> Workspace {
        var ws = Workspace()
        for k in kinds { ws.add(Tile(kind: k), in: area) }
        return ws
    }

    private func expandedFrame(_ ws: Workspace) -> CGRect? {
        guard let id = ws.focus else { return nil }
        return ws.tiledFramesIncludingExpanded(in: area).first { $0.0.id == id }?.1
    }

    func testPoppedOutFocusFillsTheAreaInFullscreenAndMonocle() {
        for pin in [false, true] {
            var ws = tiling([.terminal, .web])
            let id = ws.focus!
            ws.popOut(id, pin: pin, in: area)
            let popFrame = ws.popouts?.frames[id]
            XCTAssertNil(ws.tiledFrames(in: area).first { $0.0.id == id }, "popped tile has no BSP slot")
            ws.monocle = true
            XCTAssertEqual(expandedFrame(ws), area, "monocle, pin=\(pin)")
            XCTAssertFalse(PopoutLayer.placements(spaces: [ws], active: 0, area: area).contains { $0.tile.id == id }, "no titlebar copy")
            ws.monocle = false
            XCTAssertTrue(ws.toggleFullscreen())
            XCTAssertEqual(expandedFrame(ws), area, "fullscreen, pin=\(pin)")
            XCTAssertTrue(PopoutLayer.placements(spaces: [ws], active: 0, area: area).isEmpty)
            ws.toggleFullscreen()
            XCTAssertEqual(ws.popouts?.frames[id], popFrame, "exact pop-out frame restored")
            XCTAssertTrue(PopoutLayer.placements(spaces: [ws], active: 0, area: area).contains { $0.tile.id == id })
        }
    }

    func testNonFocusedWindowsStayHiddenWhileExpanded() {
        var ws = tiling([.terminal, .web, .notes])
        let popped = ws.root!.tiles[0].id
        ws.popOut(popped, in: area)
        ws.focus = ws.root!.tiles[1].id
        ws.isFullscreen = true
        XCTAssertTrue(PopoutLayer.placements(spaces: [ws], active: 0, area: area).isEmpty, "fullscreen hides pop-outs")
        XCTAssertEqual(ws.tiledFramesIncludingExpanded(in: area).filter { $0.0.id == ws.focus }.first?.1.width ?? 0, ws.tiledFrames(in: area).first { $0.0.id == ws.focus }?.1.width)
    }

    func testFloatingWorkspaceWindowsExpandAndRestore() {
        var ws = tiling([.terminal, .web])
        ws.setMode(.floating, in: area)
        let id = ws.focus!
        let before = ws.floatingFrames(in: area).first { $0.0.id == id }?.1
        ws.isFullscreen = true
        XCTAssertNotNil(expandedFrame(ws), "focused window keeps a placement; the shell expands it to the full bounds")
        ws.isFullscreen = false
        ws.monocle = true
        XCTAssertNotNil(expandedFrame(ws), "focused window keeps a placement; the shell expands it to the full bounds")
        ws.monocle = false
        XCTAssertEqual(ws.floatingFrames(in: area).first { $0.0.id == id }?.1, before)
        // maximized (□) window as well
        ws.toggleMaximized(id, in: area)
        ws.isFullscreen = true
        XCTAssertNotNil(expandedFrame(ws), "focused window keeps a placement; the shell expands it to the full bounds")
    }
}
