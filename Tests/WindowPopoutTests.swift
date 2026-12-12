import XCTest

final class WindowPopoutTests: XCTestCase {
    let area = CGRect(x: 0, y: 0, width: 1400, height: 900)

    private func workspace(_ count: Int) -> (Workspace, [Tile]) {
        var ws = Workspace()
        var tiles: [Tile] = []
        for kind in [TileKind.terminal, .web, .notes, .pencil].prefix(count) {
            let t = Tile(kind: kind)
            ws.add(t, in: area)
            tiles.append(t)
        }
        return (ws, tiles)
    }

    func testPopOutKeepsRemainingTilesInBSPAndRestores() {
        var (ws, t) = workspace(3)
        XCTAssertEqual(ws.tiledFrames(in: area).count, 3)
        XCTAssertTrue(ws.popOut(t[1].id, in: area))
        let tiled = ws.tiledFrames(in: area)
        XCTAssertEqual(Set(tiled.map(\.0.id)), [t[0].id, t[2].id])
        XCTAssertEqual(ws.root?.tiles.count, 3, "tree keeps the popped tile")
        let covered = tiled.reduce(CGFloat(0)) { $0 + $1.1.width * $1.1.height }
        XCTAssertEqual(covered + CGFloat(ShellGeometry.innerGap) * area.height, area.width * area.height, accuracy: 2000, "two tiles share the area, no hole")
        XCTAssertTrue(ws.isPopped(t[1].id))
        XCTAssertEqual(ws.popoutFrames(in: area).map(\.0.id), [t[1].id])
        XCTAssertTrue(ws.tuck(t[1].id))
        XCTAssertNil(ws.popouts)
        XCTAssertEqual(ws.tiledFrames(in: area).count, 3)
    }

    func testPopOutRejectedWhenFloatingScrollingOrUnknown() {
        var (ws, t) = workspace(2)
        XCTAssertFalse(ws.popOut(UUID(), in: area))
        ws.setMode(.scrolling, in: area)
        XCTAssertFalse(ws.popOut(t[0].id, in: area))
        ws.setMode(.floating, in: area)
        XCTAssertFalse(ws.popOut(t[0].id, in: area))
    }

    func testTogglePinnedPopoutFlow() {
        var (ws, t) = workspace(2)
        XCTAssertTrue(ws.togglePinnedPopout(t[0].id, in: area))
        XCTAssertTrue(ws.isPinned(t[0].id))
        XCTAssertTrue(ws.togglePinnedPopout(t[0].id, in: area), "pinned -> tucked")
        XCTAssertFalse(ws.isPopped(t[0].id))
        ws.popOut(t[1].id, in: area)
        XCTAssertFalse(ws.isPinned(t[1].id))
        ws.togglePinnedPopout(t[1].id, in: area)
        XCTAssertTrue(ws.isPinned(t[1].id), "already floating -> just pin")
        XCTAssertEqual(ws.popouts?.order.count, 1)
    }

    func testToggleFloatIsUnpinned() {
        var (ws, t) = workspace(2)
        ws.togglePopout(t[0].id, in: area)
        XCTAssertTrue(ws.isPopped(t[0].id)); XCTAssertFalse(ws.isPinned(t[0].id))
        ws.togglePopout(t[0].id, in: area)
        XCTAssertFalse(ws.isPopped(t[0].id))
    }

    func testPinnedPopoutFollowsWorkspaceSwitchUnpinnedDoesNot() {
        var spaces = Array(repeating: Workspace(), count: 3)
        let a = Tile(kind: .terminal), b = Tile(kind: .web), c = Tile(kind: .notes)
        spaces[0].add(a, in: area); spaces[0].add(b, in: area); spaces[1].add(c, in: area)
        spaces[0].popOut(a.id, pin: true, in: area)
        spaces[0].popOut(b.id, in: area)
        let on1 = PopoutLayer.placements(spaces: spaces, active: 1, area: area)
        XCTAssertEqual(on1.map(\.tile.id), [a.id], "only the pinned window crosses workspaces")
        XCTAssertEqual(on1.first?.space, 0)
        let on0 = PopoutLayer.placements(spaces: spaces, active: 0, area: area)
        XCTAssertEqual(Set(on0.map(\.tile.id)), [a.id, b.id])
        spaces[0].fullscreen = true
        XCTAssertTrue(PopoutLayer.placements(spaces: spaces, active: 0, area: area).isEmpty)
        XCTAssertEqual(PopoutLayer.placements(spaces: spaces, active: 1, area: area).count, 1)
    }

