import SwiftUI
import XCTest
@testable import OPad

/// R24m: keys after a focus move between terminals of a split, through the real shell view.
@MainActor final class R24mIntegrationTests: XCTestCase {
    private var dir: URL!
    override func setUp() {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    private func spin(_ seconds: TimeInterval) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    private func mountSplit() throws -> (WindowManager, UIWindow, [UUID]) {
        let wm = WindowManager(storage: dir)
        wm.desk.current = Workspace()
        let a = try XCTUnwrap(wm.open(.terminal))
        let b = try XCTUnwrap(wm.open(.terminal))
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = DesktopHostingController(rootView: ShellView(wm: wm))
        window.makeKeyAndVisible()
        spin(0.8)
        let ids = (wm.desk.current.root?.tiles ?? []).map(\.id)
        XCTAssertEqual(Set(ids), [a, b])
        return (wm, window, ids)
    }

    private func terminals(in window: UIWindow) -> [ShellTerminalView] {
        func all(_ v: UIView) -> [ShellTerminalView] { (v as? ShellTerminalView).map { [$0] } ?? v.subviews.flatMap(all) }
        return all(window).sorted { $0.convert($0.bounds, to: window).minY < $1.convert($1.bounds, to: window).minY }
    }

    /// R24m w-M3/w-N1: a focus move with no explicit claim (dock tap, drag onto a tile) leaves the new terminal holding the
    /// keys, both ways and over repeats; before, the old tile's resign cleared the new one's claim made during it.
    func testFocusMoveBetweenSplitTerminalsKeepsKeys() throws {
        let (wm, window, ids) = try mountSplit()
        defer { window.isHidden = true }
        wm.focusTile(ids[0], claim: true)
        spin(0.5)
        let views = terminals(in: window)
        XCTAssertEqual(views.count, 2)
        func holder() -> Int? { views.firstIndex { $0.isFirstResponder } }
        for round in 0..<3 {
            for target in [1, 0] {
                wm.focusTile(ids[target])
                spin(0.4)
                let current = try XCTUnwrap(holder(), "round \(round) -> tile \(target): no terminal holds the keys")
                XCTAssertTrue(views[current].shellFocused, "the holder handles shell keys")
                XCTAssertEqual(wm.tileResponders.holder(except: UUID()), ids[target], "round \(round): the focused tile holds the keys")
            }
        }
    }

    /// R24m k-N2 guard: keys typed into a 300 KB note before leaving its workspace and within a second of coming back
    /// both reach the editor and the file. (The tester's loss came through the hardware key path; this drives the editor.)
    func testKeysAroundAReturnToABigNoteAreKept() throws {
        let wm = WindowManager(storage: dir)
        let line = "Some **markdown** line with `code` and a [link](x) to make it look real.\n"
        let big = "# Big\n\n" + String(repeating: line, count: 300_000 / line.count)
        let url = NotesStore.url(for: "big300", in: wm.documents)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try big.write(to: url, atomically: true, encoding: .utf8)
        wm.run("ws3"); wm.desk.current = Workspace(); _ = wm.open(.terminal)
        wm.run("ws5"); wm.desk.current = Workspace(); _ = try XCTUnwrap(wm.open(.notes))
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = DesktopHostingController(rootView: ShellView(wm: wm))
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        spin(3)
        func editors(_ v: UIView) -> [NotesEditorView] { (v as? NotesEditorView).map { [$0] } ?? v.subviews.flatMap(editors) }
        let editor = try XCTUnwrap(editors(window).first)
        for gap in [0.3, 1.0] {
            let tag = "G\(Int(gap * 10))"
            editor.insertText(" \(tag)a")
            spin(0.2)
            wm.run("ws3"); spin(1)
            wm.run("ws5"); spin(gap)
            editor.insertText(" \(tag)b")
            // The big note's push (0.35 s) plus the autosave (2 s): polled up to 5 s, not a fixed 2.5 s with 0.15 s spare.
            var disk = ""
            let end = Date().addingTimeInterval(5)
            repeat {
                spin(0.25)
                disk = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
            } while !(disk.contains(" \(tag)a") && disk.contains(" \(tag)b")) && Date() < end
            XCTAssertTrue(editor.text.contains(" \(tag)a") && editor.text.contains(" \(tag)b"), "\(tag): both runs in the editor")
            XCTAssertTrue(disk.contains(" \(tag)a") && disk.contains(" \(tag)b"), "\(tag): both runs saved")
        }
    }
}
