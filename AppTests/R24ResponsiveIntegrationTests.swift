import XCTest
@testable import OPad

/// R24 audit fixes driven through the real WindowManager: TUI launch placement and the no-host path.
@MainActor final class R24ResponsiveIntegrationTests: XCTestCase {
    private var dir: URL!

    override func setUp() {
        super.setUp()
        dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: dir)
        super.tearDown()
    }

    private func manager(hosts: Bool = true) -> WindowManager {
        let wm = WindowManager(storage: dir)
        wm.config.hosts = hosts ? [Host(name: "Test", hostname: "server.local", username: "test")] : []
        return wm
    }

    private func frame(of id: UUID, in wm: WindowManager) -> CGRect? {
        let ws = wm.desk.current
        return ws.isFloating ? ws.floating?.frames[id] : ws.popouts?.frames[id]
    }

    /// P0-2: btop floats over the tiles with room for its 82x26 grid, like upstream's 875x600 rule.
    func testBtopLaunchesFloatingAtItsMinimumGrid() throws {
        let wm = manager()
        let id = try XCTUnwrap(wm.openTUI(command: "btop", title: "Activity Monitor"))
        let frame = try XCTUnwrap(frame(of: id, in: wm), "btop did not float")
        let need = TUIFloatRule.size(for: .init(cols: 82, rows: 26), fontSize: TerminalZoom.currentSize(), in: wm.area)
        XCTAssertGreaterThanOrEqual(frame.width, min(need.width, wm.area.width) - 1)
        XCTAssertGreaterThanOrEqual(frame.height, min(need.height, wm.area.height) - 1)
        XCTAssertTrue(wm.area.insetBy(dx: -1, dy: -1).contains(frame))
    }

    /// P0-1: About (fastfetch) floats too, wide enough for the full logo where the screen allows.
    func testAboutFastfetchLaunchesFloating() throws {
        let wm = manager()
        let id = try XCTUnwrap(wm.openTUI(command: TUIAppCatalog.fastfetchCommand, title: "Fastfetch"))
        XCTAssertEqual(wm.desk.current.root?.tiles.first { $0.id == id }?.tuiAppID, "org.omarchy.fastfetch")
        let frame = try XCTUnwrap(frame(of: id, in: wm), "fastfetch did not float")
        let need = TUIFloatRule.size(for: .init(cols: 118, rows: 32), fontSize: TerminalZoom.currentSize(), in: wm.area)
        XCTAssertGreaterThanOrEqual(frame.width, min(need.width, wm.area.width) - 1)
    }

    /// Other TUIs keep tiling.
    func testLazygitStillTiles() throws {
        let wm = manager()
        wm.desk.current.setMode(.tiling, in: wm.area)
        let id = try XCTUnwrap(wm.openTUI(command: "lazygit", title: "Lazygit"))
        XCTAssertFalse(wm.desk.current.isPopped(id))
    }

    /// P1-7: on a floating workspace every launched TUI gets its own cascaded floating frame.
    func testTUIOnFloatingWorkspaceGetsAFloatingFrame() throws {
        let wm = manager()
        wm.setCurrentLayout(.floating)
        XCTAssertTrue(wm.desk.current.isFloating)
        let a = try XCTUnwrap(wm.openTUI(command: "lazygit", title: "Lazygit"))
        let b = try XCTUnwrap(wm.openTUI(command: "yazi", title: "Yazi"))
        let fa = try XCTUnwrap(wm.desk.current.floating?.frames[a], "lazygit has no floating frame")
        let fb = try XCTUnwrap(wm.desk.current.floating?.frames[b], "yazi has no floating frame")
        XCTAssertNotEqual(fa, fb)
        XCTAssertEqual(wm.desk.current.floating?.order.last, b)
    }

    /// P1-8: with no host, a TUI launch explains what is missing and leaves the layout alone.
    func testTUIWithoutHostShowsNoticeAndAddsNoSettingsTile() {
        let wm = manager(hosts: false)
        let before = wm.desk.spaces.map { $0.root?.tiles.map(\.id) ?? [] }
        let settingsBefore = wm.desk.spaces.flatMap { $0.root?.tiles ?? [] }.filter { $0.kind == .settings }.count
        XCTAssertNil(wm.openTUI(command: "btop", title: "Activity Monitor"))
        XCTAssertFalse(wm.notice.isEmpty)
        XCTAssertEqual(wm.desk.spaces.map { $0.root?.tiles.map(\.id) ?? [] }, before)
        XCTAssertEqual(wm.desk.spaces.flatMap { $0.root?.tiles ?? [] }.filter { $0.kind == .settings }.count, settingsBefore)
    }
}

/// R24 P2: titlebar buttons speak distinct names and the edge grab reaches past the visible border.
final class R24CraftTitlebarTests: XCTestCase {
    func testEveryTitlebarButtonHasItsOwnLabel() {
        for popout in [true, false] {
            let labels = TitlebarButton.allCases.map { FloatingTitlebar.label($0, popout: popout, maximized: false) }
            XCTAssertEqual(Set(labels).count, labels.count, "popout \(popout): \(labels)")
        }
        XCTAssertEqual(FloatingTitlebar.label(.minimize, popout: true, maximized: false), "Minimize window")
    }

    /// R24b replaced the 16 pt outside overhang (it ate taps meant for the window behind) with a grab on the edge itself.
    func testResizeEdgeGrabSitsOnTheEdge() {
        let f = CGRect(x: 100, y: 100, width: 400, height: 300)
        let right = FloatingTitlebar.zone(.right, of: f)
        XCTAssertLessThanOrEqual(right.maxX - f.maxX, 6, "only a sliver overhangs the window behind")
        XCTAssertGreaterThanOrEqual(right.width, 10, "still a usable target (R24c t1: 4 in, 6 out)")
        XCTAssertTrue(FloatingTitlebar.zone(.bottomRight, of: f).contains(CGPoint(x: f.maxX - 10, y: f.maxY - 10)))
        XCTAssertFalse(FloatingTitlebar.zone(.bottom, of: f).intersects(FloatingTitlebar.zone(.bottomRight, of: f).insetBy(dx: 1, dy: 1)))
    }
}
