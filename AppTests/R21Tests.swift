import XCTest
@testable import OPad

@MainActor
final class R21Tests: XCTestCase {
    private func storage() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString) }

    func testCalendarSharesTheSingleBarPanelSlot() {
        let wm = WindowManager(storage: storage())
        wm.run("Bar Audio")
        wm.run(BarPanelKind.calendar.rawValue)
        XCTAssertEqual(wm.panel, "Bar Calendar", "clicking the clock switches straight from Audio, never stacks")
        wm.run(BarPanelKind.calendar.rawValue)
        XCTAssertNil(wm.panel, "a second tap closes")
        wm.run(BarPanelKind.calendar.rawValue)
        wm.run("escape")
        XCTAssertNil(wm.panel, "Esc closes")
    }

    func testCalendarKeysFlowThroughTheSharedHandler() {
        XCTAssertEqual(ShellWindow.barPanelKey(.keyboardOpenBracket, []), .prevMonth)
        XCTAssertEqual(ShellWindow.barPanelKey(.keyboardCloseBracket, []), .nextMonth)
        XCTAssertEqual(ShellWindow.barPanelKey(.keyboardOpenBracket, .shift), .prevYear)
        XCTAssertEqual(ShellWindow.barPanelKey(.keyboardCloseBracket, .shift), .nextYear)
        XCTAssertEqual(ShellWindow.barPanelKey(.keyboardT, []), .today)
        XCTAssertEqual(ShellWindow.barPanelKey(.keyboardW, []), .weekStart)
    }

    func testClipboardAndEmojiPasteReachTheTerminalWhileThePanelIsStillOpen() throws {
        let wm = WindowManager(storage: storage())
        wm.open(.terminal)
        let tile = try XCTUnwrap(wm.currentTile)
        let session = TerminalSession()
        // The view model's updateUIView runs with focused == false while a panel is open.
        session.quickInputTile = TerminalFocusPolicy.quickInputOwner(tileID: tile.id, focused: false)
        wm.run("Clipboard")
        XCTAssertEqual(wm.panel, "Clipboard")
        var seen: Data?
        let token = NotificationCenter.default.addObserver(forName: Notification.Name("opad.quickTerminalInput"), object: nil, queue: nil) { seen = session.acceptedQuickInput($0) }
        defer { NotificationCenter.default.removeObserver(token) }
        wm.pasteTextIntoFocusedTile("clip-entry")
        XCTAssertEqual(seen, Data("clip-entry".utf8))
        wm.run("Emojis")
        wm.pasteTextIntoFocusedTile("😀")
        XCTAssertEqual(seen, Data("😀".utf8))
    }

    func testSplashHidingReassertsTerminalFocus() {
        let refocus = expectation(forNotification: TerminalFocusPolicy.refocusNotification, object: nil)
        ShellLaunch().hideSplash()
        wait(for: [refocus], timeout: 1)
    }

    func testMuteStateIsSharedWithTheBarIcon() {
        let mute = AudioMute.shared
        mute.clear()
        XCTAssertFalse(mute.muted)
        XCTAssertNotEqual(BarGlyph.volume(level: 0.5, muted: true), BarGlyph.volume(level: 0.5, muted: false))
    }

    func testClipboardEscapeClearsBeforeClosing() {
        XCTAssertEqual(ShellWindow.escapeAction(panel: "Clipboard"), "modal-escape")
        XCTAssertEqual(ShellWindow.escapeAction(panel: "Bar Calendar"), "escape")
    }

    func testFocusFollowsMenuInputMode() {
        // Pickers opened from the Omarchy Menu inherit its input mode instead of falling back to touch.
        let wm = WindowManager(storage: storage())
        wm.run("Omarchy Menu", hardware: true)
        XCTAssertTrue(wm.hardwarePanel)
    }

    func testTabLeavesCalendarLikeTheOtherBarPanels() {
        XCTAssertEqual(ShellWindow.barPanelKey(.keyboardTab, []), .nextPanel)
        XCTAssertEqual(ShellWindow.barPanelKey(.keyboardTab, .shift), .previousPanel)
        XCTAssertEqual(BarPanelKind.calendar.cycled(1), .audio)
        XCTAssertEqual(BarPanelKind.calendar.cycled(-1), .power)
    }
}

import WebKit

@MainActor
final class WebFullscreenExitScriptTests: XCTestCase {
    private func run(_ script: String, in web: WKWebView) async throws -> Any? {
        try await web.evaluateJavaScript(script)
    }