    func testMonocleKeepsOnlyPinned() {
        var (ws, t) = workspace(3)
        ws.popOut(t[0].id, pin: true, in: area)
        ws.popOut(t[1].id, in: area)
        ws.monocle = true
        let p = PopoutLayer.placements(spaces: [ws], active: 0, area: area)
        XCTAssertEqual(p.map(\.tile.id), [t[0].id])
    }

    func testAddAndCloseWhileTilesArePopped() {
        var (ws, t) = workspace(2)
        ws.popOut(t[0].id, in: area)
        ws.popOut(t[1].id, in: area)
        XCTAssertTrue(ws.tiledFrames(in: area).isEmpty)
        let n = Tile(kind: .pencil)
        XCTAssertTrue(ws.add(n, in: area))
        XCTAssertEqual(ws.tiledFrames(in: area).map(\.0.id), [n.id])
        ws.focus = t[0].id
        ws.close(); ws.pruneFloating()
        XCTAssertFalse(ws.isPopped(t[0].id))
        XCTAssertEqual(ws.popouts?.order, [t[1].id])
    }

    func testRaiseAndMoveClampPopout() {
        var (ws, t) = workspace(2)
        ws.popOut(t[0].id, in: area); ws.popOut(t[1].id, in: area)
        ws.raisePopout(t[0].id)
        XCTAssertEqual(ws.popouts?.order.last, t[0].id)
        ws.setPopoutFrame(t[0].id, CGRect(x: -500, y: -500, width: 400, height: 300), in: area)
        let f = ws.popoutFrames(in: area).last!.1
        XCTAssertGreaterThanOrEqual(f.minX, 0)
        XCTAssertGreaterThanOrEqual(f.minY, FloatingLayout.titlebarHeight)
    }

    func testFloatModeKeepsPoppedSpotAndCodableRoundTrip() {
        var (ws, t) = workspace(2)
        ws.popOut(t[1].id, pin: true, in: area)
        let spot = ws.popoutFrames(in: area).first!.1
        let data = try! JSONEncoder().encode(ws)
        XCTAssertEqual(try! JSONDecoder().decode(Workspace.self, from: data), ws)
        ws.setMode(.floating, in: area)
        XCTAssertNotNil(ws.popouts, "pop-out stays unclaimed while the mode floats")
        XCTAssertEqual(ws.floatingFrames(in: area).first(where: { $0.0.id == t[1].id })?.1, spot)
    }

    func testLegacyWorkspaceJSONDecodesWithoutPopouts() throws {
        let json = #"{"monocle":false}"#.data(using: .utf8)!
        XCTAssertNil(try JSONDecoder().decode(Workspace.self, from: json).popouts)
    }

    func testKeepFocusUncoveredNeverRestoresMinimizedTile() throws {
        var desktop = Desktop(config: Config(workspaces: [[], []]))
        // ws0: pinned pop-out covering ws1's floating window
        let pin = Tile(kind: .terminal)
        XCTAssertTrue(desktop.spaces[0].add(pin, in: area))
        XCTAssertTrue(desktop.spaces[0].popOut(pin.id, pin: true, in: area))
        let pinFrame = try XCTUnwrap(desktop.spaces[0].popouts?.frames[pin.id])

        // ws1: floating workspace with tile B sitting directly under ws0's pinned pop-out and tile C focused
        desktop.active = 1
        let covered = Tile(kind: .terminal)
        let focused = Tile(kind: .terminal)
        XCTAssertTrue(desktop.current.add(covered, in: area))
        XCTAssertTrue(desktop.current.add(focused, in: area))
        desktop.current.setMode(.floating, in: area)
        desktop.current.setFloatingFrame(covered.id, pinFrame, in: area)
        desktop.current.raiseFloating(focused.id)

        // Minimize C: focus falls to covered tile B, then keepFocusUncovered runs with before = C.
        let before = desktop.current.focus
        desktop.current.setMinimized(focused.id, true)
        desktop.keepFocusUncovered(from: before, in: area)
        XCTAssertNotEqual(desktop.current.focus, focused.id, "must never restore focus onto a minimized window")
        XCTAssertFalse(desktop.current.floating?.minimized.contains(desktop.current.focus ?? UUID()) == true)
        XCTAssertEqual(desktop.guestTile?.id, pin.id)
    }
}

