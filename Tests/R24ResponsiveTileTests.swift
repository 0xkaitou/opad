import XCTest

/// R24 all-apps responsive tile audit: pure rules behind the P0/P1 fixes.
final class R24ResponsiveTileTests: XCTestCase {
    private let area = CGRect(x: 0, y: 0, width: 1194, height: 780)

    // MARK: P0-1 Fastfetch adapts its logo to the width

    func testFastfetchCommandKeepsItsAppIDAndPicksALogoByWidth() {
        let command = TUIAppCatalog.fastfetchCommand
        XCTAssertTrue(command.hasPrefix("fastfetch "))
        XCTAssertEqual(TUICommandBuilder.appID(for: command), "org.omarchy.fastfetch")
        XCTAssertTrue(command.contains("-ge 116"))
        XCTAssertTrue(command.contains("-ge 72"))
        XCTAssertTrue(command.contains("--logo arch_small --logo-type builtin"))
        XCTAssertTrue(command.contains("--logo none"))
        XCTAssertTrue(command.contains("read -r _"))
    }

    /// fish and nushell login shells never parse the POSIX `$(...)` / `[ ]` / `${c:-80}` syntax: every TUI launch goes
    /// through `sh -lc '<command>'`, so the remote login shell only sees one single-quoted word. The catalog command
    /// itself stays bare so its app id is `org.omarchy.fastfetch`, not `org.omarchy.sh`.
    func testFastfetchRunsUnderPOSIXShEvenWhenTheLoginShellIsFish() {
        let command = TUIAppCatalog.fastfetchCommand
        let exec = TUICommandBuilder.loginExecCommand(for: command)
        XCTAssertTrue(exec.hasPrefix("sh -lc '"))
        XCTAssertTrue(exec.hasSuffix("'"))
        let inner = String(exec.dropFirst("sh -lc '".count).dropLast()).replacingOccurrences(of: "'\"'\"'", with: "'")
        XCTAssertEqual(inner, command)
    }

    func testBundledFastfetchAndAboutMenuShareTheAdaptiveCommand() {
        let stock = TUIAppCatalog.loadBundled(from: Bundle(for: Self.self))
        XCTAssertEqual(stock.first { $0.name == "Fastfetch" }?.command, TUIAppCatalog.fastfetchCommand)
        let root = OmarchyMenuCatalog.buildRoot(context: OmarchyMenuContext(
            webApps: [], tuiApps: [],
            themes: [.init(id: "builtin:tokyo-night", name: "Tokyo Night")],
            activeThemeID: "builtin:tokyo-night", showsHeaders: true, animationsEnabled: true, barHidden: false,
            telemetryEnabled: false, waybarImportEnabled: false, scratchpadVisible: false, monocleActive: false,
            followFocus: false, leader: .option, activeHostName: nil, customWidgets: [], extensions: nil))
        let system = root.children?.first { $0.label == "System" }
        let about = system?.children?.first { $0.id == "system.about" }
        XCTAssertEqual(about?.action, .openTUI(name: "Fastfetch", command: TUIAppCatalog.fastfetchCommand, host: nil))
    }

    // MARK: P0-2 btop / About float at their minimum grid

    func testFloatRuleCoversBtopHtopAndFastfetchOnly() {
        XCTAssertTrue(TUIFloatRule.floats("org.omarchy.btop"))
        XCTAssertTrue(TUIFloatRule.floats("org.omarchy.fastfetch"))
        XCTAssertTrue(TUIFloatRule.floats("org.omarchy.htop"))
        XCTAssertFalse(TUIFloatRule.floats("org.omarchy.lazygit"))
        XCTAssertNil(TUIFloatRule.frame(for: "org.omarchy.nvim", fontSize: 13, in: area))
    }

    func testBtopFrameHoldsEightyTwoByTwentySixAndIsCentred() throws {
        let frame = try XCTUnwrap(TUIFloatRule.frame(for: "org.omarchy.btop", fontSize: 13, in: area))
        XCTAssertGreaterThanOrEqual(frame.width - TUIFloatRule.chrome.width, 82 * 8)
        XCTAssertGreaterThanOrEqual(frame.height - TUIFloatRule.chrome.height, 26 * 18)
        // Upstream floats btop at 875x600: never smaller than that on a full iPad.
        XCTAssertGreaterThanOrEqual(frame.width, 700)
        XCTAssertEqual(frame.midX, area.midX, accuracy: 1)
        XCTAssertEqual(frame.midY, area.midY, accuracy: 1)
        XCTAssertTrue(area.contains(frame))
    }

