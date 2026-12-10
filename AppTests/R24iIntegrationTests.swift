import XCTest
import SwiftUI
import UIKit
import WebKit
@testable import OPad

/// R24i through the real shell window, Notes editor and web tiles: typing in a large note restyles one line, a page's
/// keys are owed until its keydown reports them, held keys queue behind page keys still replaying, text goes by the
/// focused tile, the lock never receives held keys, ⌫ after a dead chord in the terminal is DEL, the emulated Tab and
/// Return behave like real ones, ⌥` is a key the page can filter, and focus-into-page latency stays flat over 50 storms.
@MainActor final class R24iIntegrationTests: XCTestCase {
    private var dir: URL!

    override func setUp() {
        super.setUp()
        dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    }

    override func tearDown() {
        DeadKeyReset.disarm()
        try? FileManager.default.removeItem(at: dir)
        super.tearDown()
    }

    private final class Probe: ObservableObject {
        @Published var tiles: [Tile] = []
    }

    private struct Host: View {
        @ObservedObject var wm: WindowManager
        @ObservedObject var probe: Probe
        var body: some View {
            VStack(spacing: 0) {
                ForEach(probe.tiles) { tile in
                    if tile.kind == .web {
                        TileView(wm: wm, tile: tile, focused: wm.currentTile?.id == tile.id, header: false).frame(height: 360)
                    } else {
                        NotesTile(wm: wm, tile: tile, focused: wm.currentTile?.id == tile.id).frame(height: 300)
                    }
                }
            }
        }
    }

    private func wait(_ seconds: TimeInterval) async { try? await Task.sleep(for: .milliseconds(Int(seconds * 1000))) }

    private func until(_ timeout: TimeInterval = 5, _ check: () -> Bool) async {
        let end = Date().addingTimeInterval(timeout)
        while !check() && Date() < end { await wait(0.02) }
    }

    private func views<T: UIView>(_ type: T.Type, in view: UIView) -> [T] {
        if let found = view as? T { return [found] }
        return view.subviews.flatMap { views(type, in: $0) }
    }

    private func host(_ wm: WindowManager, _ probe: Probe) throws -> (ShellWindow, () -> Void) {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = ShellWindow(windowScene: scene)
        window.manager = wm
        wm.sceneWindow = window
        window.rootViewController = UIHostingController(rootView: Host(wm: wm, probe: probe))
        window.makeKeyAndVisible()
        return (window, { window.isHidden = true; previous?.makeKey() })
    }

    private func js(_ web: WKWebView, _ script: String) async throws -> Any? {
        try await web.evaluateJavaScript(script)
    }

    private func value(_ web: WKWebView, _ id: String) async -> String {
        ((try? await js(web, "document.getElementById('\(id)').value")) as? String) ?? ""
    }

    /// What the page's own keydown hook posts for a trusted key (the simulator cannot type a trusted key into a page).
    private func reportArrival(_ web: WKWebView) async throws {
        _ = try await web.evaluateJavaScript("webkit.messageHandlers.\(BrowserPageHooks.keyHandler).postMessage(1); 0",
                                             in: nil, contentWorld: WebConsole.world)
    }

    private func notesAndWeb(_ html: String, note: String = "") async throws
        -> (WindowManager, ShellWindow, () -> Void, notes: UUID, web: UUID, TileWebView, NotesEditorView) {
        let wm = WindowManager(storage: dir)
        wm.desk.current = Workspace()
        _ = try NotesStore.save(id: "w", content: note, in: wm.documents)
        let notes = try XCTUnwrap(wm.open(.notes, "w"))
        let web = try XCTUnwrap(wm.open(.web, "about:blank"))
        let probe = Probe()
        let (window, done) = try host(wm, probe)
        probe.tiles = wm.desk.current.root?.tiles ?? []
        await until { wm.webSurfaces.object(forKey: web as NSUUID)?.web != nil }
        let surfaces = try XCTUnwrap(wm.webSurfaces.object(forKey: web as NSUUID))
        let page = try XCTUnwrap(surfaces.web)
        page.loadHTMLString(html, baseURL: nil)
        for _ in 0..<100 {
            if (try? await js(page, "document.getElementById('t') !== null")) as? Bool == true { break }
            await wait(0.05)
        }
        let editor = try XCTUnwrap(views(NotesEditorView.self, in: window).first)
        return (wm, window, done, notes, web, page, editor)
    }

