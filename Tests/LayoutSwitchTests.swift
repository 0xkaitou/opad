import XCTest

/// Boss's report: cycling Tiling -> Floating -> Scrolling left one window locked on the left half with an empty right half.
/// A lone scrolling column used to be 49% wide with nothing beside it; it now fills the area, and no mode switch may leave
/// a window unreachable or a stale layout behind.
final class LayoutSwitchTests: XCTestCase {
    let area = CGRect(x: 10, y: 36, width: 1174, height: 780)

    struct RNG: RandomNumberGenerator {
        var s: UInt64
        mutating func next() -> UInt64 { s &*= 6364136223846793005; s &+= 1442695040888963407; return s ^ (s >> 29) }
    }

    private func workspace(_ count: Int) -> Workspace {
        var ws = Workspace()
        for kind in [TileKind.web, .terminal, .notes, .pencil].prefix(count) { ws.add(Tile(kind: kind), in: area) }
        return ws
    }

    func testLoneScrollingWindowFillsTheArea() {
        var ws = workspace(1)
        for mode in [WorkspaceLayoutMode.floating, .scrolling] { ws.setMode(mode, in: area) }
        XCTAssertEqual(ws.scrollingFrames(in: area).map(\.1), [area], "one window is full width, not a 49% column")
        ws.setMode(.tiling, in: area)
        XCTAssertEqual(ws.tiledFrames(in: area).map(\.1), [area])
    }

    func testClosingDownToOneScrollingWindowWidensIt() {
        var ws = workspace(3)
        ws.setMode(.scrolling, in: area)
        XCTAssertEqual(ws.scrollingFrames(in: area).count, 3)
        ws.close(); ws.close()
        XCTAssertEqual(ws.scrollingFrames(in: area).map(\.1), [area])
    }

    func testTwoOrMoreColumnsKeepUpstreamWidth() {
        var ws = workspace(2)
        ws.setMode(.scrolling, in: area)
        XCTAssertTrue(ws.scrollingFrames(in: area).allSatisfy { $0.1.width == 575 })
        XCTAssertEqual(ScrollingLayout.columnWidth(in: area), 575)
    }

    func testFullCycleLeavesNoStaleState() {
        for count in 1...4 {
            var ws = workspace(count)
            for _ in 0..<3 { for _ in 0..<3 { ws.setMode(ws.mode.next(), in: area) } }
            XCTAssertEqual(ws.mode, .tiling)
            XCTAssertNil(ws.floating); XCTAssertNil(ws.stripScroll)
            XCTAssertEqual(Set(ws.tiledFrames(in: area).map(\.0.id)), Set(ws.root!.tiles.map(\.id)))
        }
    }

    /// Random mode switches mixed with tile/float/pop-out/minimize/monocle/fullscreen/add/close: whatever the order, every
    /// window stays reachable and a lone scrolling window is never narrower than the area.
    func testRandomTransitionsNeverStrandAWindow() {
        for seed in 1...1500 {
            var rng = RNG(s: UInt64(seed))
            var ws = workspace(Int(rng.next() % 3) + 1)
            var log: [String] = []
            for _ in 0..<12 {
                let focus = ws.focus
                switch rng.next() % 12 {
                case 0: ws.setMode(.tiling, in: area); log.append("tiling")
                case 1: ws.setMode(.floating, in: area); log.append("floating")
                case 2: ws.setMode(.scrolling, in: area); log.append("scrolling")
                case 3: if let focus { ws.tileFloating(focus) }; log.append("tileFloating")
                case 4: if let focus { ws.floatTiled(focus, in: area) }; log.append("floatTiled")
                case 5: if let focus { ws.togglePopout(focus, in: area) }; log.append("popout")
                case 6: if let focus { ws.setMinimized(focus, true) }; log.append("minimize")
                case 7: if let id = ws.floating?.minimized.last { ws.setMinimized(id, false) }; log.append("unminimize")
                case 8: ws.monocle.toggle(); log.append("monocle")
                case 9: ws.toggleFullscreen(); log.append("fullscreen")
                case 10: let t = Tile(kind: .terminal); if ws.add(t, in: area) { ws.floatNewTile(t.id, in: area) }; log.append("add")
                default: ws.close(); log.append("close")
                }
                let why = problem(ws)
                XCTAssertNil(why, "\(why ?? "") after \(log.joined(separator: ","))")
                if why != nil { break }
            }
        }
    }

    private func problem(_ ws: Workspace) -> String? {
        guard let root = ws.root else { return nil }
        let ids = Set(root.tiles.map(\.id))
        if ws.isFloating {
            if ws.monocle || ws.isFullscreen { return nil }
            let shown = Set(ws.floatingFrames(in: area).map(\.0.id)).union(ws.floatingTiledFrames(in: area).map(\.0.id))
            if !ids.subtracting(shown).subtracting(ws.floating?.minimized ?? []).isEmpty { return "floating window unreachable" }
        } else if ws.mode == .tiling && !ws.monocle && !ws.isFullscreen {
            let tiled = ws.tiledFrames(in: area)
            if Set(tiled.map(\.0.id)).union(ws.popoutIDs) != ids { return "tile missing from BSP and pop-outs" }
            if let first = tiled.first?.1 {
                let union = tiled.map(\.1).reduce(first) { $0.union($1) }
                if abs(union.width - area.width) > 1 || abs(union.height - area.height) > 1 { return "BSP leaves a gap: \(union)" }
            }
            if ws.floating != nil { return "stale floating state" }
        } else if ws.isScrolling {
            if ws.floating != nil || ws.popouts != nil { return "stale floating/pop-out state in scrolling" }
            let frames = ws.scrollingFrames(in: area)
            if frames.count == 1, frames[0].1 != area { return "lone scrolling window not full width: \(frames[0].1)" }
            if !ws.isFullscreen, !frames.contains(where: { ScrollingLayout.isVisible($0.1, in: area) }) { return "no visible column" }
        }
        return nil
    }
}