    func testFastfetchFrameHoldsTheFullLogoAndScalesWithFont() throws {
        let at13 = try XCTUnwrap(TUIFloatRule.frame(for: "org.omarchy.fastfetch", fontSize: 13, in: area))
        XCTAssertGreaterThanOrEqual(at13.width - TUIFloatRule.chrome.width, 116 * 8)
        let big = CGRect(x: 0, y: 0, width: 2400, height: 1600)
        let at13Big = TUIFloatRule.size(for: .init(cols: 118, rows: 32), fontSize: 13, in: big)
        let at16Big = TUIFloatRule.size(for: .init(cols: 118, rows: 32), fontSize: 16, in: big)
        XCTAssertGreaterThan(at16Big.width, at13Big.width)
    }

    func testFloatFrameIsClampedOnASmallArea() throws {
        let small = CGRect(x: 0, y: 0, width: 700, height: 500)
        let frame = try XCTUnwrap(TUIFloatRule.frame(for: "org.omarchy.fastfetch", fontSize: 13, in: small))
        XCTAssertTrue(small.contains(frame))
    }

    // MARK: P0-3 two Notes tiles never share one buffer

    func testSecondNotesTileSkipsTheNoteTheFirstHolds() {
        let first = Tile(kind: .notes, address: "notes-2026")
        var desk = Desktop(config: Config(workspaces: [[.terminal]]))
        desk.spaces[0].root = .leaf(first)
        let second = UUID()
        let held = NotesStore.heldNoteIDs(in: desk, excluding: second)
        XCTAssertEqual(held, ["notes-2026"])
        let id = NotesStore.initialNoteID(address: nil, latest: "notes-2026", heldByOthers: held, tileID: second)
        XCTAssertNotEqual(id, "notes-2026")
        XCTAssertTrue(id.hasPrefix("scratch-"))
        // The tile that holds it still reopens it, and a free latest note is reused.
        XCTAssertEqual(NotesStore.heldNoteIDs(in: desk, excluding: first.id), [])
        XCTAssertEqual(NotesStore.initialNoteID(address: "notes-2026", latest: "x", heldByOthers: [], tileID: first.id), "notes-2026")
        XCTAssertEqual(NotesStore.initialNoteID(address: nil, latest: "other", heldByOthers: held, tileID: second), "other")
    }

    func testHeldNotesIncludeTheScratchpad() {
        var desk = Desktop(config: Config(workspaces: [[.terminal]]))
        desk.scratchpad = Scratchpad(tile: Tile(kind: .notes, address: "pad-note"), visible: false)
        XCTAssertEqual(NotesStore.heldNoteIDs(in: desk, excluding: UUID()), ["pad-note"])
    }

    func testUntouchedNoteIsNotSavedAgain() {
        XCTAssertFalse(NotesStore.needsSave(content: "# a", lastSaved: "# a"))
        XCTAssertTrue(NotesStore.needsSave(content: "# a!", lastSaved: "# a"))
        XCTAssertTrue(NotesStore.needsSave(content: "", lastSaved: nil))
    }

