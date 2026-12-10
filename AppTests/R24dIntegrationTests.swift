import XCTest
import UIKit
import WebKit
@testable import OPad

/// R24d: Notes close-then-reopen, web keyboard reclaim, pop-out dividers and the TUI cascade, through the real shell.
@MainActor final class R24dIntegrationTests: XCTestCase {
    private var dir: URL!

    override func setUp() {
        super.setUp()
        dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: dir)
        super.tearDown()
    }

    /// n-NEW-1: ⌥O, type, then ⌥W and ⌥O back to back. The closed tile's text is on disk before the new tile reads it,
    /// every time (the tester's 0.3 s gap lost it 11/33).
    func testRapidCloseThenReopenKeepsEdits() throws {
        let wm = WindowManager(storage: dir)
        wm.desk.current = Workspace()
        _ = try NotesStore.save(id: "ideas", content: "# Ideas\n", in: wm.documents)
        for trial in 0..<20 {
            wm.run("notes")
            let tile = try XCTUnwrap(wm.currentTile)
            XCTAssertEqual(tile.kind, .notes)
            let note = NotesStore.sanitizedID(try XCTUnwrap(tile.address))
            let text = NotesStore.load(id: note, in: wm.documents) + "Z\(trial)-a\n"
            wm.notesBuffers.edited(tile.id, noteID: note, content: text) // what the editor records on each keystroke
            wm.run("close")
            wm.run("notes")
            XCTAssertEqual(NotesStore.load(id: note, in: wm.documents), text, "trial \(trial): the closed tile's edits are on disk")
            let reopened = try XCTUnwrap(wm.currentTile)
            XCTAssertNotEqual(reopened.id, tile.id)
            // The old tile's late onDisappear flush finds its text already written and does not write it again.
            XCTAssertTrue(wm.notesBuffers.takeWritten(tile.id, noteID: note, content: text))
            wm.run("close")
        }
    }

    func testWorkspaceSwitchWritesHiddenNotes() throws {
        let wm = WindowManager(storage: dir)
        wm.desk.current = Workspace()
        let id = try XCTUnwrap(wm.open(.notes, "draft"))
        wm.notesBuffers.edited(id, noteID: "draft", content: "kept\n")
        wm.run("ws\(wm.desk.active == 0 ? 2 : 1)")
        XCTAssertEqual(NotesStore.load(id: "draft", in: wm.documents), "kept\n")
    }

    /// f-1 / t-N2: unlock, a closing panel and a titlebar tap ask the focused tile to take the keyboard back; never under
    /// the lock, the saver or an open panel.
    func testRefocusIsRequestedOnlyWhenNothingHoldsTheKeyboard() throws {
        let wm = WindowManager(storage: dir)
        func refocusPosts(_ trigger: () -> Void) -> Int {
            var count = 0
            let token = NotificationCenter.default.addObserver(forName: TerminalFocusPolicy.refocusNotification, object: nil, queue: nil) { _ in count += 1 }
            defer { NotificationCenter.default.removeObserver(token) }
            trigger()
            RunLoop.main.run(until: Date().addingTimeInterval(0.6))
            return count
        }
        wm.panel = "Omarchy Menu"
        XCTAssertGreaterThan(refocusPosts { wm.dismiss() }, 0, "Menu → Esc hands the keys back")
        XCTAssertEqual(refocusPosts { wm.dismiss() }, 0, "a dismiss with nothing open is quiet")
        wm.panel = "Omarchy Menu"
        XCTAssertEqual(refocusPosts { wm.requestRefocus() }, 0, "never under a panel")
        wm.dismiss()
        wm.run("start-screensaver")
        XCTAssertEqual(refocusPosts { wm.requestRefocus() }, 0, "never under the saver")
        XCTAssertGreaterThan(refocusPosts { _ = wm.screensaver.recordActivity() }, 0, "a saver wake hands the keys back")
        wm.run("lock")
        XCTAssertTrue(wm.lock.isLocked)
        XCTAssertEqual(refocusPosts { wm.requestRefocus() }, 0, "never under the lock")
    }

    /// The claim itself: a web view whose responder was resigned (what the lock does) takes the keyboard back.
    func testWebViewReclaimsKeyboardAfterResign() throws {
        let web = TileWebView(frame: CGRect(x: 0, y: 0, width: 600, height: 400), configuration: WKWebViewConfiguration())
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 600, height: 400))
        window.addSubview(web); window.makeKeyAndVisible()
        defer { window.isHidden = true }
        let loaded = expectation(description: "loaded")
        let probe = R24dLoadProbe { loaded.fulfill() }
        web.navigationDelegate = probe
        web.loadHTMLString("<html><body><input id='q'></body></html>", baseURL: nil)
        wait(for: [loaded], timeout: 10)
        XCTAssertTrue(web.becomeFirstResponder())
        XCTAssertTrue(web.holdsFirstResponder)
        window.endEditing(true) // LockController.lock resigns every responder
        XCTAssertFalse(web.holdsFirstResponder)
        XCTAssertTrue(WebKeyboardFocus.claims(current: true, panelOpen: false, chromeOpen: false, locked: false, saverActive: false,
                                              ownsKeyboard: web.holdsFirstResponder))
        XCTAssertTrue(web.becomeFirstResponder())
        XCTAssertTrue(web.holdsFirstResponder)
        XCTAssertFalse(WebKeyboardFocus.claims(current: true, panelOpen: false, chromeOpen: false, locked: false, saverActive: false,
                                               ownsKeyboard: web.holdsFirstResponder), "already holding it: nothing to do")
    }

    /// t-N1: the pop-out's old split leaves no handle, and handles sit under every pop-out.
    func testPopoutLeavesNoDividerOverIt() throws {
        let wm = WindowManager(storage: dir)
        wm.desk.current = Workspace()
        for _ in 0..<2 { _ = try XCTUnwrap(wm.open(.terminal)) }
        XCTAssertEqual(wm.desk.current.tiledDividers(in: wm.area).count, 1)
        let popped = try XCTUnwrap(wm.currentTile?.id)
        wm.run("popout-toggle")
        XCTAssertTrue(wm.desk.current.isPopped(popped))
        XCTAssertTrue(wm.desk.current.tiledDividers(in: wm.area).isEmpty, "no invisible band over the pop-out")
        XCTAssertLessThan(PopoutLayer.dividerZ, PopoutLayer.baseZ)
    }

    /// t-N3: btop, htop and About on a floating workspace that already has 4 cascaded windows each get their own band.
    func testTUICascadeOnBusyFloatingWorkspace() throws {
        let wm = WindowManager(storage: dir)
        wm.desk.current = Workspace()
        wm.desk.current.setMode(.floating, in: wm.area)
        for _ in 0..<4 { _ = try XCTUnwrap(wm.open(.terminal)) }
        var launched: [UUID] = []
        for app in ["org.omarchy.btop", "org.omarchy.htop", "org.omarchy.fastfetch"] {
            let id = try XCTUnwrap(wm.open(.terminal))
            wm.placeLaunchedTUI(id, appID: app, in: wm.desk.active)
            launched.append(id)
        }
        let frames = Dictionary(uniqueKeysWithValues: wm.desk.current.floatingFrames(in: wm.area).map { ($0.0.id, $0.1) })
        XCTAssertEqual(frames.count, 7)
        for id in launched {
            let frame = try XCTUnwrap(frames[id])
            let others = frames.filter { $0.key != id }.map(\.value)
            XCTAssertFalse(others.contains(frame), "never squarely on another window")
        }
        // R24e: on a crowded area they may share a height side by side; never one spot.
        XCTAssertEqual(Set(launched.compactMap { frames[$0] }.map { [$0.minX, $0.minY] }).count, 3, "btop, htop and About open at three spots")
    }
}

private final class R24dLoadProbe: NSObject, WKNavigationDelegate {
    let done: () -> Void
    init(_ done: @escaping () -> Void) { self.done = done }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { done() }
}
