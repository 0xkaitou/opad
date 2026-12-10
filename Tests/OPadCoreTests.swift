import XCTest

final class OPadCoreTests: XCTestCase {
    func testCoreVersionReturnsSemanticVersion() {
        XCTAssertEqual(coreVersion(), "0.2.0")
    }

    func testRustWmEngineDockBarThemesAndShellJsonAcrossUniFFI() throws {
        let engine = WmEngine()
        let area = WmRect(x: 0, y: 26, w: 1194, h: 808)
        let t1 = try XCTUnwrap(engine.openTile(kind: "terminal", title: "Terminal", address: nil, area: area))
        let t2 = try XCTUnwrap(engine.openTile(kind: "notes", title: "Notes", address: nil, area: area))
        XCTAssertNotEqual(t1, t2)
        let placements = engine.layoutPlacements(area: area)
        XCTAssertEqual(placements.count, 2)
        XCTAssertEqual(engine.cycleLayout(backwards: false, area: area), .floating)

        let dock = dockComputeGeometry(
            position: .bottom,
            visibility: .always,
            background: .auto,
            itemCount: 6,
            occupied: true,
            fullscreen: false,
            revealed: false,
            bounds: area
        )
        XCTAssertEqual(dock.slotSize, 48)
        XCTAssertEqual(dock.shelfHeight, 44)
        XCTAssertTrue(dock.showsShelf)

        let bar = barDefaultLayout()
        XCTAssertEqual(bar.center, ["omarchy.clock"])
        XCTAssertEqual(barCycleBackground(current: .none), .glassy)

        let merged = try mergeShellJson(
            existingJson: #"{"version":1,"plugins":{"custom":true}}"#,
            updates: ShellJsonSettings(
                barPosition: "top",
                barBackground: "glassy",
                barHidden: nil,
                dockPosition: nil,
                dockVisibility: nil,
                dockBackground: nil,
                dockPinned: nil,
                theme: "tokyo-night",
                workspaceLayout: nil,
                windowOpacity: nil,
                animationsEnabled: nil
            )
        )
        XCTAssertTrue(merged.contains("\"custom\": true"))
        XCTAssertEqual(try parseShellJson(rawJson: merged).theme, "tokyo-night")
    }
}
