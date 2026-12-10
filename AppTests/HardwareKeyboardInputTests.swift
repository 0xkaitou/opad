import XCTest
import UIKit
import SwiftTerm
@testable import OPad

@MainActor final class HardwareKeyboardInputTests: XCTestCase {
    /// R24l k-M3: suppress only quiets the responder; no dynamic subclass (its inputView hook cost thousands of extra
    /// text-input sessions).
    func testSuppressQuietsWithoutASubclass() {
        let first = UITextView()
        HardwareKeyboardInput.suppress(first)
        HardwareKeyboardInput.suppress(first)
        XCTAssertTrue(type(of: first) == UITextView.self, "the class is left alone")
        first.text = "still a text view"
        XCTAssertEqual(first.text, "still a text view")
    }

    /// A mounted `.hardwareKeyboardQuiet()` field only quiets responders in its own window (not a tile window's field).
    func testQuietScopeIsLimitedToTheAnchorWindow() throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let a = UIWindow(windowScene: scene), b = UIWindow(windowScene: scene)
        let anchor = UIView(), mine = UITextField(), other = UITextField()
        a.addSubview(anchor); a.addSubview(mine); b.addSubview(other)
        XCTAssertTrue(HardwareKeyboardInput.sameWindow(mine, as: anchor))
        XCTAssertFalse(HardwareKeyboardInput.sameWindow(other, as: anchor))
        XCTAssertFalse(HardwareKeyboardInput.sameWindow(mine, as: UIView()), "unwindowed anchor matches nothing")
        XCTAssertTrue(HardwareKeyboardInput.sameWindow(UIResponder(), as: anchor), "non-view responders pass")
    }
}


/// H2: quiet text fields everywhere, terminal edit bubble suppressed, power/audio chrome wiring.
@MainActor final class H2PowerChromeAppTests: XCTestCase {
    private static let appDirectory = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("App")

