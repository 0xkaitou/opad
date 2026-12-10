import SwiftUI
import UIKit
import WebKit
import XCTest
@testable import OPad

/// R24k through the real Notes editor, WindowManager, WebKit and ImageIO: keys typed right after a large note mounts
/// survive SwiftUI's next update, the editor answers a background accessibility read from its own copy, ⌘↓ in a large
/// note shows the caret, the note picker and a covered strip tap hand over the keyboard, a hidden terminal refuses it,
/// a huge custom PNG is read as a small thumbnail off the main thread, a re-opened select reports again, and focus
/// claims over many hops are timed.
@MainActor final class R24kIntegrationTests: XCTestCase {
    private var dir: URL!

    override func setUp() {
        super.setUp()
        dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: dir)
        super.tearDown()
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

    // MARK: A large note in a real window

    private final class Flag: ObservableObject { @Published var focused = true }

    private struct NotesHost: View {
        @ObservedObject var wm: WindowManager
        @ObservedObject var flag: Flag
        let tile: Tile
        var body: some View { NotesTile(wm: wm, tile: tile, focused: flag.focused).frame(height: 400) }
    }

    private func bigNote(_ lines: Int = 8600) -> String {
        (0..<lines).map { $0 % 9 == 0 ? "# Heading \($0)" : "line \($0) of a long note, plain words" }.joined(separator: "\n")
    }

    private func hostNote(_ note: String) async throws -> (WindowManager, UUID, NotesEditorView, Flag, () -> Void) {
        let wm = WindowManager(storage: dir)
        wm.desk.current = Workspace()
        _ = try NotesStore.save(id: "big", content: note, in: wm.documents)
        let id = try XCTUnwrap(wm.open(.notes, "big"))
        let tile = try XCTUnwrap(wm.desk.current.root?.tiles.first { $0.id == id })
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let flag = Flag()
        window.rootViewController = UIHostingController(rootView: NotesHost(wm: wm, flag: flag, tile: tile))
        window.makeKeyAndVisible()
        await until(20) { views(NotesEditorView.self, in: window).first?.text.count == note.count }
        let editor = try XCTUnwrap(views(NotesEditorView.self, in: window).first)
        XCTAssertEqual(editor.text.count, note.count)
        return (wm, id, editor, flag, { window.isHidden = true })
    }

    // MARK: k-L2: keys typed right after a large note mounts

    func testKeysTypedBeforeTheDeferredPushSurviveTheNextUpdate() async throws {
        let note = bigNote()
        XCTAssertTrue(NotesLiveSync.defers(length: (note as NSString).length))
        let (_, _, editor, flag, done) = try await hostNote(note)
        defer { done() }
        editor.selectedRange = NSRange(location: (editor.text as NSString).length, length: 0)
        editor.insertText(" T-b")                       // inside the 0.35 s before the push
        flag.focused.toggle()                            // SwiftUI updates the editor with the binding still old
        await wait(0.05)
        XCTAssertTrue(editor.text.hasSuffix(" T-b"), "the update kept the keys")
        flag.focused.toggle()
        await wait(NotesLiveSync.pushDelay + 0.3)
        XCTAssertTrue(editor.text.hasSuffix(" T-b"), "and so did the push after it")
    }

    // MARK: Batch B r4 P0-1: keys at the end of a 3 MB note cost a few ms each

    func testOneHundredSixtyKeysAtTheEndOfAThreeMegabyteNoteStayFast() async throws {
        let note = bigNote(85_000)
        XCTAssertGreaterThan(note.utf8.count, 3_000_000)
        let (wm, id, editor, _, done) = try await hostNote(note)
        defer { done() }
        wm.focusTile(id)
        editor.selectedRange = NSRange(location: (editor.text as NSString).length, length: 0)
        let token = String(repeating: "abcdefghij", count: 16)
        let start = CACurrentMediaTime()
        for key in token {
            editor.insertText(String(key))
            await Task.yield()                            // a run loop turn per key, as typing gives SwiftUI
        }
        let typed = CACurrentMediaTime() - start
        XCTAssertLessThan(typed, 1.0, "r4 was ~33 ms a key (5.3 s for 160)")
        // The deferred push and SwiftUI's pass over the new text stay off the critical path too.
        let pushStart = CACurrentMediaTime()
        await wait(NotesLiveSync.pushDelay + 0.3)
        XCTAssertLessThan(CACurrentMediaTime() - pushStart, NotesLiveSync.pushDelay + 0.3 + 0.5, "no long main-thread block at the push")
        XCTAssertTrue(editor.text.hasSuffix(token))
    }

    // MARK: R24o P0-1: a closed tile's late autosave never lands over the reopened note