    /// Wait for didFinish instead of a fixed sleep (a loaded host made the 500 ms guess flaky).
    private final class LoadWaiter: NSObject, WKNavigationDelegate {
        var continuation: CheckedContinuation<Void, Error>?
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { continuation?.resume(); continuation = nil }
        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { continuation?.resume(throwing: error); continuation = nil }
    }
    private static func load(_ html: String, in web: WKWebView) async throws {
        let waiter = LoadWaiter()
        web.navigationDelegate = waiter
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            waiter.continuation = c
            web.loadHTMLString(html, baseURL: nil)
        }
        web.navigationDelegate = nil
    }

    func testExitScriptCallsStandardAndWebkitExitAndIsNoOpOtherwise() async throws {
        let web = WKWebView(frame: .zero)
        try await Self.load("<html><body><video id=v></video></body></html>", in: web)
        // Not fullscreen: no throw, returns true.
        let idle = try await run(WebFullscreenEscape.exitScript, in: web) as? Bool
        XCTAssertEqual(idle, true)
        // Standard API.
        _ = try await run("window.__n=0;Object.defineProperty(document,'fullscreenElement',{value:document.body,configurable:true});document.exitFullscreen=function(){window.__n+=1};;0", in: web)
        let standard = try await run(WebFullscreenEscape.exitScript, in: web) as? Bool
        let n1 = try await run("window.__n", in: web) as? Int
        XCTAssertEqual(standard, true); XCTAssertEqual(n1, 1)
        // webkit-prefixed only.
        _ = try await run("document.exitFullscreen=undefined;Object.defineProperty(document,'webkitFullscreenElement',{value:document.body,configurable:true});document.webkitExitFullscreen=function(){window.__n+=10};;0", in: web)
        let prefixed = try await run(WebFullscreenEscape.exitScript, in: web) as? Bool
        let n2 = try await run("window.__n", in: web) as? Int
        XCTAssertEqual(prefixed, true); XCTAssertEqual(n2, 11)
        // Fullscreen <video> fallback (the prefixed element exit runs again too).
        _ = try await run("var v=document.getElementById('v');Object.defineProperty(v,'webkitDisplayingFullscreen',{value:true});v.webkitExitFullscreen=function(){window.__n+=100};;0", in: web)
        _ = try await run(WebFullscreenEscape.exitScript, in: web)
        let n3 = try await run("window.__n", in: web) as? Int
        XCTAssertEqual(n3, 121)
    }

    func testRegistryReportsNoActiveWebWhenNothingIsFullscreen() {
        let web = WKWebView(frame: .zero)
        WebFullscreenExit.shared.register(web)
        XCTAssertNil(WebFullscreenExit.shared.activeWeb)
        XCTAssertFalse(WebFullscreenExit.shared.exitActiveIfAny())
    }
}

