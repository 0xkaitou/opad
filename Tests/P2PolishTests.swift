import CoreGraphics
import Foundation
import XCTest

/// The on-device polish sweep: the toast stays inside the focused tile, a workspace past a gap shows its number, the
/// GUI launcher keeps its host tag, a chromeless web app keeps a touch escape, the app grid's labels, scratch-note
/// names, the lock screen clock, the menu chevrons' contrast and Control API activity.
final class P2PolishTests: XCTestCase {
    // MARK: Toast inset

    func testToastStaysPinnedInTheTopRightRegardlessOfTileFrames() {
        let tiled = [CGRect(x: 10, y: 36, width: 485, height: 700), CGRect(x: 505, y: 36, width: 485, height: 700)]
        let floating = [CGRect(x: 10, y: 0, width: 400, height: 400)]
        let offscreen = [CGRect(x: 1200, y: 0, width: 400, height: 400)]
        XCTAssertEqual(NotificationStackLayout.trailingInset(screenWidth: 1000, tiles: []), NotificationStackLayout.trailingInset)
        XCTAssertEqual(NotificationStackLayout.trailingInset(screenWidth: 1000, tiles: tiled), NotificationStackLayout.trailingInset)
        XCTAssertEqual(NotificationStackLayout.trailingInset(screenWidth: 1000, tiles: floating), NotificationStackLayout.trailingInset)
        XCTAssertEqual(NotificationStackLayout.trailingInset(screenWidth: 1000, tiles: offscreen), NotificationStackLayout.trailingInset)
    }

    // MARK: Workspace number past a gap

    func testActiveWorkspacePastAGapShowsItsNumber() {
        let slots = BarWorkspaces.slots(occupied: [7], total: 10)          // 1-5 and 8
        XCTAssertEqual(slots, [0, 1, 2, 3, 4, 7])
        XCTAssertTrue(BarWorkspaces.activeShowsNumber(slots: slots, active: 7))
        XCTAssertEqual(BarWorkspaces.label(7), "8")
        XCTAssertFalse(BarWorkspaces.activeShowsNumber(slots: slots, active: 2))
        XCTAssertTrue(BarWorkspaces.activeShowsNumber(slots: BarWorkspaces.slots(occupied: [6, 8], total: 10), active: 8))
    }

    func testActiveWorkspaceWithNoGapKeepsItsGlyph() {
        let slots = BarWorkspaces.slots(occupied: [5, 6], total: 10)       // 1-7, no gap
        XCTAssertFalse(BarWorkspaces.activeShowsNumber(slots: slots, active: 6))
        XCTAssertFalse(BarWorkspaces.activeShowsNumber(slots: slots, active: 0))
        XCTAssertTrue(BarWorkspaces.activeShowsNumber(slots: [0, 1], active: 5), "a workspace missing from the row is named")
    }

    // MARK: GUI launcher rows

    func testLaunchRowCommandDropsTheProgramsDirectoryAndKeepsArguments() {
        XCTAssertEqual(GUILaunchRowText.command("/usr/local/lib/some/long/path/editor --new-window ~/notes"), "editor --new-window ~/notes")
        XCTAssertEqual(GUILaunchRowText.command("  /opt/app/bin/viewer  "), "viewer")
        XCTAssertEqual(GUILaunchRowText.command("firefox --private-window"), "firefox --private-window")
        XCTAssertEqual(GUILaunchRowText.command("env FOO=/a/b app"), "env FOO=/a/b app")
        XCTAssertEqual(GUILaunchRowText.command("dir/"), "dir/")
    }

    func testLaunchRowTagJoinsBackendAndHost() {
        XCTAssertEqual(GUILaunchRowText.tag(backend: "xpra", host: "workstation"), "xpra · workstation")
        XCTAssertEqual(GUILaunchRowText.tag(backend: nil, host: "workstation"), "workstation")
        XCTAssertEqual(GUILaunchRowText.tag(backend: "", host: nil), nil)
    }

    // MARK: Chromeless web app touch escape

