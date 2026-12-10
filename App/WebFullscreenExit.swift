import GameController
import UIKit
import WebKit

/// Exits WebKit's HTML5 / media fullscreen on Esc or grave-as-Escape. WebKit shows fullscreen in its own window, so the shell's key
/// routing never receives the key; `ShellApplication.sendEvent` still does (`takes`), and so do GameController's per-key handlers
/// (they do not replace VoiceDictation's `keyChangedHandler`).
@MainActor final class WebFullscreenExit {
    static let shared = WebFullscreenExit()
    private let webs = NSHashTable<WKWebView>.weakObjects()
    private var started = false

    /// G-k4d2b39f5: every registered page also hands the keys back to the shell when it leaves fullscreen.
    func register(_ web: WKWebView) {
        webs.add(web)
        ShellKeyRestore.shared.watch(web)
    }

    /// A registered web view that is (or is entering) fullscreen.
    var activeWeb: WKWebView? {
        webs.allObjects.first { $0.fullscreenState != .notInFullscreen }
    }

    /// WebKit's own fullscreen window is on screen: a `<video>` in AVKit's player (`webkitEnterFullscreen`, from the page or any
    /// frame in it, sandboxed ones included) or element fullscreen. The shell is the app's only window of its own, so any other
    /// visible window that is not UIKit's keyboard or text-effects window is one of these.
    var playerShowing: Bool {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
            .contains { !$0.isHidden && $0.alpha > 0 && ShellKeyRestore.counts($0) }
    }

    /// When Esc last closed a fullscreen: the shell's key path and GameController both see the one press.
    private var lastExit: TimeInterval = -.infinity
    /// The press whose key-down was taken: its key-up is taken too, so the player never sees half a key.
    private var takenPress: ObjectIdentifier?

    func start() {
        guard !started else { return }
        started = true
        NotificationCenter.default.addObserver(forName: .GCKeyboardDidConnect, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.install() }
        }
        install()
    }

    private func install() {
        guard let input = GCKeyboard.coalesced?.keyboardInput else { return }
        input.button(forKeyCode: .escape)?.pressedChangedHandler = { [weak self] _, _, pressed in
            guard pressed else { return }
            Task { @MainActor in self?.handle(.escape) }
        }
        input.button(forKeyCode: .graveAccentAndTilde)?.pressedChangedHandler = { [weak self] _, _, pressed in
            guard pressed else { return }
            Task { @MainActor in self?.handle(.grave) }
        }
    }

    private func handle(_ key: WebFullscreenEscape.Key) {
        guard activeWeb != nil || playerShowing else { return }
        let input = GCKeyboard.coalesced?.keyboardInput
        func down(_ a: GCKeyCode, _ b: GCKeyCode) -> Bool {
            input?.button(forKeyCode: a)?.isPressed == true || input?.button(forKeyCode: b)?.isPressed == true
        }
        let modifiers = WebFullscreenEscape.Modifiers(
            shift: down(.leftShift, .rightShift), control: down(.leftControl, .rightControl),
            option: down(.leftAlt, .rightAlt), command: down(.leftGUI, .rightGUI))
        let grave = UserDefaults.standard.bool(forKey: GraveEscapePolicy.preferenceKey)
        guard WebFullscreenEscape.shouldExit(key: key, modifiers: modifiers, graveAsEscape: grave, inFullscreen: true) else { return }
        exitAny()
    }

    /// `ShellApplication.sendEvent`: every key press reaches the app here, even one UIKit sends to WebKit's fullscreen window
    /// (which the shell's own key routing never sees). Esc (or backtick as Escape) while a page is fullscreen closes it and is
    /// taken, key-up included. Returns whether the event was taken.
    func takes(_ presses: Set<UIPress>) -> Bool {
        if let taken = takenPress, let press = presses.first(where: { ObjectIdentifier($0) == taken }) {
            return takes(key: press.key?.keyCode ?? .keyboardEscape, flags: [], phase: press.phase, press: taken)
        }
        guard let press = presses.first(where: { $0.phase == .began && $0.key != nil }), let key = press.key else { return false }
        return takes(key: key.keyCode, flags: key.modifierFlags, phase: press.phase, press: ObjectIdentifier(press))
    }

    /// One press, as `takes(_:)` sees it: the key-down of an unmodified Esc (or backtick as Escape) closes a fullscreen page and is
    /// taken; so is the key-up of a press already taken.
    func takes(key code: UIKeyboardHIDUsage, flags: UIKeyModifierFlags, phase: UIPress.Phase, press: ObjectIdentifier) -> Bool {
        if press == takenPress {
            if phase == .ended || phase == .cancelled { takenPress = nil }
            return true
        }
        guard phase == .began else { return false }
        let which: WebFullscreenEscape.Key
        switch code {
        case .keyboardEscape: which = .escape
        case .keyboardGraveAccentAndTilde: which = .grave
        default: return false
        }
        let modifiers = WebFullscreenEscape.Modifiers(shift: flags.contains(.shift), control: flags.contains(.control),
                                                      option: flags.contains(.alternate), command: flags.contains(.command))
        let grave = UserDefaults.standard.bool(forKey: GraveEscapePolicy.preferenceKey)
        let fullscreen = activeWeb != nil || playerShowing
        guard WebFullscreenEscape.shouldExit(key: which, modifiers: modifiers, graveAsEscape: grave, inFullscreen: fullscreen) else {
            return false
        }
        takenPress = press
        exitAny()
        return true
    }

    /// Closes whatever is fullscreen: the element-fullscreen page, else every page's media presentations (AVKit's player is
    /// WebKit's, and `closeAllMediaPresentations` reaches a video in any frame, sandboxed or cross-origin).
    func exitAny() {
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastExit > 0.5 else { return }
        lastExit = now
        if let web = activeWeb { exit(web); return }
        for web in webs.allObjects where web.window != nil {
            web.closeAllMediaPresentations(completionHandler: nil)
        }
    }

    /// WebKit's own exits first (they keep its fullscreen state machine clean); a presented fullscreen controller is dismissed only
    /// if the web view is still fullscreen afterwards.
    func exit(_ web: WKWebView) {
        web.evaluateJavaScript(WebFullscreenEscape.exitScript, completionHandler: nil)
        web.closeAllMediaPresentations(completionHandler: nil)
        Task { @MainActor [weak web] in
            try? await Task.sleep(for: .milliseconds(600))
            guard let web, web.fullscreenState != .notInFullscreen else { return }
            var top = web.window?.rootViewController
            while let presented = top?.presentedViewController { top = presented }
            if let top, String(describing: type(of: top)).contains("FullScreen") { top.dismiss(animated: true) }
        }
    }

    /// Shell-side Esc (the shell's own responder chain saw the key): exit fullscreen if any, report whether one was.
    @discardableResult func exitActiveIfAny() -> Bool {
        guard activeWeb != nil || playerShowing else { return false }
        exitAny()
        return true
    }
}