    func testAClosedTilesAutosaveNeverOverwritesTheNoteAfterIt() async throws {
        let (wm, id, editor, _, done) = try await hostNote(bigNote())
        defer { done() }
        editor.selectedRange = NSRange(location: (editor.text as NSString).length, length: 0)
        editor.insertText(" old-tile")
        await wait(NotesLiveSync.pushDelay + 0.3)          // the push lands and queues the 2 s autosave
        wm.closeNotes(id)                                  // writes the old tile's text and seals it
        let url = NotesStore.url(for: "big", in: wm.documents)
        XCTAssertTrue(((try? String(contentsOf: url, encoding: .utf8)) ?? "").hasSuffix(" old-tile"))
        _ = try NotesStore.save(id: "big", content: "the reopened tile's newer text", in: wm.documents)
        await wait(2.4)                                    // past the old tile's autosave
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "the reopened tile's newer text",
                       "the closed tile's timer did not write")
    }

    // MARK: R24o k-N2: the editor resigns a turn after the update pass, never inside it

    func testTheNoteResignsAfterTheUpdatePass() async throws {
        let (wm, id, editor, flag, done) = try await hostNote(bigNote(200))
        defer { done() }
        wm.focusTile(id)
        _ = editor.becomeFirstResponder()
        await until(2) { editor.isFirstResponder }
        XCTAssertTrue(editor.isFirstResponder)
        let host = try XCTUnwrap(editor.window?.rootViewController)
        flag.focused = false
        host.view.setNeedsLayout(); host.view.layoutIfNeeded()  // SwiftUI's update pass with the tile unfocused
        XCTAssertTrue(editor.isFirstResponder, "no resign inside the pass")
        await until(1) { !editor.isFirstResponder }
        XCTAssertFalse(editor.isFirstResponder, "resigned a turn later")
    }

    // MARK: R24o k-N3: Find and Done in a 3 MB note touch only the match ranges

    private final class Query: ObservableObject { @Published var text = "" }

    private struct FindHost: View {
        @State var note: String
        @ObservedObject var query: Query
        let theme: Theme
        var body: some View {
            MarkdownEditorSurface(text: $note, theme: theme, focused: false, searchQuery: query.text, onSaveShortcut: {})
                .frame(height: 400)
        }
    }

    func testFindAndDoneInAThreeMegabyteNoteStayFast() async throws {
        let note = (0..<85_000).map { $0 % 9 == 0 ? "# Heading \($0)" : "line \($0) of a long note, plain words" }
            .joined(separator: "\n")
        XCTAssertGreaterThan(note.utf8.count, 3_000_000)
        let theme = WindowManager(storage: dir).theme
        let query = Query()
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: FindHost(note: note, query: query, theme: theme))
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        await until(60) { views(NotesEditorView.self, in: window).first?.text.count == note.count }
        let editor = try XCTUnwrap(views(NotesEditorView.self, in: window).first)
        await wait(0.3)
        let storage = editor.textStorage
        let first = (editor.text as NSString).range(of: "plain").location
        func background(at index: Int) -> UIColor? { storage.attribute(.backgroundColor, at: index, effectiveRange: nil) as? UIColor }
        // A one-letter query: ~170,000 matches, highlights capped.
        var start = Date()
        query.text = "e"
        await until(10) { background(at: (editor.text as NSString).range(of: "e").location) != nil }
        let typed = Date().timeIntervalSince(start)
        XCTAssertNotNil(background(at: (editor.text as NSString).range(of: "e").location))
        XCTAssertLessThan(typed, 5, "\(typed) s to highlight a 1-letter query")
        query.text = "plain"
        await until(10) { background(at: first) != nil }
        XCTAssertNotNil(background(at: first))
        start = Date()
        query.text = ""                                   // Done
        await until(10) { background(at: first) == nil }
        let cleared = Date().timeIntervalSince(start)
        XCTAssertNil(background(at: first), "the highlight is gone")
        XCTAssertEqual(storage.attribute(.foregroundColor, at: first, effectiveRange: nil) as? UIColor, theme.fg,
                       "the body text's colour is back")
        XCTAssertLessThan(cleared, 2, "\(cleared) s for Done (was 1-17 s)")
        print("R24o find: 1-letter \(Int(typed * 1000)) ms, Done \(Int(cleared * 1000)) ms")
    }

    // MARK: r24o P0-2: typing with Find open in a 3 MB note restyles only the edited line

    func testTypingWithFindOpenInAThreeMegabyteNoteStaysIncremental() async throws {
        let note = (0..<85_000).map { $0 % 9 == 0 ? "# Heading \($0)" : "line \($0) of a long note, plain words" }
            .joined(separator: "\n")
        let theme = WindowManager(storage: dir).theme
        let query = Query()
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: FindHost(note: note, query: query, theme: theme))
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        await until(60) { views(NotesEditorView.self, in: window).first?.text.count == note.count }
        let editor = try XCTUnwrap(views(NotesEditorView.self, in: window).first)
        let storage = editor.textStorage
        func background(at index: Int) -> UIColor? { storage.attribute(.backgroundColor, at: index, effectiveRange: nil) as? UIColor }
        query.text = "plain"
        let firstPlain = (editor.text as NSString).range(of: "plain").location
        await until(10) { background(at: firstPlain) != nil }
        let full = editor.fullHighlights, incremental = editor.incrementalHighlights
        // Type " plain" at the end of line 2001: the new word lights up; matches before and after keep theirs.
        let lineEnd = (editor.text as NSString).range(of: "line 2001 of a long note, plain words").upperBound
        editor.selectedRange = NSRange(location: lineEnd, length: 0)
        let began = CACurrentMediaTime()
        for c in [" ", "p", "l", "a", "i", "n"] { editor.insertText(c) }
        let perKey = (CACurrentMediaTime() - began) / 6
        XCTAssertEqual(editor.fullHighlights, full, "no key restyled the whole note")
        XCTAssertEqual(editor.incrementalHighlights, incremental + 6)
        XCTAssertLessThan(perKey, 0.05, "\(Int(perKey * 1000)) ms per key with Find open")
        let text = editor.text as NSString
        XCTAssertNotNil(background(at: lineEnd + 1), "the typed match is highlighted")
        XCTAssertNil(background(at: lineEnd), "the space before it is not")
        let after = text.range(of: "line 2002 of a long note, plain words")
        XCTAssertNotNil(background(at: after.location + (("line 2002 of a long note, " as NSString).length)), "a later match moved with the text")
        XCTAssertNil(background(at: after.location), "and nothing else on its line is lit")
        XCTAssertNotNil(background(at: firstPlain), "an earlier match is kept")
        // Deleting the typed word takes its highlight away.
        for _ in 0..<6 { editor.deleteBackward() }
        XCTAssertEqual(editor.fullHighlights, full)
        XCTAssertEqual(storage.length, (note as NSString).length)
        let back = (editor.text as NSString).range(of: "line 2002 of a long note, plain words")
        XCTAssertNotNil(background(at: back.location + (("line 2002 of a long note, " as NSString).length)), "shifted back with the text")
        XCTAssertNil(background(at: back.location - 1), "the line end before it is not lit")
        print("r24o find-typing: \(Int(perKey * 1000)) ms per key")
    }

    // MARK: k-L4: a background accessibility read

    private final class Box: @unchecked Sendable { let view: UITextView; init(_ view: UITextView) { self.view = view } }

    func testABackgroundReadGetsTheEditorsCopyNotItsLiveStorage() async throws {
        let (_, _, editor, _, done) = try await hostNote(bigNote(2000))
        defer { done() }
        editor.selectedRange = NSRange(location: 0, length: 0)
        editor.insertText("Q")
        let box = Box(editor)
        let read: String = await withCheckedContinuation { c in
            DispatchQueue.global().async { c.resume(returning: (box.view.value(forKey: "attributedText") as? NSAttributedString)?.string ?? "") }
        }
        XCTAssertEqual(read, editor.offMainText, "off the main thread the editor answers its own copy")
        await wait(NotesEditorView.offMainCopyDelay + 0.2)
        XCTAssertEqual(editor.offMainText, editor.text, "the copy catches up once typing pauses")
        XCTAssertEqual(editor.attributedText.string, editor.text, "on the main thread it is the live text")
        // Restyling never replaces the attributed text (that is what the background read raced): many restyles and
        // background reads at once.
        let reads = DispatchGroup()
        for _ in 0..<40 {
            reads.enter()
            DispatchQueue.global().async { _ = (box.view.value(forKey: "attributedText") as? NSAttributedString)?.length; reads.leave() }
            editor.insertText("# ")
        }
        reads.wait()
    }

    // MARK: k-P1-1: ⌘↓ in a large note shows the caret

    // MARK: Batch B r3 P0-3/P0-6: ⌘↓ in a 3 MB note lays out only around the caret; the restyle is fast

    func testJumpingToTheEndOfAThreeMegabyteNoteNeverBlocksTheMainThread() async throws {
        let (_, _, editor, _, done) = try await hostNote(bigNote(85_000))
        defer { done() }
        let coordinator = try XCTUnwrap(editor.delegate as? MarkdownEditorSurface.Coordinator)
        var start = CACurrentMediaTime()
        coordinator.applyHighlighting(to: editor)
        let restyle = CACurrentMediaTime() - start
        XCTAssertLessThan(restyle, 0.3, "full restyle \(Int(restyle * 1000)) ms (was ~530 ms, 1.37 s on the iPad)")
        await wait(0.3)
        var gaps: [Double] = []
        var last = CACurrentMediaTime()
        let timer = Timer(timeInterval: 0.01, repeats: true) { _ in
            let now = CACurrentMediaTime(); gaps.append(now - last); last = now
        }
        RunLoop.main.add(timer, forMode: .common)
        defer { timer.invalidate() }
        start = CACurrentMediaTime()
        editor.selectedRange = NSRange(location: (editor.text as NSString).length, length: 0)  // what ⌘↓ does
        editor.delegate?.textViewDidChangeSelection?(editor)
        let jump = CACurrentMediaTime() - start
        await wait(0.5)
        XCTAssertLessThan(max(jump, gaps.max() ?? 0), 0.3, "⌘↓ held the main thread \(Int(max(jump, gaps.max() ?? 0) * 1000)) ms")
        let shown = CGRect(origin: editor.contentOffset, size: editor.bounds.size)
        XCTAssertTrue(shown.intersects(editor.caretRect(for: editor.endOfDocument)), "the caret at the end is on screen")
        editor.insertText("\n"); editor.insertText("Z")
        await wait(0.1)
        let after = CGRect(origin: editor.contentOffset, size: editor.bounds.size)
        XCTAssertTrue(after.intersects(editor.caretRect(for: editor.endOfDocument)), "the typed key is on screen")
    }

    // MARK: Batch B r3 P0-1: a held caret move plays the way UITextView would

    func testAHeldCaretMovePlaysIntoTheEditor() throws {
        let view = UITextView(frame: CGRect(x: 0, y: 0, width: 300, height: 200))
        view.text = "first line\nsecond line\nthird"
        view.selectedRange = NSRange(location: 0, length: 0)
        ShellKeyTyper.move(view, .docEnd, extend: false)
        XCTAssertEqual(view.selectedRange, NSRange(location: (view.text as NSString).length, length: 0))
        ShellKeyTyper.move(view, .docStart, extend: false)
        XCTAssertEqual(view.selectedRange, NSRange(location: 0, length: 0))
        ShellKeyTyper.move(view, .right, extend: true)
        ShellKeyTyper.move(view, .right, extend: true)
        XCTAssertEqual(view.selectedRange, NSRange(location: 0, length: 2), "⇧→ extends")
        ShellKeyTyper.move(view, .docEnd, extend: true)
        XCTAssertEqual(view.selectedRange, NSRange(location: 0, length: (view.text as NSString).length), "⇧⌘↓ selects to the end")
        ShellKeyTyper.move(view, .left, extend: false)
        XCTAssertEqual(view.selectedRange, NSRange(location: 0, length: 0), "← collapses to the start")
    }

    func testJumpingToTheEndOfALargeNoteShowsTheCaret() async throws {
        let (_, _, editor, _, done) = try await hostNote(bigNote())
        defer { done() }
        editor.selectedRange = NSRange(location: 0, length: 0)
        await wait(0.1)
        editor.selectedRange = NSRange(location: (editor.text as NSString).length, length: 0)  // what ⌘↓ does
        editor.delegate?.textViewDidChangeSelection?(editor)  // a key's selection change tells the delegate
        await wait(0.2)
        let caret = editor.caretRect(for: editor.endOfDocument)
        let shown = CGRect(origin: editor.contentOffset, size: editor.bounds.size)
        XCTAssertTrue(shown.intersects(caret), "caret \(caret) inside \(shown)")
        editor.insertText("Z")
        await wait(0.1)
        let after = CGRect(origin: editor.contentOffset, size: editor.bounds.size)
        XCTAssertTrue(after.intersects(editor.caretRect(for: editor.endOfDocument)), "the typed key is on screen")
    }

    // MARK: k-L3 / w-L1: the keyboard is handed over

    func testThePickerFocusingAnOpenNoteOnThisWorkspaceClaimsTheKeys() throws {
        let wm = WindowManager(storage: dir)
        wm.desk.current = Workspace()
        _ = try NotesStore.save(id: "a", content: "a", in: wm.documents)
        _ = try NotesStore.save(id: "b", content: "b", in: wm.documents)
        let a = try XCTUnwrap(wm.open(.notes, "a"))
        let b = try XCTUnwrap(wm.open(.notes, "b"))
        var claimed: [UUID] = []
        wm.tileResponders.register(a, claim: { claimed.append(a); return true })
        wm.tileResponders.register(b, claim: { claimed.append(b); return true })
        wm.focusTile(b)
        claimed = []
        XCTAssertTrue(wm.focusNote("a", excluding: b))
        XCTAssertEqual(wm.currentTile?.id, a)
        XCTAssertEqual(claimed.first, a, "the picker's tile hands the keys to the note's editor at once")
    }

    // MARK: R24l k-M1 / k-M2

    /// A theme switch restyles a large note in place; the edit block ends before the caret's typing attributes reach
    /// layout (UIKit aborted with "attempted layout while textStorage is editing").
    func testAThemeSwitchOnALargeNoteRestylesItWithoutAbort() async throws {
        let note = bigNote()
        let (wm, _, editor, _, close) = try await hostNote(note)
        defer { close() }
        XCTAssertTrue(editor.becomeFirstResponder())
        defer { _ = editor.resignFirstResponder() }
        editor.selectedRange = NSRange(location: (editor.text as NSString).length, length: 0)
        await wait(0.3)
        let others = Theme.all.map(\.id).filter { $0 != wm.theme.id }
        for id in others.prefix(2) {
            wm.desk.theme = id
            await until(5) { editor.backgroundColor == wm.theme.bg }
            XCTAssertEqual(editor.backgroundColor, wm.theme.bg)
        }
        XCTAssertEqual(editor.text.count, note.count)
    }

    /// The picker on a note the hidden scratchpad holds shows the scratchpad and hands its note the keys, once its
    /// editor has mounted.
    func testThePickerOnANoteTheHiddenScratchpadHoldsClaimsTheKeys() async throws {
        let wm = WindowManager(storage: dir)
        wm.desk.current = Workspace()
        _ = try NotesStore.save(id: "pad", content: "p", in: wm.documents)
        _ = try NotesStore.save(id: "b", content: "b", in: wm.documents)
        let b = try XCTUnwrap(wm.open(.notes, "b"))
        let pad = Tile(kind: .notes, address: "pad")
        wm.desk.scratchpad = Scratchpad(tile: pad, visible: false)
        var tries = 0, claimed = 0
        wm.tileResponders.register(pad.id, claim: {
            tries += 1
            guard tries > 3 else { return false }  // not mounted yet
            claimed += 1; return true
        })
        wm.focusTile(b)
        XCTAssertTrue(wm.focusNote("pad", excluding: b))
        XCTAssertEqual(wm.desk.scratchpad?.visible, true)
        XCTAssertEqual(wm.currentTile?.id, pad.id)
        await until(2) { claimed > 0 }
        XCTAssertGreaterThan(claimed, 0, "the scratchpad's note takes the keys once it mounts")
    }

    /// ws1: three terminals, focus on the leftmost; ws2's pinned pop-out covers ws1's rightmost window whole.
    private func shellWithCoveredWindow() throws -> (WindowManager, pop: UUID, tiles: [UUID]) {
        let wm = WindowManager(storage: dir)
        let area = wm.area
        var ws1 = Workspace()
        for _ in 0..<3 { _ = ws1.add(Tile(kind: .terminal), in: area) }
        let frames = ws1.tiledFrames(in: area).sorted { ($0.1.minX, $0.1.minY) < ($1.1.minX, $1.1.minY) }
        ws1.focus = frames[0].0.id
        var ws2 = Workspace()
        for _ in 0..<2 { _ = ws2.add(Tile(kind: .terminal), in: area) }
        let pop = try XCTUnwrap(ws2.root).tiles[1].id
        XCTAssertTrue(ws2.togglePinnedPopout(pop, in: area))
        let right = try XCTUnwrap(frames.last).1
        let top = max(area.minY + FloatingLayout.titlebarHeight, right.minY)
        ws2.setPopoutFrame(pop, CGRect(x: right.minX - 4, y: top, width: right.width + 8, height: right.maxY - top + 4), in: area)
        wm.desk.spaces[0] = ws1
        wm.desk.spaces[1] = ws2
        wm.desk.active = 0
        return (wm, pop, frames.map(\.0.id))
    }

    func testATapOnACoveredStripHandsTheKeysToThePopout() async throws {
        let (wm, pop, tiles) = try shellWithCoveredWindow()
        var claimed: [UUID] = []
        for id in tiles + [pop] { wm.tileResponders.register(id, claim: { claimed.append(id); return true }) }
        wm.focusTile(tiles.last!)
        XCTAssertEqual(wm.currentTile?.id, pop)
        XCTAssertEqual(claimed.first, pop, "the pop-out on top takes the keyboard in the same tap")
        XCTAssertFalse(claimed.contains(tiles.last!))
    }

    /// R24l w-M1: the page under the pop-out took first responder from its own tap after the tap's focus went to the
    /// pop-out; when the finger is up the pop-out claims the keys back. A current tile that holds them is left alone.
    func testTheLastFingerUpTakesTheKeysBackFromAHiddenPage() throws {
        let (wm, pop, tiles) = try shellWithCoveredWindow()
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        var holder: UUID?
        var claimed: [UUID] = []
        for id in tiles + [pop] {
            wm.tileResponders.register(id, claim: { claimed.append(id); holder = id; return true }, holds: { holder == id })
        }
        wm.focusTile(tiles.last!)
        XCTAssertEqual(wm.currentTile?.id, pop)
        holder = tiles.last  // WebKit's late focus from the same tap
        claimed = []
        wm.reclaimIfLost(in: window)
        XCTAssertEqual(claimed.first, pop, "the pop-out takes the keys back from the hidden page")
        XCTAssertEqual(holder, pop)
        claimed = []
        wm.reclaimIfLost(in: window)
        XCTAssertTrue(claimed.isEmpty, "no claim while the current tile holds the keys")
    }

    /// R24l w-M4: a relaunch restored focus onto the window a pinned pop-out hides; when the shell sets its area the
    /// cover rule runs as after any action, and the window that can be seen takes the keys.
    func testARestoredFocusUnderThePinMovesWhenTheShellAppears() async throws {
        let (wm, pop, tiles) = try shellWithCoveredWindow()
        var claimed: [UUID] = []
        for id in tiles + [pop] { wm.tileResponders.register(id, claim: { claimed.append(id); return true }) }
        wm.desk.spaces[0].focus = tiles.last!
        XCTAssertTrue(wm.desk.focusCovered(in: wm.area))
        let area = wm.area; wm.area = area
        XCTAssertFalse(wm.desk.focusCovered(in: wm.area))
        let now = try XCTUnwrap(wm.currentTile?.id)
        XCTAssertNotEqual(now, tiles.last!)
        XCTAssertEqual(claimed.first, now)
    }

    func testAHiddenTerminalRefusesTheKeyboard() throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        let terminal = ShellTerminalView(frame: CGRect(x: 0, y: 0, width: 300, height: 200))
        window.addSubview(terminal)
        var mine = false
        terminal.ownsKeys = { mine }
        XCTAssertFalse(terminal.becomeFirstResponder(), "its tap went to the pop-out over it")
        XCTAssertFalse(terminal.isFirstResponder)
        mine = true
        XCTAssertTrue(terminal.becomeFirstResponder())
        _ = terminal.resignFirstResponder()
    }

    // MARK: w-L4: a huge custom PNG

    func testAHugeUserPNGIsReadAsASmallThumbnail() throws {
        let format = UIGraphicsImageRendererFormat(); format.scale = 1; format.opaque = false
        let data = UIGraphicsImageRenderer(size: CGSize(width: 6000, height: 6000), format: format).pngData { ctx in
            UIColor.systemBlue.setFill(); ctx.fill(CGRect(x: 1000, y: 1000, width: 4000, height: 4000))
        }
        let file = dir.appendingPathComponent("huge.png")
        try data.write(to: file)
        let began = CACurrentMediaTime()
        let image = try XCTUnwrap(AppIconImages.userThumbnail(file.path))
        let took = CACurrentMediaTime() - began
        let px = max(image.size.width * image.scale, image.size.height * image.scale)
        XCTAssertLessThanOrEqual(px, CGFloat(AppIconImages.userSourceCap))
        XCTAssertLessThan(took, 0.5, "\(Int(took * 1000)) ms")
        XCTAssertNil(AppIconImages.userThumbnail(dir.appendingPathComponent("missing.png").path))
    }

    // MARK: d-N2: a select opened again reports again

    func testASelectOpenedAgainReportsAgain() async throws {
        final class Sink: NSObject, WKScriptMessageHandler {
            var posts: [String] = []
            func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage) {
                posts.append(message.body as? String ?? "?")
            }
        }
        let sink = Sink()
        let config = WKWebViewConfiguration()
        config.userContentController.add(sink, contentWorld: .page, name: BrowserPageHooks.escapeHandler)
        config.userContentController.addUserScript(WKUserScript(source: BrowserPageHooks.escapeScript, injectionTime: .atDocumentEnd,
                                                                forMainFrameOnly: true, in: .page))
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 600, height: 400), configuration: config)
        let window = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.windows.first }.first)
        window.addSubview(web)
        defer { web.removeFromSuperview() }
        let waiter = R22iLoadWaiter(); web.navigationDelegate = waiter
        await waiter.run { web.loadHTMLString("<select id=s><option>a</option><option>b</option></select>", baseURL: nil) }
        let press = "document.getElementById('s').dispatchEvent(new PointerEvent('pointerdown', { bubbles: true })); 0"
        _ = try await web.evaluateJavaScript(press)
        await until(2) { sink.posts.contains("select") }
        XCTAssertEqual(sink.posts.filter { $0 == "select" }.count, 1)
        // Esc closed the native menu without the page seeing it; the app set its own state to none. Open it again.
        _ = try await web.evaluateJavaScript(press)
        await until(2) { sink.posts.filter { $0 == "select" }.count == 2 }
        XCTAssertEqual(sink.posts.filter { $0 == "select" }.count, 2, "the same select opened again is reported again")
    }

    // MARK: R24l d-M1: a select focused from the keyboard reports, so Esc closes its menu

    func testASelectFocusedByTabReportsItsMenu() async throws {
        final class Sink: NSObject, WKScriptMessageHandler {
            var posts: [String] = []
            func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage) {
                posts.append(message.body as? String ?? "?")
            }
        }
        let sink = Sink()
        let config = WKWebViewConfiguration()
        config.userContentController.add(sink, contentWorld: .page, name: BrowserPageHooks.escapeHandler)
        config.userContentController.addUserScript(WKUserScript(source: BrowserPageHooks.escapeScript, injectionTime: .atDocumentEnd,
                                                                forMainFrameOnly: true, in: .page))
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 600, height: 400), configuration: config)
        let window = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.windows.first }.first)
        window.addSubview(web)
        defer { web.removeFromSuperview() }
        let waiter = R22iLoadWaiter(); web.navigationDelegate = waiter
        await waiter.run { web.loadHTMLString("<input id=t><select id=s><option>a</option><option>b</option></select>", baseURL: nil) }
        // Tab focus fires focusin with no pointer event; a text field's focusin must not count as a menu.
        _ = try await web.evaluateJavaScript("document.getElementById('t').dispatchEvent(new FocusEvent('focusin', { bubbles: true })); 0")
        _ = try await web.evaluateJavaScript("document.getElementById('s').dispatchEvent(new FocusEvent('focusin', { bubbles: true })); 0")
        await until(2) { sink.posts.contains("select") }
        XCTAssertEqual(sink.posts.filter { $0 == "select" }.count, 1, "a keyboard-focused select reports its open menu")
    }

    // MARK: P1-b/c: a still tap after the restore is not the user's scroll

    func testAStillTapThenAnAnchorJumpKeepsTheRestore() async throws {
        let config = WKWebViewConfiguration()
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 600, height: 400), configuration: config)
        let window = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.windows.first }.first)
        window.addSubview(web)
        defer { web.removeFromSuperview() }
        let waiter = R22iLoadWaiter(); web.navigationDelegate = waiter
        await waiter.run {
            web.loadHTMLString("<div style='height:6000px'></div><a id=far name=far>far</a><div style='height:3000px'></div>", baseURL: nil)
        }
        _ = try await web.evaluateJavaScript(WebModeReload.manualRestoreScript(scrollX: 0, scrollY: 2400))
        await wait(0.2)
        // A still tap, then the page jumps on its own (an #anchor): the restore does not give up.
        let tap = """
            { const touch = (type, list) => { const e = new Event(type);
              Object.defineProperty(e, list, { value: [{ clientX: 50, clientY: 50 }] });
              Object.defineProperty(e, 'touches', { value: list === 'touches' ? e[list] : [] }); dispatchEvent(e); };
            touch('touchstart', 'touches'); touch('touchend', 'changedTouches');
            scrollTo(0, 6000); dispatchEvent(new Event('scroll')); } 0
            """
        _ = try await web.evaluateJavaScript(tap)
        let touched = try await web.evaluateJavaScript("window.\(WebModeReload.manualTouchedFlag) === true") as? Bool
        XCTAssertEqual(touched, false, "a still tap followed by an anchor jump is not the user's scroll")
        // R24l d-M2: a tap whose finger jittered 10 pt is still a tap.
        let jitter = """
            { const touch = (type, x, y) => { const e = new Event(type);
              Object.defineProperty(e, 'touches', { value: type === 'touchend' ? [] : [{ clientX: x, clientY: y }] }); dispatchEvent(e); };
            touch('touchstart', 50, 300); touch('touchmove', 56, 292); touch('touchend', 56, 292);
            scrollTo(0, 7000); dispatchEvent(new Event('scroll')); } 0
            """
        _ = try await web.evaluateJavaScript(jitter)
        let jittered = try await web.evaluateJavaScript("window.\(WebModeReload.manualTouchedFlag) === true") as? Bool
        XCTAssertEqual(jittered, false, "a 10 pt tap jitter followed by an anchor jump is not the user's scroll")
        // A finger that flicked 20 pt, then the page scrolling under it, still is.
        let flick = """
            { const touch = (type, x, y) => { const e = new Event(type);
              Object.defineProperty(e, 'touches', { value: type === 'touchend' ? [] : [{ clientX: x, clientY: y }] }); dispatchEvent(e); };
            touch('touchstart', 50, 300); touch('touchmove', 50, 280); touch('touchend', 50, 280);
            scrollTo(0, 200); dispatchEvent(new Event('scroll')); } 0
            """
        _ = try await web.evaluateJavaScript(flick)
        let flung = try await web.evaluateJavaScript("window.\(WebModeReload.manualTouchedFlag) === true") as? Bool
        XCTAssertEqual(flung, true)
    }

    // MARK: k-L1: claims over many hops

    /// Times each keyboard claim over many Notes ↔ page hops through the real shell. The shell claims once per hop
    /// (the old path claimed again from SwiftUI's update and the replay); UIKit's own per-claim cost is printed.
    func testOneClaimPerHopOverManyHops() async throws {
        let wm = WindowManager(storage: dir)
        wm.desk.current = Workspace()
        _ = try NotesStore.save(id: "w", content: "", in: wm.documents)
        let notes = try XCTUnwrap(wm.open(.notes, "w"))
        let web = try XCTUnwrap(wm.open(.web, "about:blank"))
        var counts: [UUID: Int] = [:]
        let real = (notes: wm.tileResponders.entries[notes], web: wm.tileResponders.entries[web])
        XCTAssertNil(real.notes, "nothing mounted: stand-ins count the claims")
        wm.tileResponders.register(notes, claim: { counts[notes, default: 0] += 1; return true })
        wm.tileResponders.register(web, claim: { counts[web, default: 0] += 1; return true })
        var directions: [String] = []
        for dir in ["left", "right", "up", "down"] {
            wm.focusTile(notes); wm.run(dir)
            if wm.currentTile?.id == web { directions = [dir]; break }
        }
        for dir in ["left", "right", "up", "down"] {
            wm.focusTile(web); wm.run(dir)
            if wm.currentTile?.id == notes { directions.append(dir); break }
        }
        guard directions.count == 2 else { throw XCTSkip("no way between the two tiles") }
        wm.focusTile(notes)
        await wait(0.05)
        counts = [:]
        for _ in 0..<50 {
            wm.run(directions[0], hardware: true)
            wm.run(directions[1], hardware: true)
        }
        await wait(0.05)
        XCTAssertEqual(counts[web], 50, "one claim per hop into the page")
        XCTAssertEqual(counts[notes], 50, "one claim per hop into the note")
    }

    // MARK: k-L1 probe: the real shell against plain UIKit

    private final class Probe: ObservableObject { @Published var tiles: [Tile] = [] }

    private struct ShellHost: View {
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

    private func median(_ xs: ArraySlice<TimeInterval>) -> Int { Int((xs.sorted()[xs.count / 2]) * 1000) }

    func testClaimCostOverManyHopsProbe() async throws {
        let wm = WindowManager(storage: dir)
        wm.desk.current = Workspace()
        _ = try NotesStore.save(id: "w", content: "", in: wm.documents)
        let notes = try XCTUnwrap(wm.open(.notes, "w"))
        let web = try XCTUnwrap(wm.open(.web, "about:blank"))
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = ShellWindow(windowScene: scene)
        window.manager = wm
        wm.sceneWindow = window
        let probe = Probe()
        window.rootViewController = UIHostingController(rootView: ShellHost(wm: wm, probe: probe))
        window.makeKeyAndVisible()
        defer { window.isHidden = true; previous?.makeKey() }
        probe.tiles = wm.desk.current.root?.tiles ?? []
        await until { wm.webSurfaces.object(forKey: web as NSUUID)?.web != nil }
        let page = try XCTUnwrap(wm.webSurfaces.object(forKey: web as NSUUID)?.web)
        page.loadHTMLString("<textarea id=t autofocus></textarea>", baseURL: nil)
        await wait(0.5)
        let editor = try XCTUnwrap(views(NotesEditorView.self, in: window).first)
        var dirs: [String] = []
        for (from, to) in [(notes, web), (web, notes)] {
            for d in ["left", "right", "up", "down"] {
                wm.focusTile(from); wm.run(d)
                if wm.currentTile?.id == to { dirs.append(d); break }
            }
        }
        guard dirs.count == 2 else { throw XCTSkip("no way between the two tiles") }
        wm.focusTile(notes); wm.tileResponders.claimNow(notes)
        await wait(0.1)
        var shell: [TimeInterval] = []
        for hop in 0..<160 {
            let t = CACurrentMediaTime()
            wm.run(dirs[hop % 2], hardware: true)
            shell.append(CACurrentMediaTime() - t)
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
        XCTAssertTrue(editor.isFirstResponder || page.holdsFirstResponder)

        // The same hops between a plain text view and a plain web view, outside the shell.
        let control = UIWindow(windowScene: scene)
        control.rootViewController = UIViewController()
        control.makeKeyAndVisible()
        defer { control.isHidden = true }
        let text = UITextView(frame: CGRect(x: 0, y: 0, width: 300, height: 200))
        let plain = WKWebView(frame: CGRect(x: 0, y: 220, width: 300, height: 200))
        control.addSubview(text); control.addSubview(plain)
        plain.loadHTMLString("<textarea id=t autofocus></textarea>", baseURL: nil)
        await wait(0.5)
        _ = try? await plain.evaluateJavaScript("document.getElementById('t').focus(); 0")
        var bare: [TimeInterval] = []
        for hop in 0..<160 {
            let t = CACurrentMediaTime()
            if hop % 2 == 0 { _ = plain.becomeFirstResponder() } else { _ = text.becomeFirstResponder() }
            bare.append(CACurrentMediaTime() - t)
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
        print("R24k k-L1 probe shell ms first/last 40:", median(shell[0..<40]), median(shell[120..<160]),
              "bare UIKit:", median(bare[0..<40]), median(bare[120..<160]))
        // The shell adds nothing that grows: late in the run a hop costs no more than plain UIKit's own switch.
        XCTAssertLessThan(median(shell[120..<160]), Int(Double(median(bare[120..<160])) * 1.5) + 50)
    }
}
