import XCTest
import CoreGraphics

/// R24k: floating windows are covered by another workspace's pinned pop-out like tiled ones, a new window never opens
/// hidden under one, a big caret jump in a large note is revealed, a still tap never counts as the user's scroll, and
/// configured GUI apps are listed under Apps with their own icons.
final class R24kFixTests: XCTestCase {
    private let area = CGRect(x: 10, y: 38, width: 1174, height: 788)

    /// ws2: a pinned pop-out whose frame is `cover`, active ws1 as `ws1`.
    private func desk(_ ws1: Workspace, cover: CGRect) -> (Desktop, pop: UUID) {
        var desk = Desktop(config: Config())
        var ws2 = Workspace()
        for _ in 0..<2 { _ = ws2.add(Tile(kind: .terminal), in: area) }
        let pop = ws2.root!.tiles[1].id
        XCTAssertTrue(ws2.togglePinnedPopout(pop, in: area))
        ws2.setPopoutFrame(pop, cover, in: area)
        desk.spaces[0] = ws1
        desk.spaces[1] = ws2
        desk.active = 0
        return (desk, pop)
    }

    private func whole(_ frame: CGRect) -> CGRect {
        let top = max(area.minY + FloatingLayout.titlebarHeight, frame.minY)
        return CGRect(x: frame.minX - 4, y: top, width: frame.width + 8, height: frame.maxY - top + 4)
    }

    /// Two floating windows: one at the top left, one placed by hand at `hidden`.
    private func floating(hidden: CGRect) -> (Workspace, seen: UUID, under: UUID) {
        var ws = Workspace()
        let a = Tile(kind: .terminal), b = Tile(kind: .terminal)
        _ = ws.add(a, in: area); _ = ws.add(b, in: area)
        return place(ws, a.id, b.id, hidden)
    }

    private func place(_ start: Workspace, _ seen: UUID, _ under: UUID, _ hidden: CGRect) -> (Workspace, seen: UUID, under: UUID) {
        var ws = start
        ws.setMode(.floating, in: area)
        XCTAssertTrue(ws.isFloating)
        ws.setFloatingFrame(seen, CGRect(x: area.minX, y: area.minY + 40, width: 300, height: 240), in: area)
        ws.setFloatingFrame(under, hidden, in: area)
        ws.focus = seen
        return (ws, seen, under)
    }

    // MARK: w-L3: floating frames count

    func testAFloatingWindowUnderAPinnedPopoutIsCovered() {
        let hidden = CGRect(x: area.maxX - 420, y: area.maxY - 320, width: 360, height: 260)
        let (ws, seen, under) = floating(hidden: hidden)
        var (desk, pop) = desk(ws, cover: whole(hidden).insetBy(dx: -20, dy: -20))
        XCTAssertEqual(desk.coveredTiles(in: area), [under])
        XCTAssertNotNil(desk.coveringPopout(of: under, in: area))
        XCTAssertNil(desk.coveringPopout(of: seen, in: area))
        desk.current.cycleFocus(forward: true, skipping: desk.coveredTiles(in: area))
        XCTAssertEqual(desk.current.focus, seen, "⌥] never lands on the hidden floating window")
        desk.current.focus = under
        XCTAssertTrue(desk.focusCovered(in: area))
        desk.keepFocusUncovered(from: seen, in: area)
        XCTAssertEqual(desk.guest?.tile, pop, "the window on top takes the keys")
    }

    func testCoverableFramesFollowTheLayout() {
        let (ws, _, _) = floating(hidden: CGRect(x: 600, y: 400, width: 300, height: 200))
        XCTAssertEqual(ws.coverableFrames(in: area).map(\.1), ws.floatingFrames(in: area).map(\.1))
        var tiled = Workspace()
        _ = tiled.add(Tile(kind: .terminal), in: area)
        XCTAssertEqual(tiled.coverableFrames(in: area).map(\.1), tiled.tiledFrames(in: area).map(\.1))
    }

    // MARK: w-L2: a new window opens where it can be seen

