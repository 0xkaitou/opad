import UIKit
import WebKit
import XCTest
@testable import OPad

/// G-kce4059eb: with a hardware keyboard attached, a focused field inside a web page floats no iPadOS keyboard pill,
/// shortcut bar or accessory, has no Writing Tools and no Speak / Look Up / Translate in its callout, across a hop
/// away and back and an app wake. Checked on WebKit's own editing view (the real first responder), not the web view.
@MainActor final class WebFieldKeyboardPillTests: XCTestCase {
    private func wait(_ seconds: TimeInterval) async { try? await Task.sleep(for: .milliseconds(Int(seconds * 1000))) }
    private func until(_ timeout: TimeInterval = 5, _ check: () -> Bool) async {
        let end = Date().addingTimeInterval(timeout)
        while !check() && Date() < end { await wait(0.02) }
    }
    private func firstResponder(in view: UIView) -> UIView? {
        if view.isFirstResponder { return view }
        for sub in view.subviews { if let found = firstResponder(in: sub) { return found } }
        return nil
    }

    private let chat = """
    <html><body style="margin:0"><textarea id=t placeholder="Type or paste an image..." style="width:300px;height:80px">\
    </textarea><input id=i type=text style="width:300px"></body></html>
    """

    private func makeTile() -> (TileWebView, WKWebViewConfiguration) {
        let config = WKWebViewConfiguration()
        EditMenuQuiet.configure(config)
        config.defaultWebpagePreferences.preferredContentMode = .desktop
        return (TileWebView(frame: CGRect(x: 0, y: 0, width: 400, height: 300), configuration: config), config)
    }

    /// Focus `id` in the page and return WebKit's editing view once it holds the keys.
    private func focus(_ id: String, in web: TileWebView) async throws -> UIView {
        _ = web.becomeFirstResponder()
        _ = try? await web.evaluateJavaScript("document.getElementById('\(id)').focus(); 0")
        await until { (firstResponder(in: web)).map { $0 !== web } ?? false }
        let active = try await web.evaluateJavaScript("document.activeElement && document.activeElement.id") as? String
        XCTAssertEqual(active, id, "the page field has the focus")
        return try XCTUnwrap(firstResponder(in: web), "WebKit's editing view holds the keys")
    }

    private func assertQuiet(_ responder: UIView, _ web: TileWebView, _ step: String,
                             file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertFalse(responder === web, "\(step): the editing view, not the web view, is asked", file: file, line: line)
        XCTAssertTrue(responder.inputView === web.quietInputView,
                      "\(step): the editing view answers the empty keyboard view (no floating pill)", file: file, line: line)
        XCTAssertNil(responder.inputAccessoryView, "\(step): no accessory bar", file: file, line: line)
        XCTAssertTrue(responder.inputAssistantItem.leadingBarButtonGroups.isEmpty, "\(step): no leading shortcuts", file: file, line: line)
        XCTAssertTrue(responder.inputAssistantItem.trailingBarButtonGroups.isEmpty, "\(step): no trailing shortcuts", file: file, line: line)
        for name in ["_speak:", "_define:", "_lookup:", "_translate:", "_share:", "showWritingTools:", "_showWritingTools:",
                     "_startSpeaking:"] {
            XCTAssertFalse(responder.canPerformAction(NSSelectorFromString(name), withSender: nil),
                           "\(step): the callout offers no \(name)", file: file, line: line)
        }
    }

    func testAFocusedChatFieldFloatsNoKeyboardPillAcrossAHopAndAWake() async throws {
        guard let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene else { throw XCTSkip("no scene") }
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIViewController()
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        let (web, config) = makeTile()
        XCTAssertEqual(config.writingToolsBehavior, .none)
        XCTAssertNil(web.focusEffect, "no focus ring around the page")
        window.addSubview(web)
        web.setHardwareKeyboard(true)
        web.loadHTMLString(chat, baseURL: URL(string: "https://chat.example.com/"))
        await until(10) { !web.isLoading && web.url != nil }

        var keyboardHeights: [CGFloat] = []
        let observer = NotificationCenter.default.addObserver(forName: UIResponder.keyboardWillChangeFrameNotification,
                                                              object: nil, queue: .main) { note in
            guard let end = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return }
            MainActor.assumeIsolated { keyboardHeights.append(end.intersection(window.bounds).height) }
        }
        defer { NotificationCenter.default.removeObserver(observer) }

