import XCTest
import SwiftUI
import UIKit
import WebKit
@testable import OPad

/// R24f through the real shell and fields: a closed Notes tile's stale buffer, the page as the last field, the address
/// bar and Find keeping their caret across a refocus, and floating terminals in free slots.
@MainActor final class R24fIntegrationTests: XCTestCase {
    private var dir: URL!

    override func setUp() {
        super.setUp()
        dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: dir)
        super.tearDown()
    }

    // MARK: n-P0-1

    /// The tester's repro through the shell: ⌥O, type V-a, ⌥W at 0 ms (the late onChange re-records it), ⌥O, type V-b,
    /// autosave, ⌥W, then ⌥O again and ⌥2. V-b stays on disk.
    func testLateEditAfterCloseNeverOverwritesNewerText() throws {
        let wm = WindowManager(storage: dir)
        wm.desk.current = Workspace()
        _ = try NotesStore.save(id: "ideas", content: "# Ideas\n", in: wm.documents)
        for trial in 0..<5 {
            wm.run("notes")
            let first = try XCTUnwrap(wm.currentTile)
            let note = NotesStore.sanitizedID(try XCTUnwrap(first.address))
            let a = NotesStore.load(id: note, in: wm.documents) + "V\(trial)-a\n"
            wm.notesBuffers.edited(first.id, noteID: note, content: a)
            wm.run("close")
            wm.notesBuffers.edited(first.id, noteID: note, content: a) // the closing tile's late onChange
            XCTAssertNil(wm.notesBuffers.dirty[first.id], "trial \(trial): a closed tile queues nothing")

            wm.run("notes")
            let second = try XCTUnwrap(wm.currentTile)
            XCTAssertEqual(NotesStore.load(id: note, in: wm.documents), a)
            // The old tile's late onDisappear flush (NotesTile.flushSave's takeWritten path) clears what it had.
            if wm.notesBuffers.takeWritten(first.id, noteID: note, content: a) { wm.notesBuffers.saved(first.id) }
            wm.notesBuffers.detach(first.id)
            let b = a + "V\(trial)-b\n"
            wm.notesBuffers.edited(second.id, noteID: note, content: b)
            _ = try NotesStore.save(id: note, content: b, in: wm.documents) // the 2 s autosave
            wm.notesBuffers.saved(second.id)
            wm.run("close")

            wm.run("notes")
            XCTAssertEqual(NotesStore.load(id: note, in: wm.documents), b, "trial \(trial): ⌥O keeps V-b")
            wm.run("ws2"); wm.run("ws1")
            XCTAssertEqual(NotesStore.load(id: note, in: wm.documents), b, "trial \(trial): a workspace switch keeps V-b")
            wm.run("close")
        }
    }

    // MARK: f-N1 / P1-1: the real field keeps its caret, also when SwiftUI re-creates it

    private final class Probe: ObservableObject {
        @Published var text = ""
        @Published var request = 0
        @Published var shown = true
        let token = 1
        let once = SelectAllOnce()
        let caret = CaretMemory()
    }

    private struct Host: View {
        @ObservedObject var probe: Probe
        var body: some View {
            VStack {
                if probe.shown {
                    ChromeTextInput(placeholder: "Find in page", text: $probe.text, theme: Theme.current("builtin:tokyo-night"), size: 12,
                                    selectsAll: true, submit: {}, selectOnce: probe.once, selectToken: probe.token,
                                    focusRequest: probe.request, caret: probe.caret)
                        .frame(width: 400, height: 30)
                }
            }
        }
    }

    private func field(in view: UIView) -> UITextField? {
        if let f = view as? UITextField { return f }
        for sub in view.subviews { if let f = field(in: sub) { return f } }
        return nil
    }

    private func wait(_ seconds: TimeInterval) async { try? await Task.sleep(for: .milliseconds(Int(seconds * 1000))) }

    private func type(_ s: String, into f: UITextField) {
        f.insertText(s)
        f.sendActions(for: .editingChanged)
    }

    private func caretOffset(_ f: UITextField) throws -> Int {
        let range = try XCTUnwrap(f.selectedTextRange)
        XCTAssertTrue(range.isEmpty)
        return f.offset(from: f.beginningOfDocument, to: range.start)
    }

    /// The tester's caret trial: ⌘A, "pqrs", ← ←, then lock / Menu / away and back, then "Z": "pqZrs".
    func testRefocusKeepsTheCaretAndRecreatedFieldToo() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        let probe = Probe()
        window.rootViewController = UIHostingController(rootView: Host(probe: probe))
        window.makeKeyAndVisible()
        defer { window.isHidden = true; previous?.makeKey() }
        await wait(0.4)
        var f = try XCTUnwrap(field(in: window))
        XCTAssertTrue(f.isFirstResponder)
        type("pqrs", into: f)
        let two = try XCTUnwrap(f.position(from: f.beginningOfDocument, offset: 2))
        f.selectedTextRange = f.textRange(from: two, to: two)

        // Lock (every responder resigns), then the refocus request.
        window.endEditing(true)
        XCTAssertFalse(f.isFirstResponder)
        probe.request += 1
        await wait(0.3)
        XCTAssertTrue(f.isFirstResponder)
        XCTAssertEqual(try caretOffset(f), 2, "the caret is where the user left it, not at the end")
        type("Z", into: f)
        XCTAssertEqual(f.text, "pqZrs")

        // ⌥] away and back: the address bar overlay is removed and made again for the same session.
        window.endEditing(true)
        probe.shown = false
        await wait(0.2)
        probe.shown = true
        await wait(0.4)
        f = try XCTUnwrap(field(in: window))
        XCTAssertTrue(f.isFirstResponder)
        XCTAssertEqual(try caretOffset(f), 3, "kept across a re-created field, and nothing selected")
        type("Y", into: f)
        XCTAssertEqual(f.text, "pqZYrs")
    }

    // MARK: f-P0-2: the page that took the keyboard from Find is the last field

    func testPageTakingTheKeyboardFromFindIsTheLastField() throws {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 800, height: 600))
        let web = TileWebView(frame: window.bounds, configuration: WKWebViewConfiguration())
        let find = UITextField(frame: CGRect(x: 0, y: 0, width: 200, height: 30))
        window.addSubview(web)
        window.addSubview(find)
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        let loaded = expectation(description: "loaded")
        final class Delegate: NSObject, WKNavigationDelegate {
            let done: () -> Void
            init(_ done: @escaping () -> Void) { self.done = done }
            func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { done() }
        }
        let delegate = Delegate { loaded.fulfill() }
        web.navigationDelegate = delegate
        web.loadHTMLString("<html><body><input id='a'></body></html>", baseURL: nil)
        wait(for: [loaded], timeout: 10)

        XCTAssertTrue(find.becomeFirstResponder())
        var last: ChromeField? = .find
        // A tap into the page: WebKit takes the keyboard from Find.
        XCTAssertTrue(web.becomeFirstResponder())
        if ChromeRefocus.pageTookOver(pageHoldsKeyboard: web.holdsFirstResponder, locked: false, panelOpen: false) { last = .page }
        XCTAssertEqual(last, .page)
        // The lock resigns everyone; the refocus goes to the page, not Find.
        window.endEditing(true)
        XCTAssertEqual(ChromeRefocus.target(last: last, addressOpen: false, findOpen: true, filterOpen: false), .page)
        XCTAssertTrue(WebKeyboardFocus.claims(current: true, panelOpen: false, chromeOpen: false, locked: false, saverActive: false,
                                              ownsKeyboard: web.holdsFirstResponder))
        XCTAssertTrue(web.becomeFirstResponder())

        // The lock taking Find's keyboard (nobody else holds it) leaves Find the last field.
        XCTAssertTrue(find.becomeFirstResponder())
        last = .find
        window.endEditing(true)
        if ChromeRefocus.pageTookOver(pageHoldsKeyboard: web.holdsFirstResponder, locked: true, panelOpen: false) { last = .page }
        XCTAssertEqual(ChromeRefocus.target(last: last, addressOpen: false, findOpen: true, filterOpen: false), .find)
    }

    // MARK: P2-1: ⌥Return on a floating workspace

    func testFloatingTerminalsTakeFreeSlotsThroughTheShell() throws {
        let wm = WindowManager(storage: dir)
        wm.desk.current = Workspace()
        wm.desk.current.setMode(.floating, in: wm.area)
        var ids: [UUID] = []
        for _ in 0..<4 { ids.append(try XCTUnwrap(wm.open(.terminal))) }
        for app in ["org.omarchy.htop", "org.omarchy.fastfetch"] {
            let id = try XCTUnwrap(wm.open(.terminal))
            wm.placeLaunchedTUI(id, appID: app, in: wm.desk.active)
            ids.append(id)
        }
        let fifth = try XCTUnwrap(wm.open(.terminal))
        let frames = Dictionary(uniqueKeysWithValues: wm.desk.current.floatingFrames(in: wm.area).map { ($0.0.id, $0.1) })
        let frame = try XCTUnwrap(frames[fifth])
        let earlier = ids.compactMap { frames[$0] }
        XCTAssertFalse(earlier.contains { abs($0.minX - frame.minX) < 1 && abs($0.minY - frame.minY) < 1 },
                       "the new terminal at \(frame) lands exactly on an earlier window")
        XCTAssertTrue(wm.area.contains(frame))
    }
}