    func testANewTiledWindowSwapsOutFromUnderThePopout() {
        var ws = Workspace()
        _ = ws.add(Tile(kind: .terminal), in: area)
        let added = Tile(kind: .terminal), new = added.id
        _ = ws.add(added, in: area)
        let newFrame = ws.tiledFrames(in: area).first { $0.0.id == new }!.1
        var (desk, _) = desk(ws, cover: whole(newFrame))
        desk.current.focus = new
        XCTAssertNotNil(desk.coveringPopout(of: new, in: area))
        desk.bringNewTileIntoSight(new, in: area)
        XCTAssertNil(desk.coveringPopout(of: new, in: area), "it traded places with the window you could see")
        XCTAssertEqual(desk.current.focus, new)
        XCTAssertFalse(desk.focusCovered(in: area))
    }

    func testANewFloatingWindowMovesToAnOpenCorner() {
        let hidden = CGRect(x: area.maxX - 420, y: area.maxY - 320, width: 360, height: 260)
        let (ws, _, under) = floating(hidden: hidden)
        var (desk, _) = desk(ws, cover: whole(hidden).insetBy(dx: -20, dy: -20))
        desk.current.focus = under
        desk.bringNewTileIntoSight(under, in: area)
        XCTAssertNil(desk.coveringPopout(of: under, in: area))
        XCTAssertEqual(desk.current.floating?.frames[under]?.size, hidden.size, "moved, not resized")
    }

    /// R24l w-M2: a large pin leaves only a strip; each new floating window opens there with its titlebar clear of the
    /// pin, and no two land on the same spot.
    func testNewFloatingWindowsOpenClearOfALargePinAndNeverStack() {
        var ws = Workspace()
        let tiles = (0..<4).map { _ in Tile(kind: .terminal) }
        for tile in tiles { _ = ws.add(tile, in: area) }
        ws.setMode(.floating, in: area)
        let pin = CGRect(x: 60, y: 100, width: 900, height: 700)
        let bar = FloatingLayout.titlebarHeight
        let pinned = CGRect(x: pin.minX, y: pin.minY - bar, width: pin.width, height: pin.height + bar)
        var (desk, _) = desk(ws, cover: pin)
        var origins: [CGPoint] = []
        for tile in tiles {
            desk.current.setFloatingFrame(tile.id, CGRect(x: 365, y: 300, width: 647, height: 500), in: area)
            desk.current.focus = tile.id
            desk.bringNewTileIntoSight(tile.id, in: area)
            let frame = try! XCTUnwrap(desk.current.floating?.frames[tile.id])
            let withBar = CGRect(x: frame.minX, y: frame.minY - bar, width: frame.width, height: frame.height + bar)
            XCTAssertFalse(withBar.intersects(pinned), "window and titlebar clear of the pin: \(frame)")
            XCTAssertTrue(area.contains(withBar))
            XCTAssertFalse(origins.contains(frame.origin), "never on top of another new window")
            origins.append(frame.origin)
        }
    }

    func testOpenSpotIsNilWhenThePinLeavesNoRoom() {
        XCTAssertNil(Desktop.openSpot(size: CGSize(width: 400, height: 300), avoiding: [area], stacked: [], in: area))
    }

    func testASeenNewWindowStaysPut() {
        var ws = Workspace()
        _ = ws.add(Tile(kind: .terminal), in: area)
        let added = Tile(kind: .terminal), new = added.id
        _ = ws.add(added, in: area)
        let before = ws.tiledFrames(in: area).map(\.1)
        var (desk, _) = desk(ws, cover: CGRect(x: area.minX, y: area.minY + 40, width: 40, height: 40))
        desk.current.focus = new
        desk.bringNewTileIntoSight(new, in: area)
        XCTAssertEqual(desk.current.tiledFrames(in: area).map(\.1), before)
    }

    // MARK: k-P1-1: a big caret jump in a large note

    func testOnlyABigJumpInALargeNoteIsRevealed() {
        XCTAssertTrue(NotesLiveSync.revealsJump(length: 300_000, from: 0, to: 300_000), "⌘↓")
        XCTAssertTrue(NotesLiveSync.revealsJump(length: 300_000, from: 300_000, to: 0), "⌘↑")
        XCTAssertFalse(NotesLiveSync.revealsJump(length: 300_000, from: 1000, to: 1001), "a typed key")
        XCTAssertFalse(NotesLiveSync.revealsJump(length: 5_000, from: 0, to: 5_000), "a small note scrolls itself")
    }