    /// Every SwiftUI TextField / SecureField in App/ carries `.hardwareKeyboardQuiet()` in its own modifier chain (the
    /// text up to the next field or 3 lines on), so the iPadOS "[ A ]" pill never shows with a Magic Keyboard.
    func testEverySwiftUITextFieldIsHardwareKeyboardQuiet() throws {
        let files = try FileManager.default.contentsOfDirectory(at: Self.appDirectory, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "swift" }
        XCTAssertGreaterThan(files.count, 20, "reads the App sources")
        let field = try NSRegularExpression(pattern: #"\b(TextField|SecureField)\("#)
        var checked = 0, loud: [String] = []
        for file in files {
            let source = try String(contentsOf: file, encoding: .utf8)
            let ns = source as NSString
            let matches = field.matches(in: source, range: NSRange(location: 0, length: ns.length))
            for (i, match) in matches.enumerated() {
                let end = i + 1 < matches.count ? matches[i + 1].range.location : ns.length
                var chain = ns.substring(with: NSRange(location: match.range.location, length: end - match.range.location))
                chain = chain.components(separatedBy: "\n").prefix(4).joined(separator: "\n")
                checked += 1
                if !chain.contains(".hardwareKeyboardQuiet()") {
                    let line = ns.substring(to: match.range.location).components(separatedBy: "\n").count
                    loud.append("\(file.lastPathComponent):\(line)")
                }
            }
        }
        // R24f: the console Filter is a ChromeTextInput now (a HardwareQuietTextField), so it left this SwiftUI count.
        XCTAssertGreaterThanOrEqual(checked, 18, "found the Settings, Tailscale, calendar and Wi-Fi fields")
        let console = try String(contentsOf: Self.appDirectory.appendingPathComponent("WebConsole.swift"), encoding: .utf8)
        XCTAssertTrue(console.contains("ChromeTextInput(placeholder:\"Filter\""), "the console Filter stays a quiet UIKit field")
        XCTAssertEqual(loud, [], "fields without .hardwareKeyboardQuiet()")
    }

    func testTerminalRefusesEditBubbleButKeepsCommandCopyPaste() {
        ShellTerminalView.installEditBubbleGuard()  // as on first window attach / session creation
        let term = ShellTerminalView(frame: CGRect(x: 0, y: 0, width: 400, height: 200), options: TerminalOptions())
        let copy = #selector(UIResponderStandardEditActions.copy(_:)), paste = #selector(UIResponderStandardEditActions.paste(_:))
        let selectAll = #selector(UIResponderStandardEditActions.selectAll(_:))
        let cmdV = UIKeyCommand(input: "v", modifierFlags: .command, action: paste)
        let cmdA = UIKeyCommand(input: "a", modifierFlags: .command, action: selectAll)
        // Bubble path (UIMenuController / edit menu: no command sender): nothing to list, so no bubble.
        for action in [copy, paste, selectAll, #selector(UIResponderStandardEditActions.select(_:))] {
            XCTAssertFalse(term.canPerformAction(action, withSender: nil))
            XCTAssertFalse(term.canPerformAction(action, withSender: UIMenuController.shared))
        }
        // Hardware Cmd+V / Cmd+A (and menu-bar Edit items) still validate.
        XCTAssertTrue(term.canPerformAction(paste, withSender: cmdV))
        XCTAssertTrue(term.canPerformAction(selectAll, withSender: cmdA))
        XCTAssertTrue(ShellTerminalView.editBubbleAllows(#selector(UIResponder.becomeFirstResponder), sender: nil), "other actions untouched")
        XCTAssertTrue(term.keyCommands?.contains { $0.input == "c" && $0.modifierFlags == .command && $0.action == copy } ?? false)
        XCTAssertTrue(term.keyCommands?.contains { $0.input == "v" && $0.modifierFlags == .command && $0.action == paste } ?? false)
    }

    /// SwiftTerm's double-tap path ends in `showStandardContextMenu`'s presenter. A plain SwiftTerm view shows the stock
    /// bubble in this window (control), the OPad terminal does not.
    func testTerminalDoubleTapMenuNeverPresents() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        defer { UIMenuController.shared.hideMenu(); window.isHidden = true; previous?.makeKey() }
        let host = UIViewController()
        window.rootViewController = host
        window.makeKeyAndVisible()

        let plain = TerminalView(frame: CGRect(x: 0, y: 0, width: 400, height: 200), options: TerminalOptions())
        host.view.addSubview(plain)
        plain.feed(text: "hello world\r\n")
        plain.showStandardContextMenu(at: CGPoint(x: 10, y: 5))
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertTrue(UIMenuController.shared.isMenuVisible, "control: stock SwiftTerm presents the bubble here")
        UIMenuController.shared.hideMenu()
        plain.removeFromSuperview()
        try await Task.sleep(for: .milliseconds(300))

        let term = ShellTerminalView(frame: CGRect(x: 0, y: 0, width: 400, height: 200), options: TerminalOptions())
        host.view.addSubview(term)
        term.feed(text: "hello world\r\n")
        term.showStandardContextMenu(at: CGPoint(x: 10, y: 5))
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertFalse(UIMenuController.shared.isMenuVisible, "the stock Copy/Paste bubble stays hidden")
    }

    func testCompactToggleSwitchMatchesUpstreamGeometry() {
        let stock = StockToggleSwitch.geometry(trackHeight: 22)
        XCTAssertEqual(stock.width, 42); XCTAssertEqual(stock.inset, 3); XCTAssertEqual(stock.knob, 16)
        let compact = StockToggleSwitch.geometry(trackHeight: 13)
        XCTAssertEqual(compact.width, 25); XCTAssertEqual(compact.inset, 2); XCTAssertEqual(compact.knob, 9)
    }

    func testBarAudioMuteAndScrollUpdateSharedState() {
        let mute = AudioMute.shared
        if mute.muted { mute.toggle(current: 0) }
        mute.toggle(current: 0.6)
        XCTAssertTrue(mute.muted)
        XCTAssertEqual(mute.state.restore, 0.6)
        // A scroll while muted steps from the restore level and unmutes.
        let up = mute.scroll(steps: 1, current: 0, now: Date(timeIntervalSince1970: 1000))
        XCTAssertEqual(up, 0.65, accuracy: 1e-9)
        XCTAssertFalse(mute.muted)
        // A quick second notch steps from the level just applied, not a stale session reading.
        XCTAssertEqual(mute.scroll(steps: -2, current: 0.2, now: Date(timeIntervalSince1970: 1000.3)), 0.55, accuracy: 1e-9)
        XCTAssertEqual(mute.scroll(steps: 1, current: 0.2, now: Date(timeIntervalSince1970: 1005)), 0.25, accuracy: 1e-9)
    }

    func testBarScrollShowsVolumeOSD() {
        let wm = WindowManager(storage: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        wm.showOSD(BarVolume.scrollOSD(volume: 0.45))
        XCTAssertEqual(wm.osd.content?.label, "45%")
        XCTAssertEqual(wm.osd.content?.progress ?? -1, 0.45, accuracy: 1e-9)
    }
}
