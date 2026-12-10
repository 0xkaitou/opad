import Foundation

/// When OPad keeps the display on. iPadOS Auto-Lock owns the screen by default: the idle timer is only disabled
/// while the user has switched Stay Awake on themselves, OPad is in the foreground, and neither OPad's screensaver
/// nor its lock screen covers the display (an in-app cover left on all night would hold the panel lit).
enum ScreenAwakePolicy {
    enum Cover: Hashable { case saver, lock }

    /// The stored preference counts only once the user has set it (older builds stored ON by default).
    static func keepAwake(stored: Bool?, explicit: Bool) -> Bool { explicit && stored == true }

    static func idleTimerDisabled(keepAwake: Bool, foreground: Bool, covers: Set<Cover>) -> Bool {
        keepAwake && foreground && covers.isEmpty
    }
}