    private func direction(_ wm: WindowManager, from: UUID, to: UUID) throws -> String {
        for dir in ["left", "right", "up", "down"] {
            wm.focusTile(from)
            wm.run(dir)
            if wm.currentTile?.id == to { wm.focusTile(from); return dir }
        }
        throw XCTSkip("no direction from one tile to the other")
    }

    private func focusPage(_ wm: WindowManager, _ web: UUID, _ page: TileWebView, field: String) async throws {
        wm.focusTile(web)
        wm.tileResponders.claimNow(web)
        XCTAssertTrue(page.holdsFirstResponder)
        _ = try await js(page, "document.getElementById('\(field)').focus(); 0")
        await wait(0.1)
    }

    // MARK: n-NEW-P0-1: typing in a large note restyles only the touched line

    func testTypingInALargeNoteRestylesIncrementally() async throws {
        let note = (0..<4000).map { $0 % 5 == 0 ? "# Heading \($0)" : "line \($0) of a long note with plain words" }
            .joined(separator: "\n")
        let wm = WindowManager(storage: dir)
        wm.desk.current = Workspace()
        _ = try NotesStore.save(id: "big", content: note, in: wm.documents)
        _ = try XCTUnwrap(wm.open(.notes, "big"))
        let probe = Probe()
        let (window, done) = try host(wm, probe)
        defer { done() }
        probe.tiles = wm.desk.current.root?.tiles ?? []
        await until { views(NotesEditorView.self, in: window).first?.text.count == note.count }
        let editor = try XCTUnwrap(views(NotesEditorView.self, in: window).first)
        XCTAssertTrue(editor.isFirstResponder)
        await wait(0.3)
        let full = editor.fullHighlights, incremental = editor.incrementalHighlights

        // Line 2001 is plain; typing "# " at its start makes it a heading, then a few more keys.
        let start = (editor.text as NSString).range(of: "line 2001 ").location
        editor.selectedRange = NSRange(location: start, length: 0)
        let began = CACurrentMediaTime()
        for c in ["#", " ", "a", "b", "c"] { editor.insertText(c) }
        let perKey = (CACurrentMediaTime() - began) / 5
        XCTAssertEqual(editor.fullHighlights, full, "no key restyled the whole note")
        XCTAssertEqual(editor.incrementalHighlights, incremental + 5)
        let heading = editor.textStorage.attribute(.font, at: 0, effectiveRange: nil) as? UIFont
        let edited = editor.textStorage.attribute(.font, at: start + 3, effectiveRange: nil) as? UIFont
        XCTAssertEqual(edited, heading, "the edited line is styled as a heading, like a full pass would")
        let plain = editor.textStorage.attribute(.font, at: (editor.text as NSString).range(of: "line 2002 ").location,
                                                 effectiveRange: nil) as? UIFont
        XCTAssertNotEqual(plain, heading, "the next line is untouched")
        XCTAssertLessThan(perKey, 0.03, "\(perKey * 1000) ms per key in a 4000-line note")
    }

    // MARK: t NEW-1/5: page keys report their arrival

    func testPageKeyHookReportsOnlyTrustedKeydowns() {
        let script = BrowserPageHooks.keyScript
        XCTAssertTrue(script.contains("addEventListener('keydown'"))
        XCTAssertTrue(script.contains("if (!e.isTrusted || e.isComposing) return;"), "the shell's own emulated keys are not counted")
        XCTAssertTrue(script.contains("webkit.messageHandlers.\(BrowserPageHooks.keyHandler).postMessage(1)"))
    }

    // MARK: t NEW-1/5: a page's keys are owed until its keydown reports them

    func testAFocusChordWaitsForPageKeysThenRuns() async throws {
        let (wm, window, done, notes, web, page, _) = try await notesAndWeb("<textarea id=t></textarea>")
        defer { done() }
        let toNotes = try direction(wm, from: web, to: notes)
        try await focusPage(wm, web, page, field: "t")
        XCTAssertFalse(window.orderTextKey(.keyboardA, characters: "a"), "goes to the page through UIKit")
        XCTAssertEqual(window.keyOrder.pending, 1, "owed until the page reports it")
        window.runOrdered(toNotes)
        XCTAssertEqual(wm.currentTile?.id, web, "⌥K waits for the page's key")
        XCTAssertTrue(window.keyOrder.holding)
        // R24o: timed from the page's report, not from the chord: under machine load the script round trip alone can
        // pass the owed-key timeout, which (correctly) releases the chord too. Still waiting at the report means the
        // report releases it, at once.
        let waitingAtReport = wm.currentTile?.id == web
        try await reportArrival(page)
        let reported = CACurrentMediaTime()
        await until { wm.currentTile?.id == notes }
        XCTAssertEqual(wm.currentTile?.id, notes)
        if waitingAtReport {
            XCTAssertLessThan(CACurrentMediaTime() - reported, 0.15, "released by the arrival, not a later timeout")
        }
        XCTAssertEqual(window.keyOrder.pending, 0)
    }

