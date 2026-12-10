import Foundation

/// G-k4d2b39f5: WebKit shows a page's fullscreen video (AVKit's player) and element fullscreen in a window of its own.
/// When that window goes away iPadOS can leave the tablet's shell window un-key, or the page without first responder.
/// Shell chords still run (ShellApplication intercepts on the first shell window, key or not), but plain keys such as
/// Return go to the key window's first responder and never reach the page, so a chat composer's Enter stops sending.
/// Inside Guided Access no app switch can re-key the window. This is what the shell does when such a window leaves.
enum KeyWindowRestore {
    enum Action: Equatable {
        /// Something else legitimately holds the keys (a sheet, picker or player still on screen).
        case leave
        /// The shell window is key; hand the keys back to the focused tile.
        case refocus
        /// Make the shell window key; the lock, saver or a panel holds the keys inside it, so no tile claims.
        case rekey
        /// Make the shell window key, then hand the keys back to the focused tile.
        case rekeyAndRefocus
    }

    /// When the restore is tried after a window leaves: on the next turn, and once more after the system has finished
    /// its own dismissal (the same two steps as `WindowManager.requestRefocus`).
    static let delays: [TimeInterval] = [0, 0.35]

    /// - Parameters:
    ///   - shellIsKey: the tablet's shell window is the key window.
    ///   - otherVisibleWindows: windows other than the shell's that are on screen and hold the key (system keyboard and
    ///     text-effects windows never do, so they never count).
    ///   - locked, saverActive, panelOpen: the shell's own covers; each holds the keys inside the shell window.
    static func shouldRestore(shellIsKey: Bool, otherVisibleWindows: Int, locked: Bool, saverActive: Bool,
                              panelOpen: Bool) -> Action {
        guard otherVisibleWindows == 0 else { return .leave }
        let tileMayClaim = !locked && !saverActive && !panelOpen
        if shellIsKey { return tileMayClaim ? .refocus : .leave }
        return tileMayClaim ? .rekeyAndRefocus : .rekey
    }

    /// A tap or drag in the shell window with no claim to the keys left (`WindowManager.reclaimIfLost`): the window is
    /// made key first when it is on screen, is not key, and nothing else on screen holds the keys.
    static func tapRekeys(shellVisible: Bool, shellIsKey: Bool, otherVisibleWindows: Int) -> Bool {
        shellVisible && !shellIsKey && otherVisibleWindows == 0
    }
}
