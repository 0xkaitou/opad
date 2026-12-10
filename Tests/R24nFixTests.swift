import XCTest

/// R24n: a sight read re-checks privacy, lock and the tile after the page answers; dictation's short hold
/// gives a call back even before WebKit reports it muted; `logs` refuses links and reads only the tail; a capturing
/// page is never reloaded at the breakpoint; the private toggle is in the menu and the palette.
@MainActor final class R24nFixTests: XCTestCase {

    private var dir: URL!
    override func setUp() {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("r24n-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    override func tearDown() { try? FileManager.default.removeItem(at: dir) }


    // MARK: P0-3: a short hold before WebKit reports the mute

    func testAShortHoldBeforeKVOFlipsGivesTheCallBack() {
        var muter = WebMicMuter<Int>()
        XCTAssertEqual(muter.acquire("prime", states: [1: .active]), [1])
        // Cancelled 0.1 s later: WebKit still reports the page live (its .muted lands 0.33-0.41 s after).
        XCTAssertEqual(muter.release("prime", states: [1: .active], at: 10), [1], "the pending mute is undone")
        XCTAssertEqual(muter.changed(1, to: .muted, at: 10.3), .active, "the late .muted is answered with live")
        XCTAssertNil(muter.changed(1, to: .muted, at: 10.5), "only once")
    }

    func testALateMuteOutsideTheWindowIsLeftAlone() {
        var muter = WebMicMuter<Int>()
        _ = muter.acquire("prime", states: [1: .active])
        _ = muter.release("prime", states: [1: .active], at: 10)
        XCTAssertNil(muter.changed(1, to: .muted, at: 10 + WebMicMuter<Int>.lateWindow + 1), "a mute long after is the page's own")
    }

    func testALiveReportAfterReleaseEndsTheLateWatch() {
        var muter = WebMicMuter<Int>()
        _ = muter.acquire("prime", states: [1: .active])
        _ = muter.release("prime", states: [1: .active], at: 10)
        XCTAssertNil(muter.changed(1, to: .active, at: 10.2))
        XCTAssertNil(muter.changed(1, to: .muted, at: 10.4), "the page muted itself after it came back")
    }

    func testANewHoldCancelsTheLateWatch() {
        var muter = WebMicMuter<Int>()
        _ = muter.acquire("prime", states: [1: .active])
        _ = muter.release("prime", states: [1: .active], at: 10)
        XCTAssertEqual(muter.acquire("on-device", states: [1: .active]), [1])
        XCTAssertNil(muter.changed(1, to: .muted, at: 10.3), "muted again for the new hold, and kept")
        XCTAssertEqual(muter.release("on-device", states: [1: .muted], at: 12), [1])
    }


    // MARK: P1-9: a capturing page keeps its layout

    func testACapturingPageIsNeverReloaded() {
        let clean: [String: Any] = ["editing": false, "x": 0, "y": 120]
        XCTAssertEqual(WebModeReload.decision(probe: clean), .reload(scrollX: 0, scrollY: 120))
        XCTAssertEqual(WebModeReload.decision(probe: clean, capturing: true), .skip)
    }

    // MARK: P1-7: the private toggle can be found

    private func context(focusedPrivate: Bool?) -> OmarchyMenuContext {
        OmarchyMenuContext(webApps: [], tuiApps: [], themes: [], activeThemeID: "", showsHeaders: true, animationsEnabled: true,
                           barHidden: false, telemetryEnabled: false, waybarImportEnabled: false, scratchpadVisible: false,
                           monocleActive: false, followFocus: false, leader: .option, focusedTilePrivate: focusedPrivate,
                           customWidgets: [], extensions: nil)
    }

    private func find(_ id: String, in item: OmarchyMenuItem) -> OmarchyMenuItem? {
        if item.id == id { return item }
        for child in item.children ?? [] { if let hit = find(id, in: child) { return hit } }
        return nil
    }

    func testTheOmarchyMenuHidesAndShowsTheFocusedWindow() throws {
        let hide = try XCTUnwrap(find("system.tilePrivate", in: OmarchyMenuCatalog.buildRoot(context: context(focusedPrivate: false))))
        XCTAssertEqual(hide.label, "Hide window from agents")
        XCTAssertEqual(hide.action, .toggleTilePrivate)
        let show = try XCTUnwrap(find("system.tilePrivate", in: OmarchyMenuCatalog.buildRoot(context: context(focusedPrivate: true))))
        XCTAssertEqual(show.label, "Show window to agents")
    }

    func testThePaletteListsThePrivateToggle() {
        let rows = KeybindingMenuRows.rows(from: KeybindingsCatalog.entries(leader: .option))
        let hits = KeybindingMenuRows.filter(rows, query: "agents")
        XCTAssertTrue(hits.contains { $0.action == "tile-private" })
    }
}