    // MARK: P1-b / P1-c: a still tap is not the user's scroll

    func testOnlyAMovedFingerCountsAsTheUsersScroll() {
        let script = WebModeReload.manualRestoreScript(scrollX: 0, scrollY: 2400)
        XCTAssertTrue(script.contains("moved = false"), "reset on each touch")
        XCTAssertTrue(script.contains("if (d * scale > \(WebModeReload.flickMove)) moved = true"), "measured in screen points")
        // R24m P1-a: or a short fast flick whose momentum glides (R24mFlickTests runs the script).
        XCTAssertTrue(script.contains("!(moved || (fast && steps >= \(WebModeReload.glideSteps)) || (nudged && steps >= \(WebModeReload.slowGlideSteps)))"), "the scroll listener needs a flick")
        XCTAssertGreaterThan(WebModeReload.flickMove, 0)
        // R24l d-M2: a tap's 5-12 pt jitter stays under it; a 20 pt flick goes over.
        XCTAssertGreaterThanOrEqual(WebModeReload.flickMove, 12)
        XCTAssertLessThan(WebModeReload.flickMove, 20)
    }

    // MARK: w-L5: GUI apps in Apps

    private func context(gui: [GuiAppPreset]) -> OmarchyMenuContext {
        var ctx = OmarchyMenuContext(webApps: [], tuiApps: [], themes: [], activeThemeID: "builtin:tokyo-night", showsHeaders: true,
                                     animationsEnabled: true, barHidden: false, telemetryEnabled: false, waybarImportEnabled: false,
                                     scratchpadVisible: false, monocleActive: false, followFocus: false, fontFamily: .menlo,
                                     fontSizeDelta: 1, leader: .option, activeHostName: nil, customWidgets: [], extensions: nil)
        ctx.guiApps = gui
        return ctx
    }

    func testGUIPresetsAreListedUnderApps() {
        let root = OmarchyMenuCatalog.buildRoot(context: context(gui: [GuiAppPreset(name: "Paint Box", command: "paintbox")]))
        let apps = root.children?.first { $0.id == "root.apps" }
        let item = apps?.children?.first { $0.id == "apps.gui.paint box" }
        XCTAssertEqual(item?.label, "Paint Box")
        guard case .openGUIApp(let name)? = item?.action else { return XCTFail("no GUI app action") }
        XCTAssertEqual(name, "Paint Box")
        let none = OmarchyMenuCatalog.buildRoot(context: context(gui: []))
        XCTAssertFalse((none.children?.first { $0.id == "root.apps" }?.children ?? []).contains { $0.id.hasPrefix("apps.gui.") })
    }

    func testUserAppsComeBeforeStockApps() {
        var ctx = context(gui: [GuiAppPreset(name: "Paint Box", command: "paintbox")])
        ctx.webApps = [WebPreset(name: "Stock Mail", url: "https://mail.example.com"), WebPreset(name: "My Board", url: "https://board.example.com")]
        ctx.tuiApps = [TUIAppEntry(name: "stocktop", command: "stocktop", host: nil), TUIAppEntry(name: "mytool", command: "mytool", host: nil)]
        ctx.userAppNames = ["my board", "MyTool"]
        let ids = (OmarchyMenuCatalog.buildRoot(context: ctx).children?.first { $0.id == "root.apps" }?.children ?? []).map(\.id)
        let order = ids.filter { $0.hasPrefix("apps.gui.") || $0.hasPrefix("apps.web.") || $0.hasPrefix("apps.tui.") }
        XCTAssertEqual(order, ["apps.gui.paint box", "apps.web.my board", "apps.tui.mytool", "apps.tui.stocktop", "apps.web.stock mail"])
        XCTAssertEqual(ids.first, "apps.terminal", "the built-ins still lead")
    }

