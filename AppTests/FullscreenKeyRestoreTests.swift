import UIKit
import WebKit
import XCTest
@testable import OPad

/// G-k4d2b39f5: after a page's fullscreen video (WebKit's own window) closes, the tablet's shell window is key again
/// and the focused web tile holds the keys, so a chat composer's Enter reaches the page without a tap or an app switch
/// (which Guided Access does not allow).
@MainActor final class FullscreenKeyRestoreTests: XCTestCase {
    private func spin(_ seconds: TimeInterval) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }
    private func until(_ what: String, timeout: TimeInterval = 5, _ condition: () -> Bool) async {
        let end = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > end { XCTFail("timed out waiting for \(what)"); return }
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    private func mount() throws -> (WindowManager, ShellWindow, UIWindowScene) {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("fs-key-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        // The test host's own shell is live and claims the keys for its tiles; one shell on screen, as on the tablet.
        // Afterwards the host's shells come back and whichever window held the keys holds them again, for later tests.
        let hostShells = scene.windows.compactMap { $0 as? ShellWindow }.filter { !$0.isHidden }
        let hostKey = scene.windows.first(where: \.isKeyWindow)
        hostShells.forEach { $0.isHidden = true }
        addTeardownBlock { @MainActor in
            hostShells.forEach { $0.isHidden = false }
            hostKey?.makeKey()
            // Let the restores and refocus calls this test set off run out (two steps each) before the next test.
            RunLoop.main.run(until: Date().addingTimeInterval(0.9))
        }
        let wm = WindowManager(storage: dir)
        let window = ShellWindow(windowScene: scene)
        window.manager = wm
        window.rootViewController = UIViewController()
        window.makeKeyAndVisible()
        wm.sceneWindow = window
        ShellKeyRestore.shared.start()
        spin(0.3)
        return (wm, window, scene)
    }

    /// A stand-in for WebKit's fullscreen player window: takes the keys, then leaves.
    private func player(in scene: UIWindowScene) -> UIWindow {
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIViewController()
        window.windowLevel = .normal + 1
        window.makeKeyAndVisible()
        return window
    }

    func testThePlayerLeavingHandsTheKeyWindowAndTheKeysBackToTheTile() async throws {
        let (wm, shell, scene) = try mount()
        defer { shell.isHidden = true }
        let id = try XCTUnwrap(wm.open(.web, "about:blank"))
        wm.focusTile(id)
        XCTAssertEqual(wm.currentTile?.id, id)
        // The mounted tile views answer the refocus call (TileView, the terminal, Notes) by claiming the keys.
        var claims = 0
        let token = NotificationCenter.default.addObserver(forName: TerminalFocusPolicy.refocusNotification, object: nil,
                                                           queue: .main) { _ in claims += 1 }
        defer { NotificationCenter.default.removeObserver(token) }
        await until("the shell is key") { shell.isKeyWindow }
        XCTAssertTrue(ShellKeyRestore.tabletShell(in: scene) === shell)

        let video = player(in: scene)
        await until("the player is key") { video.isKeyWindow }
        XCTAssertFalse(shell.isKeyWindow, "fullscreen video holds the keys")
        XCTAssertEqual(ShellKeyRestore.restore(scene: scene, leaving: nil, trigger: .resignedKey, refocus: false), .leave,
                       "nothing is taken while the player is still on screen")
        XCTAssertFalse(shell.isKeyWindow)

        claims = 0
        video.isHidden = true
        await until("the shell is key again") { shell.isKeyWindow }
        await until("the tile was asked to take the keys", timeout: 2) { claims > 0 }
        XCTAssertTrue(shell.isKeyWindow, "Return goes to the shell window again, not a gone player window")
        XCTAssertGreaterThan(claims, 0, "the focused web tile takes the keys back without a tap")
    }

    func testAShellLeftUnkeyedIsRekeyedAndRefocusedEvenIfUIKitKeysNothing() throws {
        let (wm, shell, scene) = try mount()
        defer { shell.isHidden = true }
        let video = player(in: scene)
        spin(0.2)
        XCTAssertFalse(shell.isKeyWindow)
        // The player is gone (hidden, as WebKit hides it) but the restore is asked before UIKit re-keys anything.
        XCTAssertEqual(ShellKeyRestore.restore(scene: scene, leaving: ObjectIdentifier(video), trigger: .hidden, refocus: false), .rekeyAndRefocus)
        video.isHidden = true
        spin(0.1)
        XCTAssertTrue(shell.isKeyWindow)
        XCTAssertEqual(ShellKeyRestore.restore(scene: scene, leaving: nil, trigger: .fullscreenEnded, refocus: false), .refocus)
        wm.panel = "Omarchy Menu"
        XCTAssertEqual(ShellKeyRestore.restore(scene: scene, leaving: nil, trigger: .fullscreenEnded, refocus: false), .leave)
    }

    func testATapIntoThePageRekeysAnUnkeyedShell() throws {
        let (wm, shell, scene) = try mount()
        defer { shell.isHidden = true }
        let video = player(in: scene)
        spin(0.2)
        wm.reclaimIfLost(in: shell)
        XCTAssertFalse(shell.isKeyWindow, "a tap never takes the keys from a player still on screen")
        video.isHidden = true
        let other = player(in: scene)  // keyed, then hidden without UIKit re-keying the shell in between
        other.resignKey()
        other.isHidden = true
        shell.resignKey()
        wm.reclaimIfLost(in: shell)
        spin(0.1)
        XCTAssertTrue(shell.isKeyWindow, "a tap into the page re-keys the shell when nothing else holds the keys")
    }

    /// A window torn down while key posts its resign and hidden notes from its own deallocation: the restore never holds
    /// a reference to it (a weak one there aborts the app).
    func testAWindowDeallocatedWhileKeyDoesNotCrashTheRestore() throws {
        let (_, shell, scene) = try mount()
        defer { shell.isHidden = true }
        weak var gone: UIWindow?
        autoreleasepool {
            var video: UIWindow? = player(in: scene)
            gone = video
            spin(0.1)
            video = nil
        }
        spin(0.5)
        XCTAssertNil(gone, "the player window was torn down")
        XCTAssertTrue(shell.isKeyWindow, "and the shell has the keys back")
    }

    func testKeyboardAndTextEffectsWindowsNeverTriggerARestore() {
        XCTAssertFalse(SightWindowFilter.isSystem(className: "UIWindow"))
        XCTAssertTrue(SightWindowFilter.isSystem(className: "UIRemoteKeyboardWindow"))
        XCTAssertTrue(SightWindowFilter.isSystem(className: "UITextEffectsWindow"))
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        XCTAssertNotNil(scene)
        if let scene { XCTAssertFalse(ShellKeyRestore.counts(ShellWindow(windowScene: scene)), "the shell's own window never counts") }
    }

    /// Element fullscreen (WebKit's own window, `fullscreenState`) ending hands the keys back to the page.
    func testElementFullscreenEndingRestoresTheShellAndThePageKeys() async throws {
        let (_, shell, _) = try mount()
        defer { shell.isHidden = true }
        let config = WKWebViewConfiguration()
        config.preferences.isElementFullscreenEnabled = true
        let web = TileWebView(frame: CGRect(x: 0, y: 0, width: 400, height: 300), configuration: config)
        shell.addSubview(web)
        WebFullscreenExit.shared.register(web)
        web.loadHTMLString("<html><body><div id=d style='width:200px;height:100px;background:#333'></div></body></html>",
                           baseURL: URL(string: "https://video.example.com/"))
        await until("the page loaded", timeout: 10) { !web.isLoading && web.url != nil }
        _ = try? await web.evaluateJavaScript("document.getElementById('d').requestFullscreen(); 0")
        await until("fullscreen", timeout: 5) { web.fullscreenState == .inFullscreen }
        guard web.fullscreenState == .inFullscreen else { throw XCTSkip("element fullscreen did not start in this simulator") }
        _ = try? await web.evaluateJavaScript("document.exitFullscreen(); 0")
        await until("fullscreen ended", timeout: 5) { web.fullscreenState == .notInFullscreen }
        await until("the shell is key", timeout: 2) { shell.isKeyWindow }
        XCTAssertTrue(shell.isKeyWindow)
    }
}