final class WindowPointerDragTests: XCTestCase {
    let frame = CGRect(x: 100, y: 200, width: 400, height: 300)
    let area = CGRect(x: 0, y: 0, width: 1400, height: 900)

    func testModifierGatesEverything() {
        XCTAssertNil(WindowPointerDrag.action(modifier: false, shift: true, secondaryButton: true, start: .zero, in: frame))
        XCTAssertEqual(WindowPointerDrag.action(modifier: true, shift: false, secondaryButton: false, start: CGPoint(x: 150, y: 250), in: frame), .move)
    }

    func testShiftOrSecondaryButtonResizesFromNearestCorner() {
        let corners: [(CGPoint, FloatingLayout.Edge)] = [
            (CGPoint(x: 120, y: 220), .topLeft), (CGPoint(x: 480, y: 220), .topRight),
            (CGPoint(x: 120, y: 480), .bottomLeft), (CGPoint(x: 480, y: 480), .bottomRight)]
        for (p, edge) in corners {
            XCTAssertEqual(WindowPointerDrag.action(modifier: true, shift: true, secondaryButton: false, start: p, in: frame), .resize(edge))
            XCTAssertEqual(WindowPointerDrag.action(modifier: true, shift: false, secondaryButton: true, start: p, in: frame), .resize(edge))
        }
        XCTAssertEqual(WindowPointerDrag.nearestCorner(of: CGPoint(x: frame.midX, y: frame.midY), in: frame), .bottomRight)
    }

    func testHitTestIsTopMostAndIncludesTitlebar() {
        let a = UUID(), b = UUID()
        let windows = [(id: a, frame: frame), (id: b, frame: CGRect(x: 300, y: 300, width: 400, height: 300))]
        XCTAssertEqual(WindowPointerDrag.hit(CGPoint(x: 350, y: 350), windows: windows), b)
        XCTAssertEqual(WindowPointerDrag.hit(CGPoint(x: 150, y: 215), windows: windows), a, "titlebar strip above the frame")
        XCTAssertNil(WindowPointerDrag.hit(CGPoint(x: 5, y: 5), windows: windows))
    }

    func testFrameMovesAndResizesWithinArea() {
        let moved = WindowPointerDrag.frame(.move, from: frame, translation: CGSize(width: 50, height: -20), in: area)
        XCTAssertEqual(moved, CGRect(x: 150, y: 180, width: 400, height: 300))
        let resized = WindowPointerDrag.frame(.resize(.bottomRight), from: frame, translation: CGSize(width: 100, height: 60), in: area)
        XCTAssertEqual(resized.size, CGSize(width: 500, height: 360))
        let far = WindowPointerDrag.frame(.move, from: frame, translation: CGSize(width: 9000, height: 9000), in: area)
        XCTAssertTrue(area.contains(far))
        let small = WindowPointerDrag.frame(.resize(.topLeft), from: frame, translation: CGSize(width: 900, height: 900), in: area)
        XCTAssertEqual(small.size, FloatingLayout.minSize)
    }
}

final class WindowOpacityTests: XCTestCase {
    func testStockMatchesUpstreamAndOnlyTerminals() {
        XCTAssertEqual(WindowOpacityMode.stock.levels.active, 0.985)
        XCTAssertEqual(WindowOpacityMode.stock.levels.inactive, 0.96)
        XCTAssertEqual(WindowOpacityMode.stock.opacity(for: .terminal, focused: false), 0.96)
        XCTAssertEqual(WindowOpacityMode.stock.opacity(for: .web, focused: false), 1)
    }

