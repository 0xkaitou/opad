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

    /// Events after which UIKit can forget the answer and redraw the pill until it is asked again: the scene coming
    /// back (sleep, app switch), Guided Access starting or ending, and a window becoming key (a sheet or picker closing).
    public static let refreshNotifications: [Notification.Name] = [
        UIApplication.didBecomeActiveNotification,
        UIAccessibility.guidedAccessStatusDidChangeNotification,
        UIWindow.didBecomeKeyNotification,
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

    /// Asks UIKit to read the controller's answers again.
    @MainActor public static func refresh(_ controller: UIViewController) {
        controller.setNeedsStatusBarAppearanceUpdate()
        controller.setNeedsUpdateOfHomeIndicatorAutoHidden()
        controller.setNeedsUpdateOfScreenEdgesDeferringSystemGestures()
    }
}