        let editing = try await focus("t", in: web)
        assertQuiet(editing, web, "first focus")

        // A workspace switch away (the tile leaves the window, another view takes the keys) and back.
        let other = UITextView(frame: CGRect(x: 0, y: 320, width: 200, height: 60))
        window.addSubview(other)
        _ = other.becomeFirstResponder()
        web.removeFromSuperview()
        await wait(0.2)
        window.addSubview(web)
        let back = try await focus("t", in: web)
        assertQuiet(back, web, "back on the workspace")

        // Another field on the same page.
        let input = try await focus("i", in: web)
        assertQuiet(input, web, "the next field")

        // The app wakes before GameController reports the keyboard again: the quiet must hold.
        NotificationCenter.default.post(name: UIApplication.didBecomeActiveNotification, object: UIApplication.shared)
        await wait(0.1)
        let woke = try await focus("t", in: web)
        assertQuiet(woke, web, "after a wake")

        await wait(0.3)
        let shown = keyboardHeights.max() ?? 0
        print("G-kce4059eb keyboard frame heights:", keyboardHeights)
        XCTAssertLessThan(shown, 1, "no system keyboard, pill or shortcut bar rose over the page")
        other.removeFromSuperview()
    }

    func testWithoutAHardwareKeyboardTheOnScreenKeyboardIsUntouched() async throws {
        let saved = HardwareKeyboardInput.probe
        HardwareKeyboardInput.probe = { false }
        defer { HardwareKeyboardInput.probe = saved }
        let (web, _) = makeTile()
        web.setHardwareKeyboard(false)
        XCTAssertNil(web.inputView, "a detached iPad keeps WebKit's own keyboard")
        web.setHardwareKeyboard(true)
        XCTAssertTrue(web.inputView === web.quietInputView)
    }

    private func window() throws -> UIWindow {
        guard let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene else { throw XCTSkip("no scene") }
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIViewController()
        window.makeKeyAndVisible()
        return window
    }

    /// A chat composer's textarea: after a wake the tile's cached keyboard flag can be stale (false) while the
    /// keyboard is still attached and GameController never reports it again. The field must still be quiet, in the
    /// page, inside a same-origin frame, and in a freshly loaded document.
    func testATextareaComposerStaysQuietWithAStaleFlagInAFrameAndAfterAReload() async throws {
        let saved = HardwareKeyboardInput.probe
        HardwareKeyboardInput.probe = { true }
        defer { HardwareKeyboardInput.probe = saved }
        let window = try window()
        defer { window.isHidden = true }
        let (web, _) = makeTile()
        window.addSubview(web)
        web.setHardwareKeyboard(false)
        XCTAssertTrue(web.keyboardAttached, "a keyboard GameController sees now counts, whatever the cached flag says")

        web.loadHTMLString(chat, baseURL: URL(string: "https://chat.example.com/"))
        await until(10) { !web.isLoading && web.url != nil }
        assertQuiet(try await focus("t", in: web), web, "stale flag, page textarea")

        let framed = """
        <html><body style="margin:0"><iframe id=f style="width:380px;height:200px;border:0" srcdoc="<textarea id=t \
        placeholder='Write a message'></textarea>"></iframe></body></html>
        """
        web.loadHTMLString(framed, baseURL: URL(string: "https://chat.example.com/"))
        await until(10) { !web.isLoading }
        for _ in 0..<50 {
            let ready = try? await web.evaluateJavaScript(
                "!!document.getElementById('f').contentDocument.getElementById('t')") as? Bool
            if ready == true { break }
            await wait(0.1)
        }
        _ = web.becomeFirstResponder()
        _ = try? await web.evaluateJavaScript("document.getElementById('f').contentDocument.getElementById('t').focus(); 0")
        await until { (firstResponder(in: web)).map { $0 !== web } ?? false }
        let inFrame = try await web.evaluateJavaScript(
            "document.getElementById('f').contentDocument.activeElement.id") as? String
        XCTAssertEqual(inFrame, "t", "the framed textarea has the focus")
        assertQuiet(try XCTUnwrap(firstResponder(in: web)), web, "textarea in a frame")

        web.loadHTMLString(chat, baseURL: URL(string: "https://chat.example.com/"))
        await until(10) { !web.isLoading }
        await wait(0.2)
        assertQuiet(try await focus("t", in: web), web, "a freshly loaded document")
    }

    /// P1-5: the iPad wakes with a page textarea already focused and GameController reports the keyboard only after the
    /// old 2 s rule had believed it gone, with no connect. The pill already floating must drop: the editing view
    /// reloads its input views once, and later keyboard-shows do not reload again.
    func testAKeyboardReportedLateAfterAWakeDropsThePillOnTheFocusedTextarea() async throws {
        let saved = HardwareKeyboardInput.probe
        var seen = false
        HardwareKeyboardInput.probe = { seen }
        defer { HardwareKeyboardInput.probe = saved }
        let window = try window()
        defer { window.isHidden = true }
        let (web, _) = makeTile()
        window.addSubview(web)
        web.setHardwareKeyboard(false)
        web.loadHTMLString(chat, baseURL: URL(string: "https://chat.example.com/"))
        await until(10) { !web.isLoading && web.url != nil }
        let editing = try await focus("t", in: web)
        XCTAssertFalse(editing.inputView === web.quietInputView, "no keyboard seen yet: the pill can float")
        let before = web.inputViewReloads

        NotificationCenter.default.post(name: UIApplication.didBecomeActiveNotification, object: UIApplication.shared)
        await wait(2.3)
        XCTAssertEqual(web.inputViewReloads, before, "nothing to drop while no keyboard is seen")
        seen = true
        await until(4) { web.inputViewReloads > before }
        XCTAssertEqual(web.inputViewReloads, before + 1, "the late keyboard reloads the focused field once")
        let responder = try XCTUnwrap(firstResponder(in: web))
        XCTAssertTrue(responder === editing, "the same textarea keeps the focus")
        assertQuiet(responder, web, "after a late keyboard")
        NotificationCenter.default.post(name: UIResponder.keyboardWillShowNotification, object: nil)
        await wait(0.1)
        XCTAssertEqual(web.inputViewReloads, before + 1, "one reload per wake, not one per keyboard-show")
    }

    /// P1-5: the remote display's input bridge gets the same quiet: assistant bars cleared on keyboard-show, and a
    /// keyboard seen after a wake reloads the focused editing view once.
    func testTheRemoteDisplayQuietsItsEditingViewOnKeyboardShowAndAfterAWake() async throws {
        let saved = HardwareKeyboardInput.probe
        var seen = true
        HardwareKeyboardInput.probe = { seen }
        defer { HardwareKeyboardInput.probe = saved }
        let window = try window()
        defer { window.isHidden = true }
        let config = WKWebViewConfiguration()
        EditMenuQuiet.configure(config)
        let remote = RemoteDisplayWebView(frame: CGRect(x: 0, y: 0, width: 400, height: 300), configuration: config)
        window.addSubview(remote)
        remote.loadHTMLString(chat, baseURL: URL(string: "http://127.0.0.1/"))
        await until(10) { !remote.isLoading && remote.url != nil }
        _ = remote.becomeFirstResponder()
        _ = try? await remote.evaluateJavaScript("document.getElementById('t').focus(); 0")
        await until { (firstResponder(in: remote)).map { $0 !== remote } ?? false }
        let editing = try XCTUnwrap(firstResponder(in: remote))
        XCTAssertFalse(editing === remote, "the stream's editing view holds the keys")

        editing.inputAssistantItem.leadingBarButtonGroups = [UIBarButtonItemGroup(barButtonItems: [UIBarButtonItem()], representativeItem: nil)]
        NotificationCenter.default.post(name: UIResponder.keyboardWillShowNotification, object: nil)
        XCTAssertTrue(editing.inputAssistantItem.leadingBarButtonGroups.isEmpty, "keyboard-show clears the shortcut bar")
        XCTAssertTrue(editing.inputAssistantItem.trailingBarButtonGroups.isEmpty)
        XCTAssertTrue(editing.inputView === remote.quietInputView, "the editing view answers the empty keyboard view")

        remote.setHardwareKeyboard(true)
        let before = remote.inputViewReloads
        seen = false
        NotificationCenter.default.post(name: UIApplication.didBecomeActiveNotification, object: UIApplication.shared)
        seen = true
        NotificationCenter.default.post(name: UIResponder.keyboardWillShowNotification, object: nil)
        XCTAssertEqual(remote.inputViewReloads, before + 1, "a keyboard seen after the wake reloads the field once")
        await wait(0.6)
        XCTAssertEqual(remote.inputViewReloads, before + 1, "the wake probes do not reload it again")
    }
}