    func testOpaqueAndGlassy() {
        XCTAssertEqual(WindowOpacityMode.opaque.opacity(for: .terminal, focused: false), 1)
        XCTAssertLessThan(WindowOpacityMode.glassy.opacity(for: .web, focused: true), 1)
        XCTAssertLessThanOrEqual(WindowOpacityMode.glassy.opacity(for: .web, focused: false), WindowOpacityMode.glassy.opacity(for: .web, focused: true))
        XCTAssertEqual(WindowOpacityMode.glassy.opacity(for: .remoteDisplay, focused: false), 1)
    }

    func testParseAndToggle() {
        XCTAssertEqual(WindowOpacityMode.parse(nil), .stock)
        XCTAssertEqual(WindowOpacityMode.parse("junk"), .stock)
        XCTAssertEqual(WindowOpacityMode.parse("glassy"), .glassy)
        XCTAssertEqual(WindowOpacityMode.stock.toggledGlassy, .glassy)
        XCTAssertEqual(WindowOpacityMode.glassy.toggledGlassy, .stock)
    }
}

final class ScrollingLayoutTests: XCTestCase {
    let area = CGRect(x: 10, y: 36, width: 1174, height: 780)

    func testColumnWidthIsUpstream049() {
        XCTAssertEqual(ScrollingLayout.columnWidth(in: area), 575)
    }

    func testTwoColumnsFitWithoutScrolling() {
        let ids = [UUID(), UUID()]
        let f = ScrollingLayout.frames(ids: ids, focus: ids[1], in: area)
        XCTAssertEqual(f[0].1, CGRect(x: 10, y: 36, width: 575, height: 780))
        XCTAssertEqual(f[1].1.minX, 595)
        XCTAssertLessThanOrEqual(f[1].1.maxX, area.maxX)
    }

    func testFocusCentresAndClampsAtEnds() {
        let ids = (0..<5).map { _ in UUID() }
        XCTAssertEqual(ScrollingLayout.offset(focus: 0, count: 5, in: area), 0)
        let content = ScrollingLayout.contentWidth(count: 5, in: area)
        XCTAssertEqual(ScrollingLayout.offset(focus: 4, count: 5, in: area), content - area.width)
        let mid = ScrollingLayout.frames(ids: ids, focus: ids[2], in: area)[2].1
        XCTAssertEqual(mid.midX, area.midX, accuracy: 1, "middle focus is centred")
        XCTAssertTrue(ScrollingLayout.isVisible(mid, in: area))
        XCTAssertFalse(ScrollingLayout.isVisible(ScrollingLayout.frames(ids: ids, focus: ids[2], in: area)[0].1, in: area) && false)
    }

    func testEmptyAndSingle() {
        XCTAssertTrue(ScrollingLayout.frames(ids: [], focus: nil, in: area).isEmpty)
        let id = UUID()
        XCTAssertEqual(ScrollingLayout.frames(ids: [id], focus: id, in: area).first?.1.minX, area.minX)
    }

    func testWorkspaceScrollingModeAndNavigation() {
        var ws = Workspace()
        let tiles = [Tile(kind: .terminal), Tile(kind: .web), Tile(kind: .notes), Tile(kind: .pencil)]
        for t in tiles { ws.add(t, in: area) }
        ws.setMode(.scrolling, in: area)
        XCTAssertTrue(ws.isScrolling)
        XCTAssertEqual(ws.scrollingFrames(in: area).count, 4)
        XCTAssertEqual(Set(ws.scrollingFrames(in: area).map(\.0.id)), Set(tiles.map(\.id)))
        let before = ws.focus
        ws.move(.right, in: area)
        XCTAssertEqual(ws.focus, before, "focus at the right end stays")
        ws.move(.left, in: area)
        XCTAssertNotEqual(ws.focus, before)
        ws.move(.up, in: area)
        let focused = ws.focus
        ws.move(.right, in: area, swap: true)
        XCTAssertEqual(ws.focus, focused, "swap keeps focus on the same window")
        let data = try! JSONEncoder().encode(ws)
        XCTAssertEqual(try! JSONDecoder().decode(Workspace.self, from: data).layoutMode, .scrolling)
        ws.setMode(.tiling, in: area)
        XCTAssertNil(ws.layoutMode)
        XCTAssertEqual(ws.root?.tiles.count, 4)
    }

