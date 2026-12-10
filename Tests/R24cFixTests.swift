import XCTest
import CoreGraphics

/// R24c: pure rules behind the Notes, float grab, TUI cascade and keybindings fixes.
final class R24cFixTests: XCTestCase {
    // MARK: P0-3: no route hands out a note another tile holds

    func testLatestHeldByALaterTileIsNotShared() {
        let id = UUID()
        // Only earlier tiles used to count; "ideas" is held by a tile LATER in desk order.
        let chosen = NotesStore.initialNoteID(address: nil, latest: "ideas", heldBefore: [], heldByOthers: ["ideas"], tileID: id)
        XCTAssertNotEqual(chosen, "ideas")
        XCTAssertTrue(chosen.hasPrefix("scratch-"))
    }

    func testRestoredAddressYieldsOnlyToEarlierTiles() {
        let id = UUID()
        XCTAssertEqual(NotesStore.initialNoteID(address: "ideas", latest: "x", heldBefore: [], heldByOthers: ["ideas"], tileID: id),
                       "ideas", "the first of two restored tiles keeps its note")
        XCTAssertNotEqual(NotesStore.initialNoteID(address: "ideas", latest: "x", heldBefore: ["ideas"], heldByOthers: ["ideas", "x"],
                                                   tileID: id), "ideas")
    }

    func testScratchFallbackIsCheckedToo() {
        let id = UUID()
        let short = "scratch-" + String(id.uuidString.prefix(8)).lowercased()
        let chosen = NotesStore.initialNoteID(address: nil, latest: nil, heldByOthers: [short], tileID: id)
        XCTAssertNotEqual(chosen, short)
        XCTAssertEqual(chosen, "scratch-" + id.uuidString.lowercased())
    }

    func testNewTileAddressNeverReturnsAHeldNote() {
        let id = UUID()
        XCTAssertEqual(NotesStore.newTileAddress(requested: "todo", latest: "ideas", held: [], tileID: id), "todo")
        XCTAssertEqual(NotesStore.newTileAddress(requested: nil, latest: "ideas", held: [], tileID: id), "ideas")
        let held: Set<String> = ["todo", "ideas"]
        XCTAssertFalse(held.contains(NotesStore.newTileAddress(requested: "todo", latest: "ideas", held: held, tileID: id)))
    }

    func testDeduplicatedGivesTheSecondRestoredTileItsOwnNote() {
        var desk = Desktop(config: Config(workspaces: []))
        let a = Tile(kind: .notes, address: "ideas"), b = Tile(kind: .notes, address: "ideas"), c = Tile(kind: .notes, address: "ideas")
        desk.spaces[0].root = .split(UUID(), .columns, 0.5, .leaf(a), .leaf(b))
        desk.spaces[2].root = .leaf(c)
        let fixed = NotesStore.deduplicated(desk)
        let addresses = NotesStore.notesTiles(in: fixed).compactMap(\.address)
        XCTAssertEqual(addresses.count, 3)
        XCTAssertEqual(Set(addresses).count, 3, "no two tiles on one file")
        XCTAssertEqual(NotesStore.notesTiles(in: fixed).first { $0.id == a.id }?.address, "ideas", "the first in desk order keeps it")
        XCTAssertEqual(NotesStore.deduplicated(fixed).spaces.map { $0.root?.tiles.map(\.address) }, fixed.spaces.map { $0.root?.tiles.map(\.address) },
                       "deterministic: a second pass changes nothing")
    }

    // MARK: n-NEW-1: a restored editor claims at every later chance

    func testEditorReclaimsWheneverItCanTakeKeys() {
        XCTAssertTrue(NotesEditorFocus.reclaims(wanted: true, isFirstResponder: false, inWindow: true))
        XCTAssertFalse(NotesEditorFocus.reclaims(wanted: true, isFirstResponder: false, inWindow: false))
        XCTAssertFalse(NotesEditorFocus.reclaims(wanted: false, isFirstResponder: false, inWindow: true))
        XCTAssertFalse(NotesEditorFocus.reclaims(wanted: true, isFirstResponder: true, inWindow: true))
    }

    // MARK: t2: btop, htop and About never cover each other's titlebars

    func testTUIFloatsCascadeOffEachOthersTitlebars() throws {
        let area = CGRect(x: 0, y: 0, width: 1366, height: 980)
        var placed: [CGRect] = []
        for app in ["org.omarchy.btop", "org.omarchy.htop", "org.omarchy.fastfetch"] {
            placed.append(try XCTUnwrap(TUIFloatRule.frame(for: app, fontSize: 13, in: area, avoiding: placed)))
        }
        XCTAssertEqual(placed.count, 3)
        for i in placed.indices { for j in placed.indices where i < j {
            XCTAssertFalse(TUIFloatRule.coversTitlebar(placed[i], of: placed[j]), "\(i) and \(j) share a titlebar band")
            XCTAssertGreaterThanOrEqual(abs(placed[i].minY - placed[j].minY), TUIFloatRule.titlebarBand)
        } }
    }

    func testTitlebarBandNeedsSideOverlap() {
        let a = CGRect(x: 100, y: 285, width: 500, height: 400)
        XCTAssertTrue(TUIFloatRule.coversTitlebar(CGRect(x: 200, y: 290, width: 700, height: 300), of: a))
        XCTAssertFalse(TUIFloatRule.coversTitlebar(CGRect(x: 700, y: 285, width: 300, height: 300), of: a), "side by side is fine")
        // R24e t-P1-1: `a` opened on top of a window one step below hides that window's bar with its body.
        XCTAssertTrue(TUIFloatRule.coversTitlebar(CGRect(x: 100, y: 321, width: 500, height: 400), of: a))
        XCTAssertFalse(TUIFloatRule.coversTitlebar(a, of: CGRect(x: 136, y: 321, width: 500, height: 400)), "one cascade step down is clear")
    }

    // MARK: n-N9: the keybindings list keeps its opening height while filtering

    func testKeybindingsListHeightIgnoresTheFilter() {
        let open = KeybindingMenuRows.listHeight(allRows: 80, available: 1000)
        XCTAssertEqual(open, 700)
        XCTAssertEqual(KeybindingMenuRows.listHeight(allRows: 3, available: 1000), 150)
    }
}
