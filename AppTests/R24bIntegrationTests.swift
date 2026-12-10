import XCTest
import UIKit
@testable import OPad

/// R24b: driven through the real WindowManager.
@MainActor final class R24bIntegrationTests: XCTestCase {
    private var dir: URL!

    override func setUp() {
        super.setUp()
        dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: dir)
        super.tearDown()
    }

    private func notesTiles(_ wm: WindowManager) -> [Tile] {
        wm.desk.spaces.flatMap { $0.root?.tiles ?? [] }.filter { $0.kind == .notes }
    }

    /// P0-3: with a saved latest note, a second "notes" launch never gets the same address as the first tile.
    func testSecondNotesLaunchDoesNotShareTheLatestNote() throws {
        let wm = WindowManager(storage: dir)
        wm.desk.current = Workspace()
        _ = try NotesStore.save(id: "ideas", content: "# Ideas\n\ntyped text\n", in: wm.documents)
        XCTAssertEqual(NotesStore.lastNoteID(in: wm.documents), "ideas")

        wm.run("notes")
        let first = try XCTUnwrap(notesTiles(wm).first)
        XCTAssertEqual(first.address, "ideas", "the first tile opens the latest note")

        wm.run("notes")
        let second = try XCTUnwrap(notesTiles(wm).first { $0.id != first.id })
        XCTAssertNotEqual(second.address.map(NotesStore.sanitizedID), "ideas")
        // The id the second tile's view resolves to on appear (the non-nil address path included).
        let resolved = NotesStore.initialNoteID(address: second.address, latest: NotesStore.lastNoteID(in: wm.documents),
                                                heldByOthers: NotesStore.heldNoteIDs(in: wm.desk, before: second.id), tileID: second.id)
        let firstResolved = NotesStore.initialNoteID(address: first.address, latest: NotesStore.lastNoteID(in: wm.documents),
                                                     heldByOthers: NotesStore.heldNoteIDs(in: wm.desk, before: first.id), tileID: first.id)
        XCTAssertNotEqual(resolved, firstResolved, "two tiles never edit one file")
    }

    /// P0-3: a tile restored with the address another tile holds moves off it; picking a held note focuses its tile.
    func testHeldAddressIsSkippedAndPickingItFocusesTheHolder() throws {
        let wm = WindowManager(storage: dir)
        wm.desk.current = Workspace()
        let a = try XCTUnwrap(wm.open(.notes, "ideas"))
        let b = try XCTUnwrap(wm.open(.notes, "ideas"))
        let tiles = notesTiles(wm)
        let ids = tiles.map { NotesStore.initialNoteID(address: $0.address, latest: "ideas",
                                                       heldByOthers: NotesStore.heldNoteIDs(in: wm.desk, before: $0.id), tileID: $0.id) }
        XCTAssertEqual(Set(ids).count, 2, "the shared address resolves to two different notes")
        XCTAssertTrue(ids.contains("ideas"), "one tile keeps it")

        wm.desk.current.focus = b
        XCTAssertTrue(wm.focusNote("ideas", excluding: tiles.first { NotesStore.sanitizedID($0.address ?? "") != "ideas" }?.id))
        XCTAssertTrue([a, b].contains(wm.desk.current.focus ?? UUID()))
        XCTAssertFalse(wm.focusNote("nobody-has-this"))
    }

    /// t-N1: focusing a popped-out window's body raises it above the other pop-outs.
    func testFocusingAPopoutRaisesIt() throws {
        let wm = WindowManager(storage: dir)
        wm.desk.current = Workspace()
        let back = try XCTUnwrap(wm.open(.terminal))
        let front = try XCTUnwrap(wm.open(.terminal))
        _ = try XCTUnwrap(wm.open(.terminal))
        XCTAssertTrue(wm.desk.current.popOut(back, in: wm.area))
        XCTAssertTrue(wm.desk.current.popOut(front, in: wm.area))
        XCTAssertEqual(wm.desk.current.popouts?.order.last, front)
        wm.focusTile(back)
        XCTAssertEqual(wm.desk.current.popouts?.order.last, back, "the tapped window comes to the front")
        XCTAssertEqual(wm.desk.current.focus, back)
    }

    /// P2: the resize grab sits on the edge; only a sliver overhangs onto the window behind.
    func testResizeGrabBarelyOverhangsTheFrame() {
        let f = CGRect(x: 200, y: 200, width: 600, height: 400)
        XCTAssertLessThanOrEqual(FloatingTitlebar.grabOutside, 6)
        XCTAssertGreaterThanOrEqual(FloatingTitlebar.grabInside + FloatingTitlebar.grabOutside, 10, "still a usable target")
        for edge in FloatingTitlebar.resizeEdges {
            let z = FloatingTitlebar.zone(edge, of: f)
            XCTAssertTrue(f.insetBy(dx: -6, dy: -6).contains(z), "\(edge) stays within 6 pt of the frame (R24c t1 spec)")
        }
        XCTAssertFalse(FloatingTitlebar.zone(.left, of: f).contains(CGPoint(x: f.minX - 8, y: f.midY)), "a tap 8 pt outside reaches the window behind")
    }

    /// P2: btop then htop pop out on different frames instead of stacking.
    func testLaunchedTUIFloatsCascade() throws {
        let wm = WindowManager(storage: dir)
        wm.desk.current = Workspace()
        let one = try XCTUnwrap(wm.open(.terminal))
        let two = try XCTUnwrap(wm.open(.terminal))
        wm.placeLaunchedTUI(one, appID: "org.omarchy.btop", in: wm.desk.active)
        wm.placeLaunchedTUI(two, appID: "org.omarchy.htop", in: wm.desk.active)
        let frames = try XCTUnwrap(wm.desk.current.popouts?.frames)
        let a = try XCTUnwrap(frames[one]), b = try XCTUnwrap(frames[two])
        XCTAssertNotEqual(a.origin, b.origin)
    }
}