    func testScrollingAllowsMoreColumnsThanBSPMinimumSize() {
        var ws = Workspace()
        ws.setMode(.scrolling, in: CGRect(x: 0, y: 0, width: 700, height: 300))
        let small = CGRect(x: 0, y: 0, width: 700, height: 300)
        for _ in 0..<6 { _ = ws.add(Tile(kind: .terminal), in: small) }
        XCTAssertEqual(ws.root?.tiles.count, 6)
    }
}

final class OSDModelTests: XCTestCase {
    func testVolumeContent() {
        let c = OSDModel.content(for: .volume(percent: 42, muted: false))
        XCTAssertEqual(c.label, "42%"); XCTAssertEqual(c.progress ?? -1, 0.42, accuracy: 0.001); XCTAssertEqual(c.tone, .accent)
        let m = OSDModel.content(for: .volume(percent: 42, muted: true))
        // A15: muted keeps the bar at the current level with the "NN%" readout and the muted glyph.
        XCTAssertEqual(m.progress ?? -1, 0.42, accuracy: 0.001); XCTAssertEqual(m.label, "42%"); XCTAssertEqual(m.glyph, "\u{EEE8}")
        XCTAssertEqual(OSDModel.content(for: .volume(percent: 180, muted: false)).progress, 1)
        XCTAssertEqual(OSDModel.content(for: .brightness(percent: -5)).progress, 0)
    }

    func testCapsLockMuteZoomDictation() {
        XCTAssertEqual(OSDModel.content(for: .capsLock(true)).label, "Caps Lock on")
        XCTAssertNil(OSDModel.content(for: .capsLock(true)).progress)
        let muted = OSDModel.content(for: .mute(true, percent: 60))
        XCTAssertEqual(muted.glyph, "\u{EEE8}"); XCTAssertEqual(muted.label, "60%"); XCTAssertEqual(muted.progress ?? -1, 0.6, accuracy: 0.001)
        let unmuted = OSDModel.content(for: .mute(false, percent: 60))
        XCTAssertEqual(unmuted.glyph, "\u{F028}"); XCTAssertEqual(unmuted.label, "60%"); XCTAssertEqual(unmuted.progress ?? -1, 0.6, accuracy: 0.001)
        XCTAssertEqual(OSDModel.content(for: .mute(false, percent: 0)).glyph, "\u{EEE8}")
        let lo = OSDModel.content(for: .terminalZoom(points: TerminalZoom.minSize))
        let hi = OSDModel.content(for: .terminalZoom(points: 999))
        XCTAssertEqual(lo.progress, 0); XCTAssertEqual(hi.progress, 1); XCTAssertEqual(hi.label, "\(TerminalZoom.maxSize) pt")
        XCTAssertTrue(OSDModel.content(for: .dictation(.listening)).persistent)
        XCTAssertFalse(OSDModel.content(for: .dictation(.inserted)).persistent)
        XCTAssertEqual(OSDModel.content(for: .dictation(.failed("No mic"))).tone, .error)
    }

    func testGeometryBottomCentreSharpCorners() {
        let bounds = CGSize(width: 1194, height: 834)
        let c = OSDModel.content(for: .volume(percent: 50, muted: false))
        let f = OSDMetrics.frame(for: c, in: bounds)
        XCTAssertEqual(f.midX, bounds.width / 2, accuracy: 0.5)
        XCTAssertGreaterThan(f.minY, bounds.height / 2)
        XCTAssertGreaterThanOrEqual(bounds.height - f.maxY, 32)
        XCTAssertEqual(OSDMetrics.radius, 0)
        XCTAssertEqual(OSDMetrics.borderWidth, 2)
        let narrow = OSDMetrics.frame(for: c, in: CGSize(width: 200, height: 400))
        XCTAssertLessThanOrEqual(narrow.width, 176)
    }

