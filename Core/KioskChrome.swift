import UIKit

/// The one answer every OPad root controller gives UIKit about system chrome: no status bar, the Home Indicator pill
/// auto-hidden, and system gestures deferred on the top, left and right edges.
///
/// The bottom edge is deliberately NOT deferred. With `.bottom` deferred, iPadOS ignores `prefersHomeIndicatorAutoHidden`
/// and keeps the pill drawn on screen (dimmed), which is the "bottom bar showing up" this type exists to prevent (91a0814).
/// Inside Guided Access the bottom swipe is blocked by iPadOS itself, so deferring it buys nothing there.
public enum KioskChrome {
    public static let hidesStatusBar = true
    public static let hidesHomeIndicator = true
    public static let deferredEdges: UIRectEdge = [.top, .left, .right]

    /// Posted after system overlays (such as LocalAuthentication Face ID) dismiss so UIKit re-hides the Home Indicator.
    public static let refreshRequestedNotification = Notification.Name("opad.kioskChromeRefresh")

    /// Events after which UIKit can forget the answer and redraw the pill until it is asked again: the scene coming
    /// back (sleep, app switch), Guided Access starting or ending, a window becoming key (a sheet or picker closing),
    /// or an explicit refresh requested after Face ID / Lock Screen dismissal.
    public static let refreshNotifications: [Notification.Name] = [
        UIApplication.didBecomeActiveNotification,
        UIScene.didActivateNotification,
        UIAccessibility.guidedAccessStatusDidChangeNotification,
        UIWindow.didBecomeKeyNotification,
        refreshRequestedNotification,
    ]

    /// Re-asks UIKit for `controller`'s answers after every refresh notification. Keep the returned tokens for the
    /// controller's lifetime and pass them to `stopObserving` in its deinit.
    @MainActor public static func observe(_ controller: UIViewController, center: NotificationCenter = .default) -> [NSObjectProtocol] {
        refreshNotifications.map { name in
            center.addObserver(forName: name, object: nil, queue: .main) { [weak controller] _ in
                MainActor.assumeIsolated { if let controller { refresh(controller) } }
            }
        }
    }

    public static func stopObserving(_ tokens: [NSObjectProtocol], center: NotificationCenter = .default) {
        tokens.forEach(center.removeObserver)
    }

    /// Asks every observing root controller to re-assert Home Indicator hiding immediately and after system overlays settle.
    @MainActor public static func requestRefresh(delayedMs: Int = 350, center: NotificationCenter = .default) {
        center.post(name: refreshRequestedNotification, object: nil)
        guard delayedMs > 0 else { return }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(delayedMs))
            center.post(name: refreshRequestedNotification, object: nil)
            try? await Task.sleep(for: .milliseconds(550))
            center.post(name: refreshRequestedNotification, object: nil)
        }
    }

    /// Asks UIKit to read the controller's answers again.
    @MainActor public static func refresh(_ controller: UIViewController) {
        controller.setNeedsStatusBarAppearanceUpdate()
        controller.setNeedsUpdateOfHomeIndicatorAutoHidden()
        controller.setNeedsUpdateOfScreenEdgesDeferringSystemGestures()
    }
}
