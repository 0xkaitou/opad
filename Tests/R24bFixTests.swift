import XCTest
import CoreGraphics

/// R24b: pure rules behind the Notes, web reload and TUI float fixes.
final class R24bFixTests: XCTestCase {
    // MARK: P0-3: a note another tile holds is never opened in a second editor

    func testSavedAddressHeldByAnotherTileIsNotShared() {
        let id = UUID()
        XCTAssertEqual(NotesStore.initialNoteID(address: "ideas", latest: "ideas", heldByOthers: ["ideas"], tileID: id),
                       "scratch-" + String(id.uuidString.prefix(8)).lowercased())
        XCTAssertEqual(NotesStore.initialNoteID(address: "ideas", latest: "todo", heldByOthers: ["ideas"], tileID: id), "todo")
        XCTAssertEqual(NotesStore.initialNoteID(address: "ideas", latest: "todo", heldByOthers: [], tileID: id), "ideas")
    }

    func testOpenAddressSkipsAHeldLatestNote() {
        XCTAssertEqual(NotesStore.openAddress(latest: "ideas", held: []), "ideas")
        XCTAssertNil(NotesStore.openAddress(latest: "ideas", held: ["ideas"]))
        XCTAssertNil(NotesStore.openAddress(latest: nil, held: []))
    }

    func testFirstOfTwoRestoredTilesKeepsTheSharedNote() {
        let a = Tile(kind: .notes, address: "ideas")
        let b = Tile(kind: .notes, address: "ideas")
        var desk = Desktop(config: Config(workspaces: []))
        desk.spaces[0].root = .split(UUID(), .columns, 0.5, .leaf(a), .leaf(b))
        XCTAssertTrue(NotesStore.heldNoteIDs(in: desk, before: a.id).isEmpty, "the first tile keeps its note on every re-appear")
        XCTAssertEqual(NotesStore.heldNoteIDs(in: desk, before: b.id), ["ideas"], "the second moves off it")
    }

    // MARK: n-N2: Find open never resigns the editor the user is typing in

    func testFindBarDoesNotResignTheEditor() {
        XCTAssertEqual(NotesEditorFocus.action(tileFocused: true, claims: false, isFirstResponder: true), .keep)
        XCTAssertEqual(NotesEditorFocus.action(tileFocused: true, claims: false, isFirstResponder: false), .keep, "Find keeps its field")
        XCTAssertEqual(NotesEditorFocus.action(tileFocused: true, claims: true, isFirstResponder: false), .claim)
        XCTAssertEqual(NotesEditorFocus.action(tileFocused: false, claims: true, isFirstResponder: true), .resign)
        XCTAssertEqual(NotesEditorFocus.action(tileFocused: false, claims: false, isFirstResponder: false), .keep)
    }

    // MARK: w-NEW-1: a 768 pt crossing never reloads over typed form text

    func testModeReloadSkipsWhileEditing() {
        XCTAssertEqual(WebModeReload.decision(probe: ["editing": true, "x": 0, "y": 400] as [String: Any]), .skip)
        XCTAssertEqual(WebModeReload.decision(probe: nil), .skip, "no answer never risks typed text")
        XCTAssertEqual(WebModeReload.decision(probe: "garbage"), .skip)
        XCTAssertEqual(WebModeReload.decision(probe: ["editing": false, "x": 12, "y": 840.5] as [String: Any]),
                       .reload(scrollX: 12, scrollY: 840.5))
        XCTAssertEqual(WebModeReload.decision(probe: ["editing": false, "playingMedia": true, "x": 0, "y": 0] as [String: Any]),
                       .skip, "playing audio/video must never reload across a split resize")
        XCTAssertTrue(WebModeReload.probeScript.contains("playingMedia"))
        XCTAssertTrue(WebModeReload.probeScript.contains("mediaSession"))
        XCTAssertEqual(WebModeReload.decision(probe: ["editing": false, "responsiveFit": true, "x": 0, "y": 0] as [String: Any]),
                       .skip, "responsive width=device-width pages without overflow skip redundant reload")
        XCTAssertTrue(WebModeReload.probeScript.contains("responsiveFit"))
    }

    func testModeReloadScriptsCoverFormsAndRestoreScroll() {
        for needle in ["activeElement", "isContentEditable", "textarea", "defaultValue", "__opadEdited", "scrollY"] {
            XCTAssertTrue(WebModeReload.probeScript.contains(needle), needle)
        }
        XCTAssertTrue(WebModeReload.editTrackerScript.contains("'input'"))
        XCTAssertEqual(WebModeReload.restoreScript(scrollX: 0, scrollY: 840.5), "window.scrollTo(0, 841);")
    }

    // MARK: TUI floats meet their column targets and cascade

    private let area = CGRect(x: 0, y: 0, width: 1366, height: 980)

    func testEachTUIFloatClearsItsTargetWithColumnsToSpare() throws {
        for (app, cols) in [("org.omarchy.btop", 82), ("org.omarchy.htop", 80), ("org.omarchy.fastfetch", 118)] {
            let f = try XCTUnwrap(TUIFloatRule.frame(for: app, fontSize: 13, in: area))
            let usable = f.width - 2 * 14 // the terminal's real padding
            XCTAssertGreaterThanOrEqual(Int(usable / 8.1), cols, "\(app) holds \(cols) cols even with a slightly wide cell")
        }
        XCTAssertEqual(TUIFloatRule.chrome.width, 28)
    }

    func testSuccessiveTUIFloatsCascade() throws {
        let btop = try XCTUnwrap(TUIFloatRule.frame(for: "org.omarchy.btop", fontSize: 13, in: area, avoiding: []))
        let htop = try XCTUnwrap(TUIFloatRule.frame(for: "org.omarchy.htop", fontSize: 13, in: area, avoiding: [btop]))
        XCTAssertNotEqual(htop.origin, btop.origin)
        let about = try XCTUnwrap(TUIFloatRule.frame(for: "org.omarchy.btop", fontSize: 13, in: area, avoiding: [btop, htop]))
        XCTAssertNotEqual(about.origin, btop.origin)
        XCTAssertNotEqual(about.origin, htop.origin)
        XCTAssertTrue(area.contains(about))
    }
}
