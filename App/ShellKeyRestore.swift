import UIKit
import WebKit

/// G-k4d2b39f5: hands the keys back to the shell after a window of WebKit's (fullscreen video, element fullscreen) or
/// any other non-shell window leaves. See `KeyWindowRestore` for why: without this, a page's Enter stopped reaching a
/// chat composer after its fullscreen video closed, and inside Guided Access nothing could re-key the window.
@MainActor final class ShellKeyRestore {
    static let shared = ShellKeyRestore()
    private var started = false
    private let fullscreenWatches = NSMapTable<WKWebView, NSKeyValueObservation>.weakToStrongObjects()

    /// Why a restore runs: a window that held the keys resigned them, a window was hidden, or a page left fullscreen.
    enum Trigger { case resignedKey, hidden, fullscreenEnded }

    /// The shell window that last held the keys: the one handed them back (one per tablet scene in the app).
    private(set) weak var lastKeyShell: ShellWindow?

    func start() {
        guard !started else { return }
        started = true
        let center = NotificationCenter.default
        center.addObserver(forName: UIWindow.didBecomeKeyNotification, object: nil, queue: .main) { note in
            MainActor.assumeIsolated {
                if let shell = note.object as? ShellWindow { ShellKeyRestore.shared.lastKeyShell = shell }
            }
        }
        for (name, trigger) in [(UIWindow.didResignKeyNotification, Trigger.resignedKey),
                                (UIWindow.didBecomeHiddenNotification, Trigger.hidden)] {
            center.addObserver(forName: name, object: nil, queue: .main) { note in
                MainActor.assumeIsolated {
                    // A window being torn down posts these from its own deallocation: keep only its identity, never a
                    // reference (forming a weak one to it there aborts the app).
                    guard let window = note.object as? UIWindow, Self.counts(window) else { return }
                    ShellKeyRestore.shared.schedule(scene: window.windowScene, leaving: ObjectIdentifier(window), trigger: trigger)
                }
            }
        }
    }

    /// Watches `web` leave fullscreen (WebKit's element fullscreen; its video player is covered by the window events).
    func watch(_ web: WKWebView) {
        guard fullscreenWatches.object(forKey: web) == nil else { return }
        let watch = web.observe(\.fullscreenState, options: [.old, .new]) { web, change in
            guard change.newValue == .notInFullscreen, let old = change.oldValue, old != .notInFullscreen else { return }
            MainActor.assumeIsolated {
                ShellKeyRestore.shared.schedule(scene: web.window?.windowScene, leaving: nil, trigger: .fullscreenEnded)
            }
        }
        fullscreenWatches.setObject(watch, forKey: web)
    }

    /// Not the shell's own windows, and not UIKit's keyboard and text-effects windows (they come and go with the
    /// on-screen keyboard and never hold the keys).
    static func counts(_ window: UIWindow) -> Bool {
        !(window is ShellWindow) && !SightWindowFilter.isSystem(className: NSStringFromClass(type(of: window)))
    }

    /// Windows other than the shell's that are on screen and hold the keys, leaving out the one that is `leaving`.
    static func otherVisibleKeyWindows(in scene: UIWindowScene, except leaving: ObjectIdentifier?) -> Int {
        scene.windows.filter { ObjectIdentifier($0) != leaving && counts($0) && !$0.isHidden && $0.isKeyWindow }.count
    }

    /// The tablet scene's shell window (an external monitor's is never key by design and is left alone).
    static func tabletShell(in scene: UIWindowScene) -> ShellWindow? {
        guard scene.session.role == .windowApplication else { return nil }
        let shells = scene.windows.compactMap { $0 as? ShellWindow }.filter { !$0.isHidden && $0.manager != nil }
        if let last = shared.lastKeyShell, shells.contains(where: { $0 === last }) { return last }
        return shells.first(where: \.isKeyWindow) ?? shells.first
    }

    func schedule(scene: UIWindowScene?, leaving: ObjectIdentifier?, trigger: Trigger) {
        for (step, delay) in KeyWindowRestore.delays.enumerated() {
            let last = step == KeyWindowRestore.delays.count - 1
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak scene] in
                Self.restore(scene: scene, leaving: leaving, trigger: trigger, refocus: last)
            }
        }
    }

    /// One step: re-key the shell when it lost the keys; on the last step also hand them back to the focused tile.
    @discardableResult
    static func restore(scene: UIWindowScene?, leaving: ObjectIdentifier?, trigger: Trigger, refocus: Bool) -> KeyWindowRestore.Action {
        let scenes = scene.map { [$0] } ?? UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        var result = KeyWindowRestore.Action.leave
        for scene in scenes {
            guard let shell = tabletShell(in: scene), let wm = shell.manager else { continue }
            let action = KeyWindowRestore.shouldRestore(
                shellIsKey: shell.isKeyWindow, otherVisibleWindows: otherVisibleKeyWindows(in: scene, except: leaving),
                locked: wm.lock.isLocked, saverActive: wm.screensaver.isActive, panelOpen: wm.panel != nil)
            switch action {
            case .leave: break
            case .rekey: shell.makeKey()
            case .rekeyAndRefocus:
                shell.makeKey()
                if refocus { wm.requestRefocus() }
            case .refocus:
                // A window merely hidden never held the keys; only one that resigned them, or fullscreen ending, does.
                if refocus, trigger != .hidden { wm.requestRefocus() }
            }
            result = action
        }
        return result
    }
}