/// R22 shell polish: welcome toasts, cheat-sheet chords, Clipboard input and backdrop.
@MainActor
final class R22ShellPolishTests: XCTestCase {
    private func storage() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString) }

    /// C2: persistent (welcome) toasts outlive the expiry timer; ordinary ones still go.
    func testPersistentToastsDoNotExpire() async throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "r22-toasts-\(UUID().uuidString)"))
        let center = NotificationCenterController(defaults: defaults, lifetime: 0.1)
        let sticky = center.post(title: "Try a different theme", action: "Themes", persistent: true)
        let plain = center.post(title: "Copied")
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertEqual(center.state.visible.map(\.id), [sticky.id])
        XCTAssertFalse(center.state.visible.contains { $0.id == plain.id })
        center.dismiss(id: sticky.id)
        XCTAssertTrue(center.state.visible.isEmpty)
    }

    /// C3: tapping a welcome toast dismisses it and opens its target through the palette's `run` path.
    func testTappingAWelcomeToastOpensItsTarget() throws {
        for (toast, panel) in zip(FirstRunToasts.all, ["Themes", "Keybindings"]) {
            let wm = WindowManager(storage: storage())
            let posted = wm.notifications.post(title: toast.title, body: toast.body, replaceKey: toast.key, glyph: toast.glyph,
                                               action: toast.action, persistent: true)
            XCTAssertTrue(posted.persistent)
            wm.selectToast(posted)
            XCTAssertEqual(wm.panel, panel, toast.title)
            XCTAssertFalse(wm.notifications.state.visible.contains { $0.id == posted.id }, "the tap dismisses it")
        }
        let wm = WindowManager(storage: storage())
        let plain = wm.notifications.post(title: "Bell")
        wm.selectToast(plain)
        XCTAssertNil(wm.panel, "a toast with no action only dismisses")
    }

    /// A5: every chord hint on the palette/cheat-sheet rows is a real binding for that action.
    func testPaletteHintsMatchTheBindingTable() {
        var checked = 0
        for verb in ShellPanel.verbs where !verb.hint.isEmpty && verb.action != "voice-dictation" {
            let hints = BindingKey.all.filter { $0.action == verb.action }.map { $0.hint(leader: .option) }
            XCTAssertTrue(hints.contains(verb.hint), "\(verb.title): \(verb.hint) not in \(hints)")
            checked += 1
        }
        XCTAssertGreaterThan(checked, 25)
        XCTAssertEqual(ShellPanel.verbs.first { $0.action == "monocle" }?.hint, "⌥ ⌃ F")
        XCTAssertEqual(ShellPanel.verbs.first { $0.action == "fullscreen" }?.hint, "⌥ F")
    }

    /// C4: Clipboard opened from its chord keeps the hardware-quiet search (no iOS keyboard), like the pickers.
    func testClipboardFromAChordIsAHardwarePanel() {
        let wm = WindowManager(storage: storage())
        wm.run("Clipboard", hardware: true)
        XCTAssertEqual(wm.panel, "Clipboard")
        XCTAssertTrue(wm.hardwarePanel)
        wm.dismiss()
        wm.run("Clipboard", hardware: false)
        XCTAssertFalse(wm.hardwarePanel, "opened by touch: the field waits for a tap")
    }

    /// C5: the Clipboard's tap-to-close area stops under the bar, and a bar icon swaps straight to its panel.
    func testClipboardBackdropLeavesTheBarLive() {
        let size = CGSize(width: 1180, height: 820)
        let rect = ClipboardModalView.dismissRect(in: size, barHidden: false)
        XCTAssertEqual(rect.minY, ShellGeometry.waybarHeight)
        XCTAssertEqual(rect.maxY, size.height)
        XCTAssertEqual(ClipboardModalView.dismissRect(in: size, barHidden: true), CGRect(origin: .zero, size: size))
        let wm = WindowManager(storage: storage())
        wm.run("Clipboard")
        wm.run(BarPanelKind.audio.rawValue)
        XCTAssertEqual(wm.panel, BarPanelKind.audio.rawValue, "one tap on the bar icon opens Audio")
    }
}

@MainActor
final class HomeIndicatorTests: XCTestCase {
    func testDesktopRootHidesTheHomeIndicatorAndNeverDefersTheBottomEdge() {
        let wm = WindowManager(storage: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        let root = DesktopHostingController(rootView: ShellView(wm: wm))
        XCTAssertTrue(root.prefersHomeIndicatorAutoHidden)
        XCTAssertFalse(root.preferredScreenEdgesDeferringSystemGestures.contains(.bottom), "a deferred bottom edge pins the pill visible")
        XCTAssertEqual(root.preferredScreenEdgesDeferringSystemGestures, [.top, .left, .right])
        XCTAssertNil(root.childForHomeIndicatorAutoHidden, "the root's answer must win over any hosted child")
    }

    /// Both window roots (the launch ShellController and the hosted desktop) give the KioskChrome answer, and no hosted,
    /// representable or overlay child can take the home-indicator, edge or status-bar answer away from them.
    func testEveryShellRootHoldsKioskChromeInAWindow() {
        let wm = WindowManager(storage: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        let roots: [UIViewController] = [ShellController(wm), DesktopHostingController(rootView: ShellView(wm: wm))]
        for root in roots {
            let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 1180, height: 820))
            window.rootViewController = root
            window.makeKeyAndVisible()
            let child = UIViewController()
            root.addChild(child); root.view.addSubview(child.view); child.didMove(toParent: root)
            NotificationCenter.default.post(name: UIAccessibility.guidedAccessStatusDidChangeNotification, object: nil)
            let name = String(describing: type(of: root))
            XCTAssertTrue(root.prefersHomeIndicatorAutoHidden, name)
            XCTAssertTrue(root.prefersStatusBarHidden, name)
            XCTAssertEqual(root.preferredScreenEdgesDeferringSystemGestures, KioskChrome.deferredEdges, name)
            XCTAssertFalse(root.preferredScreenEdgesDeferringSystemGestures.contains(.bottom), name)
            XCTAssertNil(root.childForHomeIndicatorAutoHidden, name)
            XCTAssertNil(root.childForScreenEdgesDeferringSystemGestures, name)
            XCTAssertNil(root.childForStatusBarHidden, name)
            window.isHidden = true
        }
    }
}
