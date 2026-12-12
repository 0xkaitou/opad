import CoreGraphics
import XCTest

final class ScratchpadTests: XCTestCase {
    let area = CGRect(origin: CGPoint(x: 10, y: 38), size: ShellGeometry.areaSize(for: CGSize(width: 1194, height: 834), quickKeys: false))

    func testShowHideKeepsWorkspaceTreeAndFocusUntouched() throws {
        var desktop = Desktop(config: Config())
        let original = desktop.spaces
        desktop.toggleScratchpad(defaultHost: "test-host")
        let scratch = try XCTUnwrap(desktop.scratchpad?.tile)
        XCTAssertEqual(scratch.kind, .terminal)
        XCTAssertEqual(scratch.address, "test-host")
        XCTAssertEqual(desktop.focusedTile, scratch)
        desktop.toggleScratchpad()
        XCTAssertEqual(desktop.spaces, original)
        XCTAssertEqual(desktop.focusedTile?.id, original[0].focus)
        desktop.active = 1
        desktop.toggleScratchpad()
        XCTAssertEqual(desktop.focusedTile, scratch)
        desktop.toggleScratchpad()
        XCTAssertNil(desktop.focusedTile)
    }

    func testScratchpadFrameSnapsToHalfPoints() {
        let frame = Scratchpad.frame(in: area, monocle: false)
        XCTAssertEqual(frame, CGRect(x: 157, y: 136.5, width: 880.5, height: 591))
        XCTAssertEqual(abs(frame.midX - area.midX), 0.25)
        XCTAssertEqual(abs(frame.midY - area.midY), 0)
        XCTAssertEqual(Scratchpad.frame(in: area, monocle: true), area)
    }

    func testRoundTripRestoresOriginalSplitIDsAndRatiosAfterPersistence() throws {
        var desktop = Desktop(config: Config())
        let original = try XCTUnwrap(desktop.current.root)
        let frame = try XCTUnwrap(original.dividers(in: area).last)
        desktop.current.root = original.resized(frame.0, ratio: 0.65, in: area)
        let tree = desktop.current.root
        let selected = try XCTUnwrap(tree?.tiles.last)
        desktop.current.focus = selected.id
        XCTAssertTrue(desktop.moveScratchpad(in: area))
        XCTAssertEqual(desktop.current.root?.tiles.count, 2)
        XCTAssertEqual(desktop.focusedTile, selected)
        desktop.active = 8
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        try desktop.save(to: file)
        desktop = Desktop.restore(from: file, config: Config())
        XCTAssertEqual(desktop.active, 8)
        XCTAssertEqual(desktop.scratchpad?.tile, selected)
        XCTAssertTrue(desktop.moveScratchpad(in: area))
        XCTAssertEqual(desktop.active, 0)
        XCTAssertEqual(desktop.current.root, tree)
        XCTAssertEqual(desktop.current.focus, selected.id)
        XCTAssertNil(desktop.scratchpad)
    }

    func testOccupiedScratchpadSwapsWithoutDiscardingEitherTile() throws {
        var desktop = Desktop(config: Config(workspaces: [[.pencil]]))
        let pencil = try XCTUnwrap(desktop.focusedTile)
        desktop.toggleScratchpad()
        let terminal = try XCTUnwrap(desktop.focusedTile)
        desktop.toggleScratchpad()
        XCTAssertTrue(desktop.moveScratchpad(in: area))
        XCTAssertEqual(desktop.focusedTile, pencil)
        XCTAssertEqual(desktop.current.root, .leaf(terminal))
        XCTAssertTrue(desktop.moveScratchpad(in: area))
        XCTAssertEqual(desktop.current.root?.tiles, [terminal, pencil])
        XCTAssertEqual(desktop.focusedTile, pencil)
        XCTAssertNil(desktop.scratchpad)
    }

    func testLostOriginFallsBackToActiveWorkspaceAndFullTreeRefusesMove() throws {
        var desktop = Desktop(config: Config(workspaces: [[.terminal, .pencil], Array(repeating: .terminal, count: 8)]))
        desktop.current.focus = desktop.current.root?.tiles.last?.id
        XCTAssertTrue(desktop.moveScratchpad(in: area))
        desktop.current.close() // Original sibling no longer exists
        desktop.active = 1
        let full = desktop
        XCTAssertFalse(desktop.moveScratchpad(in: area))
        XCTAssertEqual(desktop, full)
        desktop.active = 2
        XCTAssertTrue(desktop.moveScratchpad(in: area))
        XCTAssertEqual(desktop.current.root?.tiles.map(\.kind), [.pencil])
    }

    func testEarlierWorkspaceFileWithoutScratchpadStillRestores() throws {
        var desktop = Desktop(config: Config(workspaces: [[], [.web]]))
        desktop.active = 1
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        try desktop.save(to: file)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String:Any])
        XCTAssertNil(json["scratchpad"])
        XCTAssertEqual(Desktop.restore(from: file, config: Config()), desktop)
    }

    func testReturnScratchpadOntoFloatingWorkspaceFloatsWindow() throws {
        var desktop = Desktop(config: Config(workspaces: [[]]))
        desktop.current.setMode(.floating, in: area)
        desktop.toggleScratchpad()
        let padID = try XCTUnwrap(desktop.scratchpad?.tile.id)
        XCTAssertTrue(desktop.moveScratchpad(in: area))
        XCTAssertNil(desktop.scratchpad)
        XCTAssertEqual(desktop.current.root?.tiles.map(\.id), [padID])
        XCTAssertEqual(desktop.current.floating?.order, [padID])
        XCTAssertEqual(desktop.current.visibleWindowCount(in: area), 1)
        XCTAssertEqual(desktop.current.floatingFrames(in: area).map(\.0.id), [padID])
    }

    func testSwapPoppedOutTileIntoScratchpadPrunesPopouts() throws {
        var desktop = Desktop(config: Config(workspaces: [[]]))
        desktop.toggleScratchpad()
        let padTile = try XCTUnwrap(desktop.scratchpad?.tile)
        desktop.toggleScratchpad() // hide scratchpad
        let popped = Tile(kind: .terminal)
        XCTAssertTrue(desktop.current.add(popped, in: area))
        XCTAssertTrue(desktop.current.popOut(popped.id, pin: true, in: area))
        XCTAssertTrue(desktop.moveScratchpad(in: area))
        XCTAssertEqual(desktop.scratchpad?.tile.id, popped.id)
        XCTAssertEqual(desktop.current.root?.tiles.map(\.id), [padTile.id])
        XCTAssertNil(desktop.current.popouts, "swapping a popped-out tile to scratchpad must not leave an orphan pop-out")
    }

    func testSwapFloatingTileIntoScratchpadUpdatesFloatingState() throws {
        var desktop = Desktop(config: Config(workspaces: [[]]))
        desktop.toggleScratchpad()
        let padTile = try XCTUnwrap(desktop.scratchpad?.tile)
        desktop.toggleScratchpad() // hide scratchpad
        let floated = Tile(kind: .terminal)
        XCTAssertTrue(desktop.current.add(floated, in: area))
        desktop.current.setMode(.floating, in: area)
        XCTAssertTrue(desktop.moveScratchpad(in: area))
        XCTAssertEqual(desktop.scratchpad?.tile.id, floated.id)
        XCTAssertEqual(desktop.current.root?.tiles.map(\.id), [padTile.id])
        XCTAssertEqual(desktop.current.floating?.order, [padTile.id])
        XCTAssertNil(desktop.current.floating?.frames[floated.id])
        XCTAssertEqual(desktop.current.visibleWindowCount(in: area), 1)
    }
}