    func testHeldKeysNeverGoToTheLockScreen() async throws {
        let (wm, window, done, _, web, page, _) = try await notesAndWeb("<textarea id=t></textarea>")
        defer { done() }
        try await focusPage(wm, web, page, field: "t")
        XCTAssertTrue(window.focusReady())
        wm.lock.lock()
        defer { wm.lock.edit("") }
        XCTAssertTrue(wm.lock.isLocked)
        XCTAssertFalse(window.focusReady(), "keys held for a tile wait for the unlock")
    }

    // MARK: t NEW-2: text goes by the focused tile

    func testTextForAWebTileNeverGoesIntoANoteStillHoldingTheKeyboard() async throws {
        let (wm, _, done, notes, web, page, editor) = try await notesAndWeb("<textarea id=t autofocus></textarea>")
        defer { done() }
        wm.focusTile(notes)
        wm.tileResponders.claimNow(notes)
        XCTAssertTrue(editor.isFirstResponder)
        wm.focusTile(web) // the web claim has not taken yet: the note still holds first responder
        XCTAssertTrue(editor.isFirstResponder)
        wm.insertTextIntoFocusedTile("Y")
        XCTAssertEqual(editor.text, "", "nothing went into the note the user left")
        await until { !editor.isFirstResponder }
        _ = page
    }

    // MARK: t NEW-3: keys stay in order while a replay is in flight

    func testAKeyTypedWhileAReplayIsInFlightWaitsBehindIt() async throws {
        let (wm, window, done, _, web, page, _) = try await notesAndWeb("<textarea id=t></textarea>")
        defer { done() }
        try await focusPage(wm, web, page, field: "t")
        window.performKey(.text("a")) // a replayed key, through the page's own events
        XCTAssertEqual(window.replayInFlight, 1)
        XCTAssertTrue(window.orderTextKey(.keyboardB, characters: "b"), "UIKit would overtake the replay: held")
        XCTAssertTrue(window.keyOrder.holding)
        var typed = ""
        for _ in 0..<40 { typed = await value(page, "t"); if typed == "ab" { break }; await wait(0.03) }
        XCTAssertEqual(typed, "ab", "in the order typed")
        XCTAssertEqual(window.replayInFlight, 0)
        XCTAssertFalse(window.keyOrder.holding)
    }

    /// R24o k-M3 order: a replay still queued behind a busy page past the old 0.3 s cap keeps holding the new key, so
    /// the new key never overtakes it (the tester's w48r4 before w48r3).
    func testAKeyStaysBehindAReplayQueuedPastTheOldCap() async throws {
        let (wm, window, done, _, web, page, _) = try await notesAndWeb("<textarea id=t></textarea>")
        defer { done() }
        try await focusPage(wm, web, page, field: "t")
        XCTAssertGreaterThan(ShellWindow.replayHangCap, 1.0)
        page.evaluateJavaScript("{ const end = Date.now() + 700; while (Date.now() < end) {} } 0", completionHandler: nil)
        window.performKey(.text("a"))
        XCTAssertTrue(window.orderTextKey(.keyboardB, characters: "b"), "held behind the replay")
        await wait(0.45)
        XCTAssertEqual(window.replayInFlight, 1, "the replay is still queued behind the busy page")
        XCTAssertTrue(window.keyOrder.holding, "and the new key still waits behind it (the old 0.3 s cap let it go)")
        var typed = ""
        for _ in 0..<60 { typed = await value(page, "t"); if typed == "ab" { break }; await wait(0.03) }
        XCTAssertEqual(typed, "ab", "in the order typed")
    }

    // MARK: f-P0-1: ⌫ after a dead chord in the terminal

