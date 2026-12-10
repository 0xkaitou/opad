import XCTest

final class WorkspacePreviewTests: XCTestCase {
    private func tile(
        id: String,
        x: Double,
        y: Double,
        w: Double,
        h: Double,
        kind: String = "terminal",
        title: String? = nil,
        focused: Bool = false,
        minimized: Bool = false
    ) -> PreviewTileInput {
        PreviewTileInput(
            id: id,
            x: x,
            y: y,
            w: w,
            h: h,
            kind: kind,
            title: title ?? "Tile \(id)",
            iconKey: kind,
            focused: focused,
            minimized: minimized
        )
    }

    func testEmptyWorkspaceProducesCleanCardBounds() {
        let layout = computeWorkspacePreviewLayout(input: WorkspacePreviewInput(
            workspaceId: 2,
            layoutMode: "tiling",
            stageWidth: 1194,
            stageHeight: 834,
            tiles: []
        ))
        XCTAssertEqual(layout.workspaceId, 2)
        XCTAssertTrue(layout.tiles.isEmpty)
        XCTAssertEqual(layout.totalTileCount, 0)
        XCTAssertEqual(layout.overflowCount, 0)
        XCTAssertEqual(layout.cardWidth, 260, accuracy: 0.5)
        XCTAssertGreaterThanOrEqual(layout.cardHeight, 128)
        XCTAssertLessThanOrEqual(layout.cardHeight, 220)
    }

    func testSingleTileFillsPreviewCanvas() {
        let layout = computeWorkspacePreviewLayout(input: WorkspacePreviewInput(
            workspaceId: 1,
            layoutMode: "tiling",
            stageWidth: 1366,
            stageHeight: 1024,
            tiles: [tile(id: "only", x: 0, y: 0, w: 1, h: 1, focused: true)]
        ))
        XCTAssertEqual(layout.tiles.count, 1)
        let box = layout.tiles[0]
        XCTAssertEqual(box.x, layout.canvasX, accuracy: 0.2)
        XCTAssertEqual(box.y, layout.canvasY, accuracy: 0.2)
        XCTAssertEqual(box.width, layout.canvasWidth, accuracy: 0.3)
        XCTAssertEqual(box.height, layout.canvasHeight, accuracy: 0.3)
        XCTAssertTrue(box.focused)
    }

    func testThreeTileBSPPreservesThreePointInnerGaps() {
        let layout = computeWorkspacePreviewLayout(input: WorkspacePreviewInput(
            workspaceId: 3,
            layoutMode: "tiling",
            stageWidth: 1200,
            stageHeight: 800,
            tiles: [
                tile(id: "left", x: 0, y: 0, w: 0.5, h: 1.0, focused: true),
                tile(id: "top-right", x: 0.5, y: 0, w: 0.5, h: 0.5),
                tile(id: "bottom-right", x: 0.5, y: 0.5, w: 0.5, h: 0.5)
            ]
        ))
        XCTAssertEqual(layout.tiles.count, 3)
        let left = layout.tiles[0]
        let tr = layout.tiles[1]
        let br = layout.tiles[2]
        XCTAssertEqual(tr.x - (left.x + left.width), 3.0, accuracy: 0.3)
        XCTAssertEqual(br.y - (tr.y + tr.height), 3.0, accuracy: 0.3)
    }

    func testFloatingOverlapKeepsFocusedTileTopmostAndClamped() {
        let layout = computeWorkspacePreviewLayout(input: WorkspacePreviewInput(
            workspaceId: 4,
            layoutMode: "floating",
            stageWidth: 1194,
            stageHeight: 834,
            tiles: [
                tile(id: "front", x: 0.2, y: 0.2, w: 0.6, h: 0.6, focused: true),
                tile(id: "back", x: 0.1, y: 0.1, w: 0.5, h: 0.5, focused: false)
            ]
        ))
        XCTAssertEqual(layout.tiles.count, 2)
        XCTAssertEqual(layout.tiles.last?.id, "front")
        XCTAssertEqual(layout.tiles.last?.focused, true)
        for box in layout.tiles {
            XCTAssertGreaterThanOrEqual(box.x, layout.canvasX)
            XCTAssertGreaterThanOrEqual(box.y, layout.canvasY)
            XCTAssertLessThanOrEqual(box.x + box.width, layout.canvasX + layout.canvasWidth + 0.3)
            XCTAssertLessThanOrEqual(box.y + box.height, layout.canvasY + layout.canvasHeight + 0.3)
        }
    }

    func testOverflowCapsAtEightAndKeepsFocusedTile() {
        var tiles: [PreviewTileInput] = []
        for i in 0..<11 {
            let x = Double(i % 4) * 0.25
            let y = Double(i / 4) * 0.33
            tiles.append(tile(id: "tile-\(i)", x: x, y: y, w: 0.25, h: 0.33, focused: i == 10))
        }
        let layout = computeWorkspacePreviewLayout(input: WorkspacePreviewInput(
            workspaceId: 5,
            layoutMode: "tiling",
            stageWidth: 1194,
            stageHeight: 834,
            tiles: tiles
        ))
        XCTAssertEqual(layout.totalTileCount, 11)
        XCTAssertEqual(layout.tiles.count, 8)
        XCTAssertEqual(layout.overflowCount, 3)
        XCTAssertTrue(layout.tiles.contains(where: { $0.id == "tile-10" && $0.focused }))
    }

    func testDegenerateBoundsAndLongTitlesAreSanitized() {
        let layout = computeWorkspacePreviewLayout(input: WorkspacePreviewInput(
            workspaceId: 9,
            layoutMode: "scrolling",
            stageWidth: 0,
            stageHeight: -42,
            tiles: [
                tile(
                    id: "weird",
                    x: .nan,
                    y: .infinity,
                    w: -10,
                    h: 500,
                    title: "AnExtremelyLongWindowTitleThatMustTruncateCleanlyInPreviewCards"
                )
            ]
        ))
        XCTAssertTrue(layout.cardWidth.isFinite && layout.cardWidth > 0)
        XCTAssertTrue(layout.cardHeight.isFinite && layout.cardHeight > 0)
        let box = layout.tiles[0]
        XCTAssertTrue(box.x.isFinite && box.y.isFinite && box.width.isFinite && box.height.isFinite)
        XCTAssertTrue(box.title.hasSuffix("…"))
    }
}