    func testClosingAnUntouchedTileKeepsTheOtherTilesSave() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        _ = try NotesStore.save(id: "shared", content: "old", in: dir)
        // Tile B loaded "old" and never edited; tile A saved "new". B closing must not write "old" back.
        let bLoaded = NotesStore.load(id: "shared", in: dir)
        _ = try NotesStore.save(id: "shared", content: "new", in: dir)
        if NotesStore.needsSave(content: bLoaded, lastSaved: bLoaded) { _ = try NotesStore.save(id: "shared", content: bLoaded, in: dir) }
        XCTAssertEqual(NotesStore.load(id: "shared", in: dir), "new")
    }

    // MARK: P0-4 web tiles go mobile below 768 pt

    func testWebLayoutModeByWidthAndGoogleSignIn() {
        XCTAssertEqual(WebLayoutPolicy.mode(forWidth: 0), .desktop)
        XCTAssertEqual(WebLayoutPolicy.mode(forWidth: 501), .mobile)
        XCTAssertEqual(WebLayoutPolicy.mode(forWidth: 767.5), .mobile)
        XCTAssertEqual(WebLayoutPolicy.mode(forWidth: 768), .desktop)
        XCTAssertEqual(WebLayoutPolicy.mode(forWidth: 1194), .desktop)
        XCTAssertEqual(WebLayoutPolicy.mode(forWidth: 501, host: "accounts.google.com"), .desktop)
        XCTAssertEqual(WebLayoutPolicy.mode(forWidth: 501, host: "open.spotify.com"), .mobile)
        XCTAssertEqual(WebLayoutPolicy.mode(forWidth: 501, host: "chatgpt.com"), .mobile)
        XCTAssertEqual(WebLayoutPolicy.mode(forWidth: 501, host: "claude.ai"), .mobile)
        XCTAssertFalse(WebLayoutPolicy.needsDesktopUA(host: "evilaccounts.google.com.example"))
        XCTAssertFalse(WebLayoutPolicy.needsDesktopUA(host: "notdiscord.com"))
        for host in ["web.whatsapp.com", "messages.google.com", "discord.com", "ptb.discord.com"] {
            XCTAssertEqual(WebLayoutPolicy.mode(forWidth: 501, host: host), .desktop, "\(host) sends a phone UA away from its web client")
        }
        XCTAssertTrue(WebLayoutPolicy.userAgent(for: .mobile).contains("iPhone"))
        XCTAssertTrue(WebLayoutPolicy.userAgent(for: .desktop).contains("Macintosh"))
    }

    func testWebReloadsOnlyWhenTheWidthCrossesTheBreakpoint() {
        XCTAssertFalse(WebLayoutPolicy.needsReload(laidOutAs: nil, nowWidth: 500, host: nil))
        XCTAssertFalse(WebLayoutPolicy.needsReload(laidOutAs: .desktop, nowWidth: 900, host: nil))
        XCTAssertTrue(WebLayoutPolicy.needsReload(laidOutAs: .desktop, nowWidth: 500, host: "open.spotify.com"))
        XCTAssertTrue(WebLayoutPolicy.needsReload(laidOutAs: .mobile, nowWidth: 1000, host: "open.spotify.com"))
        XCTAssertFalse(WebLayoutPolicy.needsReload(laidOutAs: .desktop, nowWidth: 500, host: "accounts.google.com"))
        XCTAssertFalse(WebLayoutPolicy.animatesFrameResize(for: .web), "web tiles snap straight to target frame to avoid WKWebView IPC backlog")
        XCTAssertTrue(WebLayoutPolicy.animatesFrameResize(for: .terminal))
        XCTAssertTrue(WebLayoutPolicy.animatesFrameResize(for: .notes))

        // WebPageSurfaceProbe: CSS color parsing + zero-redundancy 100% zoom skip on responsive pages
        let spotify = WebPageSurfaceProbe.parseCSSColor("rgb(18, 18, 18)")
        XCTAssertNotNil(spotify)
        XCTAssertEqual(spotify?.r ?? -1, 18.0 / 255.0, accuracy: 0.001)
        XCTAssertNil(WebPageSurfaceProbe.parseCSSColor("rgba(0, 0, 0, 0)"))
        XCTAssertNil(WebPageSurfaceProbe.parseCSSColor("transparent"))
        XCTAssertFalse(WebPageSurfaceProbe.needsZoomRenderOnResize(storedZoom: 1, appliedZoom: 1, pageHasFixedViewportWidth: false))
        XCTAssertTrue(WebPageSurfaceProbe.needsZoomRenderOnResize(storedZoom: 1, appliedZoom: 1, pageHasFixedViewportWidth: true))
        XCTAssertTrue(WebPageSurfaceProbe.needsZoomRenderOnResize(storedZoom: 1, appliedZoom: 1, pageHasFixedViewportWidth: nil))
        XCTAssertTrue(WebPageSurfaceProbe.needsZoomRenderOnResize(storedZoom: 1.25, appliedZoom: 1, pageHasFixedViewportWidth: false))
        XCTAssertTrue(WebPageSurfaceProbe.needsZoomRenderOnResize(storedZoom: 1, appliedZoom: 1.25, pageHasFixedViewportWidth: false))
    }

    // MARK: P1-9 floating terminals are opaque in stock

    func testStockFloatingTerminalIsOpaqueGlassyStaysGlassy() {
        XCTAssertEqual(WindowOpacityMode.stock.opacity(for: .terminal, focused: false), 0.96)
        XCTAssertEqual(WindowOpacityMode.stock.opacity(for: .terminal, focused: false, floating: true), 1)
        XCTAssertEqual(WindowOpacityMode.stock.opacity(for: .terminal, focused: true, floating: true), 1)
        XCTAssertEqual(WindowOpacityMode.glassy.opacity(for: .terminal, focused: true, floating: true), 0.75)
        XCTAssertEqual(WindowOpacityMode.opaque.opacity(for: .terminal, focused: true, floating: true), 1)
    }
    // MARK: P2 craft sweep

    func testHtopFloatsWideEnoughForItsCommandColumn() throws {
        let frame = try XCTUnwrap(TUIFloatRule.frame(for: "org.omarchy.htop", fontSize: 13, in: area))
        XCTAssertGreaterThanOrEqual(frame.width - TUIFloatRule.chrome.width, 80 * 8)
        XCTAssertTrue(area.contains(frame))
    }

    private func floatingWorkspace() -> (Workspace, [Tile]) {
        var ws = Workspace()
        let tiles = [Tile(kind: .terminal), Tile(kind: .web)]
        for t in tiles { ws.add(t, in: area) }
        ws.setMode(.floating, in: area)
        return (ws, tiles)
    }

    func testKeyResizeGrowsAndShrinksTheFocusedFloat() throws {
        var (ws, t) = floatingWorkspace()
        ws.focus = t[1].id
        let before = try XCTUnwrap(ws.floating?.frames[t[1].id])
        let other = ws.floating?.frames[t[0].id]
        XCTAssertTrue(ws.resizeFocusedFloat(.right, step: FloatingLayout.resizeStep, in: area))
        let wider = try XCTUnwrap(ws.floating?.frames[t[1].id])
        XCTAssertEqual(wider.width, before.width + FloatingLayout.resizeStep, accuracy: 1)
        XCTAssertTrue(area.insetBy(dx: -1, dy: -1).contains(wider), "grows but stays on screen")
        XCTAssertTrue(ws.resizeFocusedFloat(.up, step: FloatingLayout.resizeStepFine, in: area))
        XCTAssertEqual(try XCTUnwrap(ws.floating?.frames[t[1].id]).height, wider.height - FloatingLayout.resizeStepFine, accuracy: 1)
        XCTAssertEqual(ws.floating?.frames[t[0].id], other, "other windows untouched")
    }

    func testKeyResizeMovesAPopoutButNotATiledWindow() throws {
        var ws = Workspace()
        let a = Tile(kind: .terminal), b = Tile(kind: .web)
        for t in [a, b] { ws.add(t, in: area) }
        XCTAssertTrue(ws.popOut(b.id, in: area))
        ws.focus = b.id
        let before = try XCTUnwrap(ws.popouts?.frames[b.id])
        XCTAssertTrue(ws.resizeFocusedFloat(.down, step: FloatingLayout.resizeStep, in: area))
        XCTAssertGreaterThan(try XCTUnwrap(ws.popouts?.frames[b.id]).height, before.height)
        ws.focus = a.id
        XCTAssertFalse(ws.resizeFocusedFloat(.right, step: FloatingLayout.resizeStep, in: area), "tiled focus moves dividers instead")
    }

    private func item(_ label: String, _ aliases: [String] = []) -> OmarchyMenuItem {
        OmarchyMenuItem(id: label, icon: "", label: label, description: nil, aliases: aliases, checked: false,
                        requiresConfirm: false, themePreviewID: nil, action: nil, children: nil)
    }

    func testAppGridRanksExactThenPrefixThenWordThenSubstring() {
        let apps = [item("Activity Monitor", ["btop"]), item("Spotify"), item("Stop Watch"), item("htop"),
                    item("Desktop Top"), item("Top Notes"), item("Top"), item("Calculator")]
        XCTAssertEqual(AppGridSearch.filter(apps, query: " TOP ").map(\.label),
                       ["Top", "Top Notes", "Desktop Top", "Activity Monitor", "Stop Watch", "htop"])
        XCTAssertEqual(AppGridSearch.filter(apps, query: "btop").first?.label, "Activity Monitor", "exact alias wins")
        XCTAssertEqual(AppGridSearch.filter(apps, query: "").count, apps.count)
        XCTAssertTrue(AppGridSearch.filter(apps, query: "zzz").isEmpty)
    }

    func testDemoShellAnswersSttySize() {
        XCTAssertTrue(DemoShell.run("stty size", leader: "⌥", size: (rows: 40, cols: 132)).hasPrefix("\r\n40 132\r\n"))
        XCTAssertTrue(DemoShell.run("stty", leader: "⌥", size: (rows: 40, cols: 132)).contains("usage: stty size"))
        XCTAssertTrue(DemoShell.run("help", leader: "⌥").contains("stty size"))
    }

    func testCycleLayoutKeybindingFitsItsRow() {
        let row = KeybindingsCatalog.entries(leader: .option).first { $0.action == "layout" }
        XCTAssertEqual(row?.title, "Cycle layout (tiling / floating / scrolling)")
    }

    func testHostlessGuiCopyIsGrammatical() {
        XCTAssertTrue(FirstRunAdvice.needsHost(for: "Linux GUI app").hasPrefix("Linux GUI app runs over SSH"))
    }
}
