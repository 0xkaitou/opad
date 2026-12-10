import XCTest
import SwiftUI
import UIKit
@testable import OPad

/// R24e: the real ChromeTextInput (single select-all, refocus without selecting), scratchpad Notes close flush, the
/// pop-out and TUI cascades through the shell, and the divider's drag space.
@MainActor final class R24eIntegrationTests: XCTestCase {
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
        @Published var text = "https://example.test/"
        @Published var request = 0
        @Published var token = 1
        @Published var pass = 0
        let once = SelectAllOnce()
    }

    private struct Host: View {
        @ObservedObject var probe: Probe
        var body: some View {
            let _ = probe.pass
            ChromeTextInput(placeholder: "URL", text: $probe.text, theme: Theme.current("builtin:tokyo-night"), size: 12,
                            selectsAll: true, submit: {}, selectOnce: probe.once, selectToken: probe.token, focusRequest: probe.request)
                .id(probe.token)
                .frame(width: 400, height: 30)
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

    /// f-N2 and f-N1 on the real field: ⌘L selects once; typed text is never re-selected by later SwiftUI passes; a
    /// refocus after the field lost the keyboard puts the caret back without selecting, so the next keys append.
    func testAddressFieldSelectsOnceAndRefocusKeepsTypedText() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        let probe = Probe()
        window.rootViewController = UIHostingController(rootView: Host(probe: probe))
        window.makeKeyAndVisible()
        defer { window.isHidden = true; previous?.makeKey() }
        await wait(0.4)
        let f = try XCTUnwrap(field(in: window))
        XCTAssertTrue(f.isFirstResponder, "⌘L focuses the field")
        let all = try XCTUnwrap(f.selectedTextRange)
        XCTAssertEqual(f.offset(from: all.start, to: all.end), probe.text.count, "⌘L selects the address once")

        type("e", into: f)
        for _ in 0..<5 { probe.pass += 1; await wait(0.1) } // SwiftUI update passes, the 0.1-0.5 s window the tester hit
        f.delegate?.textFieldDidBeginEditing?(f)           // a duplicate begin
        await wait(0.1)
        type("x", into: f)
        XCTAssertEqual(f.text, "ex", "the first key is never re-selected and wiped")

        // The lock (or Menu, or a focus switch) takes the keyboard; the refocus brings it back to the field.
        _ = f.resignFirstResponder()
        XCTAssertFalse(f.isFirstResponder)
        probe.request += 1
        await wait(0.3)
        XCTAssertTrue(f.isFirstResponder, "refocus re-focuses the open chrome field")
        let caret = try XCTUnwrap(f.selectedTextRange)
        XCTAssertTrue(caret.isEmpty, "refocus never selects what was typed")
        type("y", into: f)
        XCTAssertEqual(f.text, "exy")

        // A refocus while the field already holds the keyboard is a no-op.
        probe.request += 1
        await wait(0.2)
        XCTAssertTrue(f.isFirstResponder)
        type("z", into: f)
        XCTAssertEqual(f.text, "exyz")
    }

    /// f-N3: closing a scratchpad Notes writes its live text, as a tiled close does.
    func testScratchpadNotesCloseFlushesLiveText() throws {
        let wm = WindowManager(storage: dir)
        wm.desk.current = Workspace()
        let tile = Tile(kind: .notes, address: "pad")
        wm.desk.scratchpad = Scratchpad(tile: tile, visible: true)
        wm.notesBuffers.attach(tile.id) { "# Pad\nWa0xyz." }
        wm.notesBuffers.edited(tile.id, noteID: "pad", content: "# Pad\nWa0xy") // the SwiftUI copy, two keys behind
        wm.run("close")
        XCTAssertNil(wm.desk.scratchpad)
        XCTAssertEqual(NotesStore.load(id: "pad", in: wm.documents), "# Pad\nWa0xyz.")
    }

    /// t-P1-1 (b): ⌥Return then ⌥⌃T, seven times. Half-screen pop-outs cannot all keep a clear bar; none repeats a frame
    /// and none lands squarely on another.
    func testRepeatedPopoutsKeepTitlebarsReachable() throws {
        let wm = WindowManager(storage: dir)
        wm.desk.current = Workspace()
        _ = try XCTUnwrap(wm.open(.terminal))
        var order: [UUID] = []
        for _ in 0..<7 {
            let id = try XCTUnwrap(wm.open(.terminal))
            wm.run("popout-toggle")
            XCTAssertTrue(wm.desk.current.isPopped(id))
            order.append(id)
        }
        let frames = try XCTUnwrap(wm.desk.current.popouts?.frames)
        let all = order.compactMap { frames[$0] }
        XCTAssertEqual(all.count, 7)
        XCTAssertEqual(Set(all.map { [$0.minX, $0.minY, $0.width, $0.height] }).count, 7, "no two pop-outs share a frame")
        // The second always has room below the first.
        XCTAssertFalse(TUIFloatRule.coversTitlebar(all[0], of: all[1]))
        // None sits squarely on another: some of every earlier bar can show.
        for n in 1..<all.count { XCTAssertFalse(all[..<n].contains { abs($0.minX - all[n].minX) < 1 && abs($0.minY - all[n].minY) < 1 }) }
    }

    /// t-P1-1 (a): four floating terminals, then btop, htop and About each open clear of every earlier titlebar.
    func testTUIsOnBusyFloatingWorkspaceOpenBelowNotAbove() throws {
        let wm = WindowManager(storage: dir)
        wm.desk.current = Workspace()
        wm.desk.current.setMode(.floating, in: wm.area)
        var order: [UUID] = []
        for _ in 0..<4 { order.append(try XCTUnwrap(wm.open(.terminal))) }
        var launched: [UUID] = []
        for app in ["org.omarchy.btop", "org.omarchy.htop", "org.omarchy.fastfetch"] {
            let id = try XCTUnwrap(wm.open(.terminal))
            wm.placeLaunchedTUI(id, appID: app, in: wm.desk.active)
            launched.append(id)
        }
        let frames = Dictionary(uniqueKeysWithValues: wm.desk.current.floatingFrames(in: wm.area).map { ($0.0.id, $0.1) })
        var before = order.compactMap { frames[$0] }
        for id in launched {
            let frame = try XCTUnwrap(frames[id])
            let hidden = before.filter { TUIFloatRule.coversTitlebar($0, of: frame) }
            // Never worse than the old upward step; on a roomy area, none at all.
            if wm.area.height >= frame.height + 7 * FloatingLayout.cascadeStep + 200 {
                XCTAssertTrue(hidden.isEmpty, "\(frame) hides \(hidden)")
            }
            before.append(frame)
        }
    }

    /// t-P1-2: the divider handle measures its drag in a space that does not move with it.
    func testDividerDragUsesAStableSpace() {
        XCTAssertEqual(DividerDrag.space, .global)
    }
}