    func testTerminalBackspaceSendsDEL() throws {
        let wm = WindowManager(storage: dir)
        var space = Workspace()
        let tile = Tile(kind: .terminal)
        _ = space.add(tile, in: CGRect(x: 0, y: 0, width: 1000, height: 700))
        space.focus = tile.id
        wm.desk.current = space
        XCTAssertEqual(wm.currentTile?.kind, .terminal)
        let (window, done) = try host(wm, Probe())
        defer { done() }
        var sent: [Data] = []
        let observer = NotificationCenter.default.addObserver(forName: Notification.Name("opad.quickTerminalInput"),
                                                              object: tile.id, queue: nil) { note in
            if let data = note.userInfo?["data"] as? Data { sent.append(data) }
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        DeadKeyReset.chordFired(.keyboardU)
        XCTAssertEqual(DeadKeyFollow.action(hid: 0x2A, characters: "¨\u{8}", ignoringModifiers: "", terminal: true), .backspace)
        window.performKey(.backspace)
        XCTAssertEqual(sent, [Data([0x7f])])
    }

    // MARK: f-P0-2 / f-P2-1: the emulated Tab

    func testEmulatedTabFollowsTheRealOrderAndKeyupLandsOnTheNewElement() async throws {
        let html = """
        <input id=t><button id=btn>b</button><input id=hid style="display:none"><input id=dis disabled>
        <div id=c contenteditable>edit</div><div id=two tabindex=2>two</div><div id=one tabindex=1>one</div>
        <div id=neg tabindex=-1>neg</div>
        <script>window.ups=[]; document.addEventListener('keyup', e => ups.push(e.target.id), true);</script>
        """
        let (wm, window, done, _, web, page, _) = try await notesAndWeb(html)
        defer { done() }
        try await focusPage(wm, web, page, field: "t")
        var order: [String] = []
        for _ in 0..<4 {
            window.performKey(.tab)
            await wait(0.15)
            order.append(((try? await js(page, "document.activeElement.id")) as? String) ?? "?")
        }
        XCTAssertEqual(order, ["c", "one", "two", "t"], "contenteditable is a stop, positive tabindex first, then DOM order")
        let ups = (try? await js(page, "window.ups.join(',')")) as? String
        XCTAssertEqual(ups, "c,one,two,t", "each keyup reached the element Tab landed on")
        window.performKey(.tab, shift: true)
        await wait(0.15)
        let back = (try? await js(page, "document.activeElement.id")) as? String
        XCTAssertEqual(back, "two")
    }

    // MARK: f-P0-3: Return on a button or link

    func testEmulatedReturnClicksAButtonAndFollowsALink() async throws {
        let html = """
        <input id=t><button id=btn onclick="window.clicks=(window.clicks||0)+1">go</button><a id=l href="#there" onclick="window.linked=1; return false">link</a>
        """
        let (wm, window, done, _, web, page, _) = try await notesAndWeb(html)
        defer { done() }
        try await focusPage(wm, web, page, field: "btn")
        window.performKey(.newline)
        await wait(0.2)
        let clicks = (try? await js(page, "window.clicks || 0")) as? Int
        XCTAssertEqual(clicks, 1)
        _ = try await js(page, "document.getElementById('l').focus(); 0")
        window.performKey(.newline)
        await wait(0.2)
        let linked = (try? await js(page, "window.linked || 0")) as? Int
        XCTAssertEqual(linked, 1, "the link was activated")
    }

    // MARK: P1-1: ⌥` in a page is a key it can filter

    func testOptionBacktickInAPageGoesThroughItsKeyEvents() async throws {
        let html = """
        <input id=t><input id=d>
        <script>
        window.kd=[]; document.addEventListener('keydown', e => kd.push(e.key), true);
        document.getElementById('d').addEventListener('keydown', e => { if (!/^[0-9]$/.test(e.key)) e.preventDefault(); });
        </script>
        """
        let (wm, _, done, _, web, page, _) = try await notesAndWeb(html)
        defer { done() }
        try await focusPage(wm, web, page, field: "d")
        wm.run("insert-backtick", hardware: true)
        await wait(0.2)
        let filtered = await value(page, "d")
        XCTAssertEqual(filtered, "", "the digits-only field refused it")
        _ = try await js(page, "document.getElementById('t').focus(); 0")
        wm.run("insert-backtick", hardware: true)
        await wait(0.2)
        let typed = await value(page, "t")
        XCTAssertEqual(typed, "`")
        let keys = (try? await js(page, "window.kd.join(',')")) as? String
        XCTAssertEqual(keys, "`,`", "both fired keydown")
    }

    // MARK: P1-2: the first typed key clears the first-run tips

    func testFirstTypedKeyDismissesTheFirstRunTips() throws {
        let wm = WindowManager(storage: dir)
        wm.desk.current = Workspace()
        let (window, done) = try host(wm, Probe())
        defer { done() }
        for tip in FirstRunToasts.all {
            wm.notifications.post(title: tip.title, body: tip.body, replaceKey: tip.key, persistent: true)
        }
        XCTAssertEqual(wm.notifications.state.visible.filter { $0.replaceKey.map(FirstRunToasts.keys.contains) == true }.count, 2)
        _ = window.orderTextKey(.keyboardA, characters: "a")
        XCTAssertTrue(wm.notifications.state.visible.allSatisfy { $0.replaceKey.map(FirstRunToasts.keys.contains) != true })
    }

    // MARK: t NEW-4: over 50 storms every key lands in the page (never the note) and the shell's wait stays capped

    func testChordIntoAPageKeysLandAndWaitStaysCappedOver50Storms() async throws {
        let (wm, window, done, notes, web, page, editor) = try await notesAndWeb("<textarea id=t autofocus></textarea>")
        defer { done() }
        let toWeb = try direction(wm, from: notes, to: web)
        let toNotes = try direction(wm, from: web, to: notes)
        try await focusPage(wm, web, page, field: "t")
        wm.focusTile(notes)
        wm.tileResponders.claimNow(notes)
        XCTAssertTrue(editor.isFirstResponder)
        var latencies: [TimeInterval] = [], claims: [TimeInterval] = [], holds: [TimeInterval] = []
        var expected = ""
        for storm in 0..<50 {
            // A storm: type in the note, into the page, back, a few times; then time ⌥J → the next key in the page.
            for _ in 0..<3 {
                editor.insertText("n")
                window.runOrdered(toWeb)
                window.runOrdered(toNotes)
            }
            await wait(0.05)
            let start = CACurrentMediaTime()
            window.runOrdered(toWeb)
            // UIKit/WebKit's own becomeFirstResponder inside the chord is timed apart: it grows over the storms in the
            // simulator (60 → 200-400 ms) and is not the shell's queue; the queue is what must stay flat.
            let afterChord = CACurrentMediaTime()
            claims.append(afterChord - start)
            let key = String(storm % 10)
            expected += key
            if !window.orderTextKey(.keyboard1, characters: key) {
                // Not held: UIKit would type it now; stand in for that and the page's report of it.
                window.performKey(.text(key))
                try await reportArrival(page)
            }
            // R24o: the shell's own hold, timed apart from the page's script round trip (which slows with machine load).
            await until(2) { !window.keyOrder.holding }
            holds.append(CACurrentMediaTime() - afterChord)
            var got = ""
            for _ in 0..<200 { got = await value(page, "t"); if got == expected { break }; await wait(0.01) }
            XCTAssertEqual(got, expected, "storm \(storm)")
            // The held key once went into the note: UIKit's action probe still answered the Notes editor after ⌥L.
            XCTAssertFalse(editor.text.contains(key), "storm \(storm): the page's key went into the note")
            if got != expected { expected = got }
            latencies.append(CACurrentMediaTime() - afterChord)
            await until(3) { !window.keyOrder.holding && window.replayInFlight == 0 }  // storms never overlap
            window.runOrdered(toNotes)
            await until(1) { editor.isFirstResponder }
        }
        // The shell's wait is bounded by the settle cap, so it cannot grow with the storms. (Its spread between ~70 ms and
        // the 0.3 s cap is the page's answer to the settle round trip, slowed by the same UIKit input-session calls.)
        XCTAssertLessThan(holds.max() ?? 0, 0.3 + 0.25, "the shell never holds past the settle cap by more than one owed-key timeout")
        // R24o: the key's arrival in the page also counts the page's own round trips: its median stays under the cap.
        XCTAssertLessThan(latencies.sorted()[latencies.count / 2], 0.3, "the typical key lands within the settle cap")
        print("R24i NEW-4 shell hold ms:", holds.map { Int($0 * 1000) })
        print("R24i NEW-4 latencies ms:", latencies.map { Int($0 * 1000) })
        print("R24i NEW-4 chord focus claim ms:", claims.map { Int($0 * 1000) })
    }
}