    func testDockRunningIndicator() {
        XCTAssertEqual(DockModel.indicator(running: 0, minimized: false), .none)
        XCTAssertEqual(DockModel.indicator(running: 0, minimized: true), .none)
        XCTAssertEqual(DockModel.indicator(running: 2, minimized: false), .running)
        XCTAssertEqual(DockModel.indicator(running: 1, minimized: true), .minimized)
        XCTAssertLessThanOrEqual(DockModel.runningDot + 2, DockModel.iconInset, "the dot fits in the icon's inset")
    }

    func testAGUIAppDrawsItsOwnPNG() {
        let saved = AppIconResolver.user
        defer { AppIconResolver.user = saved }
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("icons")
        AppIconResolver.user = UserAppIcons(directory: dir, entries: [.init(kind: .gui, name: "Paint Box", url: nil, icon: nil)],
                                            files: ["paint-box.png"])
        XCTAssertEqual(AppIconResolver.gui("Paint Box"), .file(dir.appendingPathComponent("paint-box.png").path, 0))
        let item = OmarchyMenuItem(id: "apps.gui.paint box", icon: "󰍹", label: "Paint Box")
        XCTAssertEqual(AppIconResolver.icon(for: item), .file(dir.appendingPathComponent("paint-box.png").path, 0))
        XCTAssertEqual(AppIconResolver.gui("Other"), AppIconResolver.icon(app: "Other"), "no PNG: the shell's own icon")
    }

    // MARK: R24o k-P1: the editor's sync does not compare whole notes on every update

    func testSyncDecisionsByBufferAndRevision() {
        var big = String(repeating: "a line of a big note\n", count: 150_000)
        big.makeContiguousUTF8()
        let copy = String(decoding: Array(big.utf8), as: UTF8.self)
        var compared = 0
        let editor = { () -> String in compared += 1; return big }
        XCTAssertTrue(NotesTextSync.identical(big, big))
        XCTAssertFalse(NotesTextSync.identical(big, copy), "equal value, other buffer: not taken as the push")
        XCTAssertTrue(NotesTextSync.identical("short", "short"), "short strings by value")
        let start = Date()
        for _ in 0..<1000 {
            XCTAssertEqual(NotesTextSync.decide(binding: big, pushed: [big], revision: 4, pushedRevision: 4, editor: editor), .inSync)
        }
        XCTAssertLessThan(Date().timeIntervalSince(start), 0.5, "1000 passes over a 3 MB note")
        XCTAssertEqual(compared, 0, "the last push in the binding needs no compare")
        XCTAssertEqual(NotesTextSync.decide(binding: big, pushed: [big], revision: 5, pushedRevision: 4, editor: editor), .behind,
                       "typed since the push: the editor is ahead")
        XCTAssertEqual(NotesTextSync.decide(binding: "old", pushed: ["old", big], revision: 5, pushedRevision: 5, editor: editor), .behind,
                       "an older push is still behind")
        XCTAssertEqual(NotesTextSync.decide(binding: "another note", pushed: [big], revision: 5, pushedRevision: 5, editor: editor),
                       .outside, "a loaded note replaces the editor's text")
        XCTAssertEqual(NotesTextSync.decide(binding: copy, pushed: [], revision: 0, pushedRevision: 0, editor: editor), .inSync,
                       "an equal value from outside changes nothing")
    }

    // MARK: R24o: Find highlights are capped, the count is not

    func testSearchRangesStopAtTheLimit() {
        let text = String(repeating: "e", count: 100_000) as NSString
        XCTAssertEqual(NotesStore.searchRanges(query: "e", in: text, limit: NotesStore.highlightLimit).count, NotesStore.highlightLimit)
        XCTAssertEqual(NotesStore.searchRanges(query: "e", in: text).count, 100_000)
    }

    // MARK: R24o P1-a: a slow short flick that glides counts; a tap's jump does not

    func testSlowFlickGateIsInTheRestoreScript() {
        let script = WebModeReload.manualRestoreScript(scrollX: 0, scrollY: 100)
        XCTAssertTrue(script.contains("if (d * scale > \(WebModeReload.flickNudge)) nudged = true;"))
        XCTAssertTrue(script.contains("(nudged && steps >= \(WebModeReload.slowGlideSteps))"))
        XCTAssertGreaterThan(WebModeReload.slowGlideSteps, WebModeReload.glideSteps, "a slow finger needs a longer glide")
    }
}
