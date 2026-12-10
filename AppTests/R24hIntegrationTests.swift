import XCTest
import SwiftUI
import UIKit
import WebKit
@testable import OPad

/// R24h through the real shell window, Notes editors and web tiles: a no-op Backspace never switches the ⌥W barrier
/// off, held text waits for the reopened note, the key after a dead chord is performed plainly (in a page through its
/// own key events), a web tile takes the keyboard inside the focus chord's press, and the chrome fields trap Tab.
@MainActor final class R24hIntegrationTests: XCTestCase {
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
        while !check() && Date() < end { await wait(0.05) }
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
        window.rootViewController = UIHostingController(rootView: Host(wm: wm, probe: probe))
        window.makeKeyAndVisible()
        return (window, { window.isHidden = true; previous?.makeKey() })
    }

    private func js(_ web: WKWebView, _ script: String) async throws -> Any? {
        try await web.evaluateJavaScript(script)
    }

    // MARK: P0-1: a no-op Backspace never turns the barrier off

    /// ⌫ in an empty note (no edit), then type, then ⌥W→⌥O before the keys landed: every key is written.
    func testNoOpBackspaceThenTypeThenCloseReopenKeepsAllText() async throws {
        let wm = WindowManager(storage: dir)
        wm.desk.current = Workspace()
        _ = try NotesStore.save(id: "noop", content: "", in: wm.documents)
        let first = try XCTUnwrap(wm.open(.notes, "noop"))
        let probe = Probe()
        let (window, done) = try host(wm, probe)
        defer { done() }
        probe.tiles = wm.desk.current.root?.tiles ?? []
        await wait(0.5)
        let editor = try XCTUnwrap(views(NotesEditorView.self, in: window).first)
        XCTAssertTrue(editor.isFirstResponder)
        XCTAssertEqual(editor.selectedRange, NSRange(location: 0, length: 0))

        XCTAssertFalse(window.orderTextKey(.keyboardDeleteOrBackspace, characters: "\u{8}"))
        XCTAssertEqual(window.keyOrder.pending, 0, "a Backspace with nothing before the caret is owed nothing")
        await wait(0.4) // long past the timeout: the old bug's stale `oldest` made `settled` true from here on

        for c in ["o", "n", "e"] { XCTAssertFalse(window.orderTextKey(.keyboardA, characters: c)) }
        XCTAssertEqual(window.keyOrder.pending, 3)
        window.runOrdered("close")
        window.runOrdered("notes")
        XCTAssertTrue(window.keyOrder.holding, "⌥W waits for the three keys")
        XCTAssertTrue(window.orderTextKey(.keyboardT, characters: "t"), "and the key after ⌥O waits behind it")
        for c in ["o", "n", "e"] { editor.insertText(c) }
        await wait(0.1)
        let note = NotesStore.sanitizedID("noop")
        XCTAssertEqual(NotesStore.load(id: note, in: wm.documents), "one", "⌥W wrote every key")

        // The reopened note mounts; the held "t" waited for it and lands there.
        let second = try XCTUnwrap(wm.currentTile)
        XCTAssertNotEqual(second.id, first)
        XCTAssertTrue(window.keyOrder.holding, "the held key waits for the new tile")
        probe.tiles = [second]
        await until { views(NotesEditorView.self, in: window).first { $0.text.hasSuffix("t") } != nil }
        let new = try XCTUnwrap(views(NotesEditorView.self, in: window).first)
        XCTAssertEqual(new.text, "onet")
        XCTAssertFalse(window.keyOrder.holding)
    }

    // MARK: P0-2: held text waits for the tile a chord focused

    /// ⌥O at once (nothing owed): the new note isn't mounted, so the keys typed right after wait for it instead of
    /// going to whatever still holds the keyboard.
    func testKeysAfterAFocusChordWaitForTheNewTileThenLandThere() async throws {
        let wm = WindowManager(storage: dir)
        wm.desk.current = Workspace()
        let probe = Probe()
        let (window, done) = try host(wm, probe)
        defer { done() }
        let decoy = UITextView(frame: CGRect(x: 0, y: 0, width: 100, height: 40))
        window.addSubview(decoy)
        XCTAssertTrue(decoy.becomeFirstResponder(), "stands in for the terminal still holding the keys")

        window.runOrdered("notes")
        let tile = try XCTUnwrap(wm.currentTile)
        XCTAssertEqual(tile.kind, .notes)
        XCTAssertTrue(window.keyOrder.holding, "the unmounted note holds what comes next")
        for c in ["a", "b"] { XCTAssertTrue(window.orderTextKey(.keyboardA, characters: c)) }
        await wait(0.1)
        XCTAssertEqual(decoy.text, "", "nothing went to the old responder")

        probe.tiles = [tile]
        await until { views(NotesEditorView.self, in: window).first?.text == "ab" }
        XCTAssertEqual(views(NotesEditorView.self, in: window).first?.text, "ab")
        XCTAssertEqual(decoy.text, "")
        decoy.removeFromSuperview()
    }

    // MARK: P0-6/7: web tiles take the keyboard inside the press

    private func notesAndWeb(_ html: String) async throws -> (WindowManager, ShellWindow, () -> Void, notes: UUID, web: UUID, TileWebView, NotesEditorView) {
        let wm = WindowManager(storage: dir)
        wm.desk.current = Workspace()
        _ = try NotesStore.save(id: "w", content: "", in: wm.documents)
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

    /// The direction chord that moves focus from `from` to `to` in the workspace's own layout.
    private func direction(_ wm: WindowManager, from: UUID, to: UUID) throws -> String {
        for dir in ["left", "right", "up", "down"] {
            wm.focusTile(from)
            wm.run(dir)
            if wm.currentTile?.id == to { wm.focusTile(from); return dir }
        }
        throw XCTSkip("no direction from one tile to the other")
    }

    func testFocusChordsIntoAWebTileHandTheKeyboardOverSynchronously() async throws {
        let (wm, window, done, notes, web, page, editor) = try await notesAndWeb("<textarea id=t autofocus></textarea>")
        defer { done() }
        XCTAssertNotNil(wm.tileResponders.entries[web], "the web tile registers a claim")
        wm.focusTile(notes)
        wm.tileResponders.claimNow(notes)
        XCTAssertTrue(editor.isFirstResponder)
        let toWeb = try direction(wm, from: notes, to: web)
        let toNotes = try direction(wm, from: web, to: notes)
        wm.focusTile(notes)
        wm.tileResponders.claimNow(notes)
        // Fast cycles, no runloop turn between them: each chord moves first responder before it returns.
        for _ in 0..<6 {
            window.runOrdered(toWeb)
            XCTAssertEqual(wm.currentTile?.id, web)
            XCTAssertTrue(page.holdsFirstResponder, "the page owns the keys inside the ⌥J press")
            window.runOrdered(toNotes)
            XCTAssertTrue(editor.isFirstResponder)
        }
        window.runOrdered(toWeb)
        await wait(1.0)
        XCTAssertTrue(page.holdsFirstResponder, "someone still owns the keyboard after SwiftUI caught up")
        XCTAssertFalse(editor.isFirstResponder)
        _ = window
    }

    /// R24h: after fast cycles WebKit restores the page's focused field a beat after first responder; a key UIKit hands
    /// over before then fires keydown and inserts nothing. Keys after a chord into a page wait for a script round trip
    /// and then go in through the page's own key events.
    func testKeysAfterAChordIntoAPageWaitForThePageThenLandInItsField() async throws {
        let (wm, window, done, notes, web, page, editor) = try await notesAndWeb("<textarea id=t autofocus></textarea>")
        defer { done() }
        let toWeb = try direction(wm, from: notes, to: web)
        let toNotes = try direction(wm, from: web, to: notes)
        wm.focusTile(notes)
        wm.tileResponders.claimNow(notes)
        XCTAssertTrue(editor.isFirstResponder)
        for _ in 0..<4 { window.runOrdered(toWeb); window.runOrdered(toNotes) }
        window.runOrdered(toWeb)
        XCTAssertTrue(page.holdsFirstResponder)
        XCTAssertTrue(window.keyOrder.holding, "keys wait for the page to catch up")
        for c in ["1", "2", "3"] { XCTAssertTrue(window.orderTextKey(.keyboard1, characters: c)) }
        var value = ""
        for _ in 0..<60 {
            value = (try? await js(page, "document.getElementById('t').value")) as? String ?? ""
            if value == "123" { break }
            await wait(0.05)
        }
        XCTAssertEqual(value, "123", "every held key lands in the page's field, in order")
        XCTAssertFalse(window.keyOrder.holding)
        XCTAssertEqual(editor.text, "", "nothing went to the note")
    }

    func testWebClaimGoesBackToFindWhenItWasTheLastField() async throws {
        let (wm, window, done, notes, web, page, editor) = try await notesAndWeb("<textarea id=t></textarea>")
        defer { done() }
        let toWeb = try direction(wm, from: notes, to: web)
        let toNotes = try direction(wm, from: web, to: notes)
        wm.focusTile(web)
        wm.run("web-find")
        let surfaces = try XCTUnwrap(wm.webSurfaces.object(forKey: web as NSUUID))
        await until { surfaces.findField?.isFirstResponder == true }
        let find = try XCTUnwrap(surfaces.findField)
        XCTAssertTrue(find.isFirstResponder)
        XCTAssertEqual(surfaces.keyboardTarget, .find)

        window.runOrdered(toNotes)
        XCTAssertTrue(editor.isFirstResponder)
        window.runOrdered(toWeb)
        XCTAssertTrue(surfaces.findField?.isFirstResponder == true, "Find, not the page, takes the keys back at once")
        XCTAssertFalse(page.holdsFirstResponder)
    }

    // MARK: P0-3/4: the key after a dead chord in a page goes through the page's own events

    func testDeadKeyFollowInAPageFiresKeydownAndRespectsTheFilter() async throws {
        let html = """
        <form id=f onsubmit="window.sub=(window.sub||0)+1; return false"><input id=a></form>
        <input id=d><textarea id=t></textarea>
        <script>
        window.kd=[];
        document.addEventListener('keydown', e => kd.push(e.key), true);
        document.getElementById('d').addEventListener('keydown', e => { if (!/^[0-9]$/.test(e.key)) e.preventDefault(); });
        </script>
        """
        let (wm, window, done, _, web, page, _) = try await notesAndWeb(html)
        defer { done() }
        wm.focusTile(web)
        wm.tileResponders.claimNow(web)
        XCTAssertTrue(page.holdsFirstResponder)

        _ = try await js(page, "document.getElementById('d').focus()")
        DeadKeyReset.chordFired(.keyboardU)
        guard case .text(let o) = DeadKeyFollow.action(hid: 0x12, characters: "ö", ignoringModifiers: "o") else { return XCTFail() }
        window.performKey(.text(o))
        window.performKey(.text("3"))
        await wait(0.2)
        let v1 = try await js(page, "document.getElementById('d').value") as? String

        XCTAssertEqual(v1, "3", "the digits-only filter still blocks o")

        _ = try await js(page, "document.getElementById('a').focus()")
        for c in ["a", "b", "c"] { window.performKey(.text(c)) }
        window.performKey(.backspace)
        window.performKey(.newline)
        await wait(0.3)
        let v2 = try await js(page, "document.getElementById('a').value") as? String

        XCTAssertEqual(v2, "ab", "Backspace deletes, no ¨")
        let v3 = try await js(page, "window.sub") as? Int

        XCTAssertEqual(v3, 1, "Return submits the form")

        _ = try await js(page, "document.activeElement.blur(); window.kd = []")
        window.performKey(.text("k"))
        await wait(0.2)
        let v4 = try await js(page, "window.kd.join(',')") as? String

        XCTAssertEqual(v4, "k", "a focused body still gets the keydown")

        _ = try await js(page, "document.getElementById('t').focus()")
        window.performKey(.text("x")); window.performKey(.newline); window.performKey(.text("y"))
        await wait(0.2)
        let v5 = try await js(page, "document.getElementById('t').value") as? String

        XCTAssertEqual(v5, "x\ny")
    }

    // MARK: P0-3: Return / Tab / Backspace after a dead chord in Notes and a chrome field

    func testDeadKeyFollowReturnTabBackspaceInNotes() async throws {
        let wm = WindowManager(storage: dir)
        wm.desk.current = Workspace()
        _ = try NotesStore.save(id: "dk", content: "", in: wm.documents)
        _ = try XCTUnwrap(wm.open(.notes, "dk"))
        let probe = Probe()
        let (window, done) = try host(wm, probe)
        defer { done() }
        probe.tiles = wm.desk.current.root?.tiles ?? []
        await wait(0.5)
        let editor = try XCTUnwrap(views(NotesEditorView.self, in: window).first)
        XCTAssertTrue(editor.isFirstResponder)
        editor.insertText("abo")
        for (characters, hid) in [("¨\r", 0x28), ("ˆ\t", 0x2B), ("¨\u{8}", 0x2A)] {
            DeadKeyReset.chordFired(.keyboardU)
            let follow = DeadKeyFollow.action(hid: hid, characters: characters, ignoringModifiers: "")
            switch follow {
            case .newline: window.performKey(.newline)
            case .tab: window.performKey(.tab)
            case .backspace: window.performKey(.backspace)
            default: XCTFail("\(characters.debugDescription) → \(follow)")
            }
        }
        XCTAssertEqual(editor.text, "abo\n", "newline, tab, then Backspace took the tab; the o kept no accent")
    }

    /// A chrome field (no Notes tile holding the keys): Return submits through its delegate, Tab stays put.
    func testDeadKeyFollowReturnAndTabInAChromeField() throws {
        final class Delegate: NSObject, UITextFieldDelegate {
            var returns = 0
            func textFieldShouldReturn(_ textField: UITextField) -> Bool { returns += 1; return false }
        }
        let wm = WindowManager(storage: dir)
        wm.desk.current = Workspace()
        let (window, done) = try host(wm, Probe())
        defer { done() }
        let field = HardwareQuietTextField(frame: CGRect(x: 0, y: 0, width: 200, height: 30))
        let delegate = Delegate()
        field.delegate = delegate
        window.addSubview(field)
        defer { field.removeFromSuperview() }
        XCTAssertTrue(field.becomeFirstResponder())
        field.insertText("ab")
        window.performKey(.tab)
        window.performKey(.newline)
        window.performKey(.backspace)
        XCTAssertEqual(field.text, "a")
        XCTAssertEqual(delegate.returns, 1)
        XCTAssertTrue(field.isFirstResponder, "Tab never moved the keyboard")
    }

    // MARK: P0-8: Tab trap in the chrome fields

    func testChromeFieldsTrapTabAndShiftTab() {
        let field = HardwareQuietTextField()
        let tabs = (field.keyCommands ?? []).filter { $0.input == "\t" }
        XCTAssertEqual(Set(tabs.map(\.modifierFlags.rawValue)), [0, UIKeyModifierFlags.shift.rawValue])
        XCTAssertTrue(tabs.allSatisfy(\.wantsPriorityOverSystemBehavior), "ahead of UIKit's focus navigation")
    }

    // MARK: P1-2: a marked accent at a line start survives the editor's highlighting

    func testMarkedAccentIsNotCommittedByHighlighting() async throws {
        let wm = WindowManager(storage: dir)
        wm.desk.current = Workspace()
        _ = try NotesStore.save(id: "mk", content: "", in: wm.documents)
        _ = try XCTUnwrap(wm.open(.notes, "mk"))
        let probe = Probe()
        let (window, done) = try host(wm, probe)
        defer { done() }
        probe.tiles = wm.desk.current.root?.tiles ?? []
        await wait(0.5)
        let editor = try XCTUnwrap(views(NotesEditorView.self, in: window).first)
        editor.setMarkedText("´", selectedRange: NSRange(location: 1, length: 0))
        editor.delegate?.textViewDidChange?(editor)
        XCTAssertNotNil(editor.markedTextRange, "the accent is still being composed")
        editor.insertText("é")
        XCTAssertEqual(editor.text, "é", "never ´é")
    }
}
