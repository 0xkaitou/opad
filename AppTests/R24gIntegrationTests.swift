import XCTest
import SwiftUI
import UIKit
@testable import OPad

/// R24g through the real shell window and Notes editors: ⌥W waits for the keys still in UIKit's queue and freezes the
/// closing editor, a sealed tile's late onDisappear never writes behind the new tile, a focus chord hands the keys over
/// inside the same press, the key after an ⌥ dead-key chord is typed plain, and the Menu's Return keeps its saver up.
@MainActor final class R24gIntegrationTests: XCTestCase {
    private var dir: URL!

    override func setUp() {
        super.setUp()
        dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    }

    override func tearDown() {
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
                    NotesTile(wm: wm, tile: tile, focused: wm.currentTile?.id == tile.id).frame(height: 300)
                }
            }
        }
    }

    private func wait(_ seconds: TimeInterval) async { try? await Task.sleep(for: .milliseconds(Int(seconds * 1000))) }

    /// ⌥K/⌥J ("up"/"down") when the two tiles are stacked, else ⌥H/⌥L: the pair that moves between them from the second.
    private func pair(_ wm: WindowManager) -> (String, String) {
        let start = wm.currentTile?.id
        wm.run("up")
        let stacked = wm.currentTile?.id != start
        wm.desk.current.focus = start
        return stacked ? ("up", "down") : ("left", "right")
    }

    private func editors(in view: UIView) -> [NotesEditorView] {
        if let e = view as? NotesEditorView { return [e] }
        return view.subviews.flatMap { editors(in: $0) }
    }

    /// A ShellWindow hosting the given Notes tiles, key and visible.
    private func host(_ wm: WindowManager, _ probe: Probe) throws -> (ShellWindow, () -> Void) {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = ShellWindow(windowScene: scene)
        window.manager = wm
        window.rootViewController = UIHostingController(rootView: Host(wm: wm, probe: probe))
        window.makeKeyAndVisible()
        return (window, { window.isHidden = true; previous?.makeKey() })
    }

    // MARK: n-NEW-P0-1: ⌥W waits for the queued keys, freezes the editor, and a sealed tile never writes again

    /// Type, ⌥W while the keys are still owed, ⌥O at once: the close waits for the keys, writes them, freezes the old
    /// editor; the new tile loads them; the old tile's onDisappear after the new tile's own save overwrites nothing.
    func testCloseWaitsForOwedKeysThenSealedTileNeverOverwritesTheNewOne() async throws {
        let wm = WindowManager(storage: dir)
        wm.desk.current = Workspace()
        _ = try NotesStore.save(id: "ideas", content: "# Ideas\n", in: wm.documents)
        let probe = Probe()
        let (window, done) = try host(wm, probe)
        defer { done() }

        wm.run("notes")
        let first = try XCTUnwrap(wm.currentTile)
        probe.tiles = [first]
        await wait(0.5)
        let old = try XCTUnwrap(editors(in: window).first)
        XCTAssertTrue(old.isFirstResponder, "the new Notes tile holds the keys")
        let note = NotesStore.sanitizedID(try XCTUnwrap(first.address))
        let before = NotesStore.load(id: note, in: wm.documents)

        // Three keys handed to UIKit (counted), then ⌥W and ⌥O at 0 ms, before any of them landed.
        for c in ["x", "-", "a"] { XCTAssertFalse(window.orderTextKey(.keyboardA, characters: c), "keys go on to UIKit") }
        window.runOrdered("close")
        window.runOrdered("notes")
        XCTAssertTrue(window.keyOrder.holding, "both chords wait for the keys")
        XCTAssertEqual(wm.currentTile?.id, first.id, "nothing closed yet")
        XCTAssertTrue(window.orderTextKey(.keyboardB, characters: "b"), "a key after a waiting chord is held too")

        // UIKit delivers the queued keys; the editor's didChange releases the chords in order.
        for c in ["x", "-", "a"] { old.insertText(c) }
        await wait(0.2)
        // R24h P0-2: the "b" typed after ⌥O waits for the reopened note instead of going to the old responder.
        XCTAssertTrue(window.keyOrder.holding, "the b waits for the new tile")
        let written = NotesStore.load(id: note, in: wm.documents)
        XCTAssertTrue(written.hasSuffix("x-a"), "⌥W wrote every key typed before it: \(written.debugDescription)")
        XCTAssertTrue(wm.notesBuffers.isClosed(first.id))
        XCTAssertFalse(old.isEditable, "the closing editor is frozen")
        XCTAssertFalse(old.isFirstResponder)

        let second = try XCTUnwrap(wm.currentTile)
        XCTAssertNotEqual(second.id, first.id, "⌥O ran after ⌥W")
        XCTAssertEqual(NotesStore.sanitizedID(try XCTUnwrap(second.address)), note, "the new tile opens the same note")
        probe.tiles = [first, second] // the old view lingers while the new one loads
        await wait(0.5)
        let new = try XCTUnwrap(editors(in: window).first { $0 !== old })
        XCTAssertEqual(new.text, written + "b", "the new tile loaded every key, then took the held b")
        XCTAssertFalse(window.keyOrder.holding)
        XCTAssertTrue(new.text.hasPrefix(before))

        // The new tile types and saves; then a late key reaches the frozen old editor and its onDisappear runs.
        new.insertText("-b")
        await wait(0.2)
        wm.flushNotes(second.id)
        let saved = NotesStore.load(id: note, in: wm.documents)
        XCTAssertTrue(saved.hasSuffix("x-ab-b"), saved.debugDescription)
        old.insertText("LATE")
        probe.tiles = [second] // old tile's onDisappear → flushSave
        await wait(0.4)
        XCTAssertEqual(NotesStore.load(id: note, in: wm.documents), saved, "0 overwrites: the sealed tile wrote nothing")
        XCTAssertNil(wm.notesBuffers.dirty[first.id], "and queued nothing")
        XCTAssertEqual(NotesStore.load(id: note, in: wm.documents).components(separatedBy: "x-a").count - 1, 1, "0 lost or doubled chars")
    }

    /// The old tile's onDisappear lands after the new tile's autosave, five times over: the note keeps the new text.
    func testSealedTileFlushNeverWritesBehindTheNewTile() throws {
        let wm = WindowManager(storage: dir)
        wm.desk.current = Workspace()
        _ = try NotesStore.save(id: "ideas", content: "# Ideas\n", in: wm.documents)
        for trial in 0..<5 {
            wm.run("notes")
            let first = try XCTUnwrap(wm.currentTile)
            let note = NotesStore.sanitizedID(try XCTUnwrap(first.address))
            let a = NotesStore.load(id: note, in: wm.documents) + "T\(trial)-a"
            wm.notesBuffers.attach(first.id) { a }
            wm.notesBuffers.edited(first.id, noteID: note, content: a) // the editor's onLiveEdit
            var frozen = false
            wm.tileResponders.register(first.id, claim: { true }, freeze: { frozen = true })
            wm.run("close", hardware: true)
            XCTAssertTrue(frozen, "trial \(trial): ⌥W froze the editor")
            XCTAssertEqual(NotesStore.load(id: note, in: wm.documents), a)
            wm.run("notes")
            let second = try XCTUnwrap(wm.currentTile)
            let b = a + "-b"
            _ = try NotesStore.save(id: note, content: b, in: wm.documents)
            wm.notesBuffers.saved(second.id)
            // The sealed tile's late flushSave: it only clears what it had (NotesTile.flushSave's isClosed branch).
            wm.notesBuffers.edited(first.id, noteID: note, content: a + "LATE")
            XCTAssertTrue(wm.notesBuffers.isClosed(first.id))
            XCTAssertNil(wm.notesBuffers.dirty[first.id], "trial \(trial): a sealed tile queues nothing")
            wm.flushNotes()
            XCTAssertEqual(NotesStore.load(id: note, in: wm.documents), b, "trial \(trial): no overwrite")
            wm.notesBuffers.detach(first.id)
            wm.run("close")
        }
    }

    // MARK: f-N4: the focus chord hands the keys over synchronously

    func testHardwareFocusChordClaimsTheNewTileInsideThePress() throws {
        let wm = WindowManager(storage: dir)
        wm.desk.current = Workspace()
        let top = try XCTUnwrap(wm.open(.terminal))
        let bottom = try XCTUnwrap(wm.open(.terminal))
        var claims: [UUID] = []
        wm.tileResponders.register(top) { claims.append(top); return true }
        wm.tileResponders.register(bottom) { claims.append(bottom); return true }
        wm.desk.current.focus = bottom
        let (up, down) = pair(wm)
        for _ in 0..<15 {
            wm.run(up, hardware: true)
            wm.run(down, hardware: true)
        }
        // Each chord that moved focus claimed its tile right away, in order, without waiting for SwiftUI.
        let moves = claims.count
        XCTAssertEqual(moves, 30, "15 × ⌥K/⌥J, each one claimed")
        XCTAssertEqual(claims.last, wm.currentTile?.id)
        for (i, id) in claims.enumerated() where i > 0 { XCTAssertNotEqual(id, claims[i - 1], "every claim is a focus change") }
        claims.removeAll()
        wm.run(up)
        XCTAssertTrue(claims.isEmpty, "a pointer or palette run leaves it to SwiftUI")
        wm.run(down, hardware: true)
        wm.run(down, hardware: true) // no change: no claim
        XCTAssertEqual(claims.count, 1)
    }

    /// Two real Notes editors, ⌥K/⌥J fifteen times at 0 ms with a key after each: every key lands in the tile the chord
    /// picked, at once.
    func testRapidNotesFocusChordsMoveFirstResponderAtOnce() async throws {
        let wm = WindowManager(storage: dir)
        wm.desk.current = Workspace()
        _ = try NotesStore.save(id: "one", content: "one\n", in: wm.documents)
        _ = try NotesStore.save(id: "two", content: "two\n", in: wm.documents)
        let a = try XCTUnwrap(wm.open(.notes, "one"))
        let b = try XCTUnwrap(wm.open(.notes, "two"))
        let probe = Probe()
        let (window, done) = try host(wm, probe)
        defer { done() }
        probe.tiles = wm.desk.current.root?.tiles.filter { [a, b].contains($0.id) } ?? []
        await wait(0.5)
        let views = editors(in: window)
        XCTAssertEqual(views.count, 2)
        let ea = try XCTUnwrap(views.first { $0.text.hasPrefix("one") }), eb = try XCTUnwrap(views.first { $0.text.hasPrefix("two") })
        XCTAssertTrue(eb.isFirstResponder)
        let (up, down) = pair(wm)
        for n in 0..<15 {
            wm.run(up, hardware: true)
            XCTAssertEqual(wm.currentTile?.id, a)
            XCTAssertTrue(ea.isFirstResponder, "storm \(n): ⌥K moved the keys at once")
            ea.insertText("k")
            wm.run(down, hardware: true)
            XCTAssertTrue(eb.isFirstResponder, "storm \(n): ⌥J moved the keys at once")
            eb.insertText("j")
        }
        XCTAssertEqual(ea.text.filter { $0 == "k" }.count, 15)
        XCTAssertEqual(eb.text.filter { $0 == "j" }.count, 15)
        XCTAssertFalse(ea.text.contains("j"))
        XCTAssertFalse(eb.text.contains("k"))
    }

    // MARK: f-N1: ⌥I / ⌥U dead keys

    func testDeadKeyChordArmsOnceAndDisarms() {
        for usage in [UIKeyboardHIDUsage.keyboardI, .keyboardU, .keyboardE, .keyboardN, .keyboardGraveAccentAndTilde] {
            DeadKeyReset.chordFired(usage)
            XCTAssertTrue(DeadKeyReset.armed, "\(usage.rawValue) arms")
            // The next press disarms whatever it is; Return is passed through to UIKit.
            XCTAssertNil(DeadKeyReset.takeNextPlain(.keyboardReturnOrEnter, characters: "\r", ignoring: "\r"))
            XCTAssertFalse(DeadKeyReset.armed)
        }
        DeadKeyReset.chordFired(.keyboardK)
        XCTAssertFalse(DeadKeyReset.armed, "⌥K is no dead key")
        XCTAssertNil(DeadKeyReset.takeNextPlain(.keyboardF, characters: "f", ignoring: "f"), "nothing armed: UIKit types it")
    }

    /// ⌥I then f/o and ⌥U then f/o, as UIKit hands them over after the dead key: typed plain into the field with the keys.
    func testOptIAndOptUThenLetterTypePlain() async throws {
        let cases: [(UIKeyboardHIDUsage, UIKeyboardHIDUsage, String, String, String)] = [
            (.keyboardI, .keyboardF, "ˆf", "f", "f"),
            (.keyboardI, .keyboardO, "ô", "o", "o"),
            (.keyboardU, .keyboardF, "¨f", "f", "f"),
            (.keyboardU, .keyboardO, "ö", "o", "o"),
        ]
        let wm = WindowManager(storage: dir)
        wm.desk.current = Workspace()
        _ = try NotesStore.save(id: "dk", content: "", in: wm.documents)
        let tile = try XCTUnwrap(wm.open(.notes, "dk"))
        let probe = Probe()
        let (window, done) = try host(wm, probe)
        defer { done() }
        probe.tiles = wm.desk.current.root?.tiles.filter { $0.id == tile } ?? []
        await wait(0.5)
        let editor = try XCTUnwrap(editors(in: window).first)
        XCTAssertTrue(editor.isFirstResponder)
        for (chord, key, composed, ignoring, expected) in cases {
            DeadKeyReset.chordFired(chord)
            let text = try XCTUnwrap(DeadKeyReset.takeNextPlain(key, characters: composed, ignoring: ignoring))
            XCTAssertEqual(text, expected)
            window.typeIntoFocus(text)
        }
        XCTAssertEqual(editor.text, "fofo", "no accent leaked into the note")
    }

    // MARK: t-N1: the Menu's Return keeps the saver it started

    func testMenuReturnStartsSaverThatItsOwnKeyCannotWake() throws {
        let wm = WindowManager(storage: dir)
        wm.desk.current = Workspace()
        wm.run("start-screensaver", hardware: true)
        XCTAssertTrue(wm.screensaver.isActive)
        XCTAssertFalse(wm.screensaver.recordKeyActivity(), "the Return's GCKeyboard echo")
        XCTAssertFalse(wm.screensaver.recordKeyPress(), "the Return's UIKit press or repeat")
        XCTAssertTrue(wm.screensaver.keyGraceHolds())
        XCTAssertTrue(wm.screensaver.isActive, "the saver stays up")
        let later = Date().addingTimeInterval(ScreensaverState.startGrace + 0.1)
        XCTAssertTrue(wm.screensaver.recordKeyPress(at: later), "a key after the grace wakes it")
        XCTAssertFalse(wm.screensaver.isActive)
    }
}