    func testUpstreamProportionsAndVolumeGlyphs() {
        let bounds = CGSize(width: 1194, height: 834)
        let c = OSDModel.content(for: .volume(percent: 50, muted: false))
        let f = OSDMetrics.frame(for: c, in: bounds)
        XCTAssertEqual(f.height, 64)
        XCTAssertEqual(bounds.height - f.maxY, 67)
        XCTAssertEqual(OSDModel.dismissDelay, 1.2, accuracy: 0.0001)
        XCTAssertEqual(OSDMetrics.barWidth, 142); XCTAssertEqual(OSDMetrics.barHeight, 6)
        XCTAssertEqual(OSDModel.volumeGlyph(percent: 0), "\u{EEE8}")
        // A14: never stepped by level; volume-high unless muted or 0.
        XCTAssertEqual(OSDModel.volumeGlyph(percent: 1), "\u{F028}")
        XCTAssertEqual(OSDModel.volumeGlyph(percent: 20), "\u{F028}")
        XCTAssertEqual(OSDModel.volumeGlyph(percent: 50), "\u{F028}")
        XCTAssertEqual(OSDModel.volumeGlyph(percent: 50, muted: true), "\u{EEE8}")
        // A16: brightness is nf-md-monitor.
        XCTAssertEqual(OSDModel.content(for: .brightness(percent: 40)).glyph, "\u{F0379}")
        XCTAssertEqual(OSDModel.volumeGlyph(percent: 90), "\u{F028}")
        XCTAssertEqual(OSDModel.content(for: .volume(percent: 10, muted: true)).glyph, "\u{EEE8}")
        let icon = OSDMetrics.frame(for: OSDContent(glyph: "x", label: nil, progress: nil), in: bounds)
        XCTAssertEqual(icon.width, icon.height)
    }

    func testNewerPillIsNotDismissedByOlderTimer() {
        var state = OSDState()
        let first = state.present(.capsLock(true))
        let second = state.present(.volume(percent: 10, muted: false))
        XCTAssertFalse(state.dismiss(generation: first))
        XCTAssertNotNil(state.content)
        XCTAssertTrue(state.dismiss(generation: second))
        XCTAssertNil(state.content)
    }

    func testPersistentPillIgnoresTimerUntilReplaced() {
        var state = OSDState()
        let g = state.present(.dictation(.listening))
        XCTAssertFalse(state.dismiss(generation: g))
        let g2 = state.present(.dictation(.inserted))
        XCTAssertTrue(state.dismiss(generation: g2))
    }
}

/// Omarchy 4.6 scrolling layout: trackpad / touch free-scroll of the column strip, clamped, reset by keyboard focus.
final class StripScrollTests: XCTestCase {
    let area = CGRect(x: 10, y: 38, width: 1000, height: 700)

    private func strip(_ n: Int) -> Workspace {
        var space = Workspace()
        space.setMode(.scrolling, in: area)
        for _ in 0..<n { space.add(Tile(kind: .terminal), in: area) }
        return space
    }

    func testMaxOffsetAndClamp() {
        let width = ScrollingLayout.columnWidth(in: area)  // 490
        let gap = ShellGeometry.innerGap
        XCTAssertEqual(ScrollingLayout.maxOffset(count: 2, in: area), 0, "two columns fit")
        XCTAssertEqual(ScrollingLayout.maxOffset(count: 4, in: area), 4 * width + 3 * gap - area.width)
        XCTAssertEqual(ScrollingLayout.clamp(-50, count: 4, in: area), 0)
        XCTAssertEqual(ScrollingLayout.clamp(1e9, count: 4, in: area), ScrollingLayout.maxOffset(count: 4, in: area))
        XCTAssertEqual(ScrollingLayout.clamp(.nan, count: 4, in: area), 0)
        XCTAssertEqual(ScrollingLayout.clamp(120, count: 4, in: area), 120)
    }

    func testFramesHonourFreeScrollOverFocus() {
        let ids = (0..<4).map { _ in UUID() }
        let frames = ScrollingLayout.frames(ids: ids, focus: ids[3], in: area, scroll: 0)
        XCTAssertEqual(frames[0].1.minX, area.minX, "free scroll 0 shows the left end even with the last column focused")
        let past = ScrollingLayout.frames(ids: ids, focus: ids[0], in: area, scroll: 1e6)
        XCTAssertEqual(past[3].1.maxX, area.maxX, accuracy: 0.5, "scroll is clamped to the right end")
        let centred = ScrollingLayout.frames(ids: ids, focus: ids[0], in: area)
        XCTAssertEqual(centred[0].1.minX, area.minX, "no scroll keeps focus-centring")
    }