    func testTouchEscapeShowsOnlyForChromelessWebAppsWithoutAKeyboard() {
        XCTAssertTrue(WebTouchEscape.shows(kind: .web, webApp: true, keyboardAttached: false, titlebar: false, editingAddress: false, findOpen: false))
        XCTAssertFalse(WebTouchEscape.shows(kind: .web, webApp: true, keyboardAttached: true, titlebar: false, editingAddress: false, findOpen: false), "100% chromeless with a keyboard")
        XCTAssertFalse(WebTouchEscape.shows(kind: .web, webApp: false, keyboardAttached: false, titlebar: false, editingAddress: false, findOpen: false), "the browser has its own bar")
        XCTAssertFalse(WebTouchEscape.shows(kind: .web, webApp: true, keyboardAttached: false, titlebar: true, editingAddress: false, findOpen: false))
        XCTAssertFalse(WebTouchEscape.shows(kind: .web, webApp: true, keyboardAttached: false, titlebar: false, editingAddress: true, findOpen: false))
        XCTAssertFalse(WebTouchEscape.shows(kind: .web, webApp: true, keyboardAttached: false, titlebar: false, editingAddress: false, findOpen: true))
        XCTAssertFalse(WebTouchEscape.shows(kind: .terminal, webApp: true, keyboardAttached: false, titlebar: false, editingAddress: false, findOpen: false))
    }

    // MARK: App grid labels

    func testAppGridLabelDropsTrailingEllipsis() {
        XCTAssertEqual(AppGridLabel.text("Linux GUI app..."), "Linux GUI app")
        XCTAssertEqual(AppGridLabel.text("Linux GUI app…"), "Linux GUI app")
        XCTAssertEqual(AppGridLabel.text("Files"), "Files")
        XCTAssertEqual(AppGridLabel.text("..."), "...")
    }

    // MARK: Notes

    func testScratchNotesHaveAFriendlyName() {
        XCTAssertEqual(NotesStore.displayName("scratch-1a2b3c4d"), "Scratch note")
        XCTAssertEqual(NotesStore.displayName("scratch-" + UUID().uuidString), "Scratch note")
        XCTAssertEqual(NotesStore.displayName("groceries"), "groceries.md")
        XCTAssertEqual(NotesStore.displayName("scratch-pad"), "scratch-pad.md", "a user's own note named scratch-… keeps its name")
        XCTAssertEqual(NotesStore.displayName(""), "note.md")
        XCTAssertTrue(NotesStore.isScratch("scratch-0123abcd"))
        XCTAssertFalse(NotesStore.isScratch("scratch-0123abcz"))
    }

    // MARK: Lock clock

    func testLockClockFormatsTimeAndDateLikeHyprlock() throws {
        let utc = try XCTUnwrap(TimeZone(identifier: "UTC"))
        let date = Date(timeIntervalSince1970: 1_764_934_500)                // 2025-12-05 11:35 UTC, a Friday
        XCTAssertEqual(LockClock.time(date, timeZone: utc), "11:35")
        XCTAssertEqual(LockClock.date(date, timeZone: utc), "Friday, 5 December")
        let evening = Date(timeIntervalSince1970: 1_764_964_800)             // 20:00 UTC: 24-hour, as the bar shows
        XCTAssertEqual(LockClock.time(evening, timeZone: utc), "20:00")
    }

    func testLockClockShrinksOverTheKeypad() {
        let lone = LockClock.metrics(keypad: false), keypad = LockClock.metrics(keypad: true)
        XCTAssertGreaterThan(lone.timeSize, keypad.timeSize)
        XCTAssertLessThan(keypad.topInset, lone.topInset)
        // On the smallest iPad (744 pt tall) the clock's block ends above the centred 403 pt keypad.
        let block = keypad.topInset + keypad.timeSize * 1.25 + keypad.dateSize * 1.25
        XCTAssertLessThan(block, (744 - 403) / 2)
    }

    // MARK: Control API activity

    func testControlActionsCountAsActivityButPollingDoesNot() {
        XCTAssertFalse(ControlCommand.status.countsAsActivity)
        XCTAssertFalse(ControlCommand.toast("hi").countsAsActivity)
        for cmd: ControlCommand in [.switchWorkspace(2), .openURL("https://example.com"), .openWebApp("Mail"), .openTerminal(host: nil),
                                    .sendText("ls"), .runPaletteAction("terminal"), .wake] {
            XCTAssertTrue(cmd.countsAsActivity, "\(cmd)")
        }
    }
}
