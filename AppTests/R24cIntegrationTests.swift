import XCTest
import UIKit
import WebKit
@testable import OPad

/// R24c: Notes routes, restored focus, float grabs and the zoomed Cmd+R path, through the real app types.
@MainActor final class R24cIntegrationTests: XCTestCase {
    private var dir: URL!

    override func setUp() {
        super.setUp()
        dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: dir)
        super.tearDown()
    }

    private func notesAddresses(_ wm: WindowManager) -> [String] {
        NotesStore.notesTiles(in: wm.desk).compactMap(\.address).map(NotesStore.sanitizedID)
    }

    private func assertNoSharedNote(_ wm: WindowManager, _ message: String, file: StaticString = #filePath, line: UInt = #line) {
        let addresses = notesAddresses(wm)
        XCTAssertEqual(addresses.count, NotesStore.notesTiles(in: wm.desk).count, "every Notes tile has its note at open", file: file, line: line)
        XCTAssertEqual(Set(addresses).count, addresses.count, message, file: file, line: line)
    }

    /// A Notes tile holding the latest note on a LATER workspace, then the user is on an earlier one.
    private func holderOnLaterWorkspace() throws -> WindowManager {
        let wm = WindowManager(storage: dir)
        _ = try NotesStore.save(id: "ideas", content: "# Ideas\n", in: wm.documents)
        wm.desk.active = 3
        _ = try XCTUnwrap(wm.open(.notes))
        XCTAssertEqual(notesAddresses(wm), ["ideas"])
        wm.desk.active = 0
        return wm
    }

    /// Route 1: ⌥O on an earlier workspace than the holder.
    func testOptionOOnAnEarlierWorkspaceGetsItsOwnNote() throws {
        let wm = try holderOnLaterWorkspace()
        wm.run("notes")
        XCTAssertEqual(NotesStore.notesTiles(in: wm.desk).count, 2)
        assertNoSharedNote(wm, "⌥O never opens the note a later tile holds")
    }

    /// Routes 2 and 3: AppGrid and Omarchy Menu "New notes" both run the shell's open path.
    func testMenuAndGridNewNotesGetTheirOwnNote() throws {
        let wm = try holderOnLaterWorkspace()
        AppGridRunner.run(.openNotes, wm: wm)          // AppGrid "New notes"
        wm.desk.active = 1
        wm.dismiss(); wm.run("notes")                  // Omarchy Menu "New notes" (OmarchyMenuView .openNotes)
        XCTAssertEqual(NotesStore.notesTiles(in: wm.desk).count, 3)
        assertNoSharedNote(wm, "menu and grid launches never share a note")
    }

    /// The note picker's "open this note" when a tile already holds it focuses that tile; a direct open of a held
    /// address gets a different note.
    func testDirectOpenOfAHeldNoteDoesNotShare() throws {
        let wm = try holderOnLaterWorkspace()
        wm.open(.notes, "ideas")
        assertNoSharedNote(wm, "a direct open never shares")
    }

    /// Route 4: relaunch with two restored tiles on one address.
    func testRelaunchWithTwoRestoredTilesOnOneNoteSplitsThem() throws {
        let first = WindowManager(storage: dir)
        first.desk.current = Workspace()
        let a = try XCTUnwrap(first.open(.notes)), b = try XCTUnwrap(first.open(.notes))
        // Force the bad state an older build saved: both tiles on "ideas".
        first.desk.spaces[first.desk.active].root = first.desk.current.root?
            .replacing(a) { var t = $0; t.address = "ideas"; return .leaf(t) }?
            .replacing(b) { var t = $0; t.address = "ideas"; return .leaf(t) }
        XCTAssertEqual(notesAddresses(first), ["ideas", "ideas"])

        let relaunched = WindowManager(storage: dir)
        XCTAssertEqual(NotesStore.notesTiles(in: relaunched.desk).count, 2)
        assertNoSharedNote(relaunched, "the second restored tile gets its own note before any editor opens")
        XCTAssertEqual(NotesStore.notesTiles(in: relaunched.desk).first { $0.id == a }?.address, "ideas", "the first keeps it")
    }

    // MARK: n-NEW-1: the restored focused editor claims when it finally gets a window, at any delay

    func testEditorClaimsFocusWhenItJoinsAWindowLate() throws {
        let editor = NotesEditorView(frame: CGRect(x: 0, y: 0, width: 300, height: 200), textContainer: nil)
        var claims = 0
        editor.wantsFocus = { true }
        editor.claimFocus = { claims += 1; _ = editor.becomeFirstResponder() }
        XCTAssertEqual(claims, 0)
        // Long after any 1 s retry would have expired, the view joins a key window.
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 400, height: 300))
        window.makeKeyAndVisible()
        window.addSubview(editor)
        XCTAssertGreaterThanOrEqual(claims, 1, "attaching to a window claims again")
        XCTAssertTrue(editor.isFirstResponder)
        editor.resignFirstResponder()
        NotificationCenter.default.post(name: UIApplication.didBecomeActiveNotification, object: nil)
        XCTAssertTrue(editor.isFirstResponder, "the app turning active claims again")
        editor.resignFirstResponder()
        NotificationCenter.default.post(name: TerminalFocusPolicy.refocusNotification, object: nil)
        XCTAssertTrue(editor.isFirstResponder, "the refocus signal claims again")
        editor.resignFirstResponder()
        editor.wantsFocus = { false }
        NotificationCenter.default.post(name: TerminalFocusPolicy.refocusNotification, object: nil)
        XCTAssertFalse(editor.isFirstResponder, "an unfocused tile's editor never grabs keys")
        window.isHidden = true
    }

    // MARK: t1: the inner grab is a sliver

    func testResizeGrabReachesAtMostFourPointsIntoContent() {
        let f = CGRect(x: 200, y: 200, width: 600, height: 400)
        XCTAssertLessThanOrEqual(FloatingTitlebar.grabInside, 4)
        XCTAssertFalse(FloatingTitlebar.zone(.left, of: f).contains(CGPoint(x: f.minX + 6, y: f.midY)), "a tap 6 pt in reaches the content")
        XCTAssertFalse(FloatingTitlebar.zone(.right, of: f).contains(CGPoint(x: f.maxX - 6, y: f.midY)))
        XCTAssertFalse(FloatingTitlebar.zone(.bottom, of: f).contains(CGPoint(x: f.midX, y: f.maxY - 6)))
        XCTAssertTrue(FloatingTitlebar.zone(.left, of: f).contains(CGPoint(x: f.minX, y: f.midY)), "the border itself still resizes")
        XCTAssertTrue(FloatingTitlebar.zone(.bottomRight, of: f).contains(CGPoint(x: f.maxX + 4, y: f.maxY + 4)), "corner handle")
    }

    // MARK: n-N-1 leftover: the user's Cmd+R route (TileView "web-reload" → TileWebView.reload) captures scroll

    func testZoomedUserReloadCapturesScroll() throws {
        let host = "r24c-zoom.test"
        let key = BrowserZoom.key(host)
        UserDefaults.standard.set(2.0, forKey: key)
        defer { UserDefaults.standard.removeObject(forKey: key) }
        let config = WKWebViewConfiguration()
        let web = TileWebView(frame: CGRect(x: 0, y: 0, width: 600, height: 400), configuration: config)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 600, height: 400))
        window.addSubview(web); window.isHidden = false
        defer { window.isHidden = true }
        let loaded = expectation(description: "loaded")
        let probe = LoadProbe { loaded.fulfill() }
        web.navigationDelegate = probe
        web.loadHTMLString("<html><body style='margin:0'><div style='height:6000px'></div></body></html>",
                           baseURL: URL(string: "https://\(host)/page"))
        wait(for: [loaded], timeout: 10)
        let scrolled = expectation(description: "scrolled")
        web.evaluateJavaScript("window.scrollTo(0, 1500); window.scrollY") { _, _ in scrolled.fulfill() }
        wait(for: [scrolled], timeout: 5)
        web.navigationDelegate = nil
        // What TileView's "web-reload" (Cmd+R), the toolbar reload and the status Retry all call.
        web.reload()
        let deadline = Date().addingTimeInterval(5)
        while web.pendingScrollRestore == nil, Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        let pending = try XCTUnwrap(web.pendingScrollRestore, "a zoomed reload reads the scroll before reloading")
        XCTAssertEqual(pending.y, 1500, accuracy: 2)
    }
}

private final class LoadProbe: NSObject, WKNavigationDelegate {
    let done: () -> Void
    init(_ done: @escaping () -> Void) { self.done = done }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { done() }
}