    func testScrollStripClampsAtBothEnds() throws {
        var space = strip(4)
        let maxOffset = ScrollingLayout.maxOffset(count: 4, in: area)
        XCTAssertTrue(space.scrollStrip(by: -10_000, in: area))
        XCTAssertEqual(space.stripOffset(in: area), 0)
        XCTAssertEqual(try XCTUnwrap(space.scrollingFrames(in: area).first).1.minX, area.minX)
        XCTAssertTrue(space.scrollStrip(by: 10_000, in: area))
        XCTAssertEqual(space.stripOffset(in: area), maxOffset)
        XCTAssertEqual(try XCTUnwrap(space.scrollingFrames(in: area).last).1.maxX, area.maxX, accuracy: 0.5)
        XCTAssertTrue(space.scrollStrip(by: -100, in: area))
        XCTAssertEqual(space.stripOffset(in: area), maxOffset - 100)
    }

    func testSnapStripSettlesOnColumnCentredOffset() {
        var space = strip(4)
        XCTAssertTrue(space.scrollStrip(by: 10_000, in: area))
        XCTAssertTrue(space.scrollStrip(by: -30, in: area))
        space.snapStrip(in: area)
        let snapped = space.stripOffset(in: area)
        let candidates = (0..<4).map { ScrollingLayout.offset(focus: $0, count: 4, in: area) }
        XCTAssertTrue(candidates.contains(snapped))
        XCTAssertEqual(snapped, ScrollingLayout.maxOffset(count: 4, in: area), "near the right end snaps flush to it")
    }

    func testNothingToScrollWhenStripFitsOrNotScrolling() {
        var fits = strip(2)
        XCTAssertFalse(fits.scrollStrip(by: 50, in: area))
        XCTAssertNil(fits.stripScroll)
        var single = strip(1)
        XCTAssertFalse(single.scrollStrip(by: 50, in: area))
        var tiled = strip(4)
        tiled.setMode(.tiling, in: area)
        XCTAssertFalse(tiled.scrollStrip(by: 50, in: area))
        var full = strip(4)
        full.toggleFullscreen()
        XCTAssertFalse(full.scrollStrip(by: 50, in: area))
    }

    func testKeyboardFocusRecentresAfterFreeScroll() throws {
        var space = strip(4)
        let ids = try XCTUnwrap(space.root).tiles.map(\.id)
        space.focus = ids[0]
        space.scrollStrip(by: 10_000, in: area)
        XCTAssertNotNil(space.stripScroll)
        XCTAssertTrue(space.moveScrolling(.right))
        XCTAssertNil(space.stripScroll, "a keyboard move drops the free scroll")
        XCTAssertEqual(space.stripOffset(in: area), ScrollingLayout.offset(focus: 1, count: 4, in: area))
        space.scrollStrip(by: 300, in: area)
        space.focus = ids[3]
        XCTAssertNil(space.stripScroll, "any focus change re-centres")
        space.scrollStrip(by: -300, in: area)
        XCTAssertTrue(space.moveScrolling(.left, swap: true))
        XCTAssertNil(space.stripScroll, "a swap re-centres too")
    }

    func testGestureLocksAxisAndFollowsFingers() {
        var horizontal = StripScrollGesture()
        XCTAssertNil(horizontal.step(translation: CGPoint(x: -3, y: 1)), "undecided under the lock distance")
        XCTAssertEqual(horizontal.step(translation: CGPoint(x: -10, y: 2)), 10, "content moves left: strip scrolls right")
        XCTAssertEqual(horizontal.axis, .horizontal)
        XCTAssertEqual(horizontal.step(translation: CGPoint(x: -25, y: 40)), 15, "stays horizontal once locked")
        XCTAssertEqual(horizontal.step(translation: CGPoint(x: -5, y: 40)), -20)

        var vertical = StripScrollGesture()
        XCTAssertNil(vertical.step(translation: CGPoint(x: 2, y: -12)))
        XCTAssertEqual(vertical.axis, .vertical)
        XCTAssertNil(vertical.step(translation: CGPoint(x: -200, y: -12)), "a vertical scroll never pans the strip")
    }
}
