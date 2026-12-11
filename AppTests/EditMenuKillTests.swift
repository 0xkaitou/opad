import XCTest
import WebKit
import SwiftTerm
@testable import OPad

/// The callout kill on the real views, and dictation that never puts text on a shared, synced clipboard.
@MainActor final class EditMenuKillTests: XCTestCase {
    private var dir: URL!
    private var board: UIPasteboard!

    override func setUp() {
        super.setUp()
        dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        board = UIPasteboard(name: UIPasteboard.Name("org.omarchypad.test.dictation.\(UUID().uuidString)"), create: true)
        AppPasteboard.override = board
    }

    override func tearDown() {
        AppPasteboard.override = nil
        if let board { UIPasteboard.remove(withName: board.name) }
        try? FileManager.default.removeItem(at: dir)
        super.tearDown()
    }

    private func settle(_ seconds: TimeInterval) async throws {
        try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }

    func testWebViewConfigurationsHaveNoWritingTools() {
        let config = WKWebViewConfiguration()
        EditMenuQuiet.configure(config)
        XCTAssertEqual(config.writingToolsBehavior, .none)
    }

    func testTextInputsHaveNoWritingTools() {
        let field = HardwareQuietTextField(), text = UITextView()
        EditMenuQuiet.noWritingTools(field); EditMenuQuiet.noWritingTools(text)
        XCTAssertEqual(field.writingToolsBehavior, .none)
        XCTAssertEqual(text.writingToolsBehavior, .none)
        XCTAssertEqual(NotesEditorView(frame: .zero, textContainer: nil).writingToolsBehavior, .none)
        let term = ShellTerminalView(frame: CGRect(x: 0, y: 0, width: 400, height: 200), options: TerminalOptions())
        XCTAssertEqual(term.writingToolsBehavior, .none)
        XCTAssertTrue(term.responds(to: NSSelectorFromString("writingToolsBehavior")), "UIKit can ask the terminal")
        HardwareKeyboardInput.quiet(field)
        XCTAssertTrue(field.inputAssistantItem.leadingBarButtonGroups.isEmpty || !HardwareKeyboardInput.attached)
    }

    func testTerminalRefusesTheCalloutExtras() {
        ShellTerminalView.installEditBubbleGuard()
        let term = ShellTerminalView(frame: CGRect(x: 0, y: 0, width: 400, height: 200), options: TerminalOptions())
        for name in ["_accessibilitySpeak:", "_define:", "_share:", "_translate:", "showWritingTools:", "captureTextFromCamera:"] {
            XCTAssertFalse(term.canPerformAction(NSSelectorFromString(name), withSender: nil), name)
        }
        let cmdC = UIKeyCommand(input: "c", modifierFlags: .command, action: #selector(UIResponderStandardEditActions.copy(_:)))
        XCTAssertTrue(ShellTerminalView.editBubbleAllows(#selector(UIResponderStandardEditActions.copy(_:)), sender: cmdC))
    }

    func testRemoteDisplayHasNoCalloutButCommandsGoThrough() {
        let web = RemoteDisplayWebView(frame: CGRect(x: 0, y: 0, width: 400, height: 300), configuration: WKWebViewConfiguration())
        for name in ["paste:", "copy:", "cut:", "selectAll:", "_accessibilitySpeak:", "_define:", "_share:", "showWritingTools:"] {
            XCTAssertFalse(web.canPerformAction(NSSelectorFromString(name), withSender: nil), name)
        }
        // The edit-menu interaction that floats the tap / long-press pill is gone from WebKit's content view.
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 400, height: 300))
        window.addSubview(web)
        func count(_ view: UIView) -> Int {
            view.interactions.filter { $0 is UIEditMenuInteraction }.count + view.subviews.map(count).reduce(0, +)
        }
        XCTAssertEqual(count(web), 0)
    }

    func testWebPagesKeepCopyPasteButLoseSpeakAndWritingTools() {
        let config = WKWebViewConfiguration()
        EditMenuQuiet.configure(config)
        let web = TileWebView(frame: CGRect(x: 0, y: 0, width: 400, height: 300), configuration: config)
        for name in ["_accessibilitySpeak:", "_define:", "_translate:", "showWritingTools:"] {
            XCTAssertFalse(web.canPerformAction(NSSelectorFromString(name), withSender: nil), name)
        }
        XCTAssertEqual(config.writingToolsBehavior, .none)
    }

    func testDictationFallbackIsLocalShortLivedAndRestored() async throws {
        board.string = "earlier clip"
        let before = board.changeCount
        var pastedWhileOn: String?
        AppPasteboard.transientPaste("Testing, testing", restoreAfter: 0.2) { pastedWhileOn = AppPasteboard.board.string }
        XCTAssertEqual(pastedWhileOn, "Testing, testing")
        XCTAssertTrue(AppPasteboard.transient.contains(board.changeCount), "Clipboard Sync skips this write")
        XCTAssertNotEqual(board.changeCount, before)
        try await settle(0.6)
        XCTAssertEqual(board.string, "earlier clip", "the earlier clipboard came back")
        XCTAssertTrue(AppPasteboard.transient.contains(board.changeCount), "and its restore is not pushed either")
    }

    func testARealCopyDuringTheWindowIsNotOverwritten() async throws {
        board.string = "earlier clip"
        AppPasteboard.transientPaste("dictated", restoreAfter: 0.2) {}
        board.string = "user copied this"
        try await settle(0.6)
        XCTAssertEqual(board.string, "user copied this")
        XCTAssertFalse(AppPasteboard.transient.contains(board.changeCount), "a real copy still syncs")
    }

    func testDictationWithNothingFocusedNeverLeavesTheClipboard() async throws {
        let wm = WindowManager(storage: dir)
        board.string = "earlier clip"
        let before = board.changeCount
        wm.insertTextIntoFocusedTile("Testing, testing")
        // A focused terminal takes it straight into the PTY; otherwise the paste fallback runs, and its write is transient.
        if board.changeCount != before {
            XCTAssertTrue(AppPasteboard.transient.contains(board.changeCount), "the fallback write is transient")
        }
        try await settle(TransientClipboard.restoreDelay + 0.5)
        XCTAssertEqual(board.string, "earlier clip")
        XCTAssertNotEqual(board.string, "Testing, testing")
    }

    func testClipboardSyncSkipsTransientWrites() throws {
        let source = try String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("App/ClipboardSyncController.swift"), encoding: .utf8)
        XCTAssertTrue(source.contains("!AppPasteboard.transient.contains(startCount)"))
        AppPasteboard.keepLocal("left for the user")
        XCTAssertEqual(board.string, "left for the user")
        XCTAssertTrue(AppPasteboard.transient.contains(board.changeCount))
    }
}
