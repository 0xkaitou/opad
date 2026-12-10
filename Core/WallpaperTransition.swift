import CoreGraphics
import Foundation

/// Omarchy 4.6 slanted diagonal curtain-cut wallpaper transition (`shell/plugins/background/Background.qml:595-612`,
/// `shell/services/BackgroundIntro.qml:248-261`): the incoming wallpaper opens symmetrically outward from a `-0.18`
/// slanted centre line over 840 ms (`Easing.OutCubic`, bezier `0.33, 1, 0.68, 1`).
enum WallpaperTransition {
    static let slant: CGFloat = -0.18
    static let durationMilliseconds = 840
    /// Margin past the edge (`+ 4` in `Background.qml:598`) so anti-aliased edges never peek at `progress == 1`.
    static let edgeOverrun: CGFloat = 4
    /// Settle buffer after the 840 ms cut before unmounting the outgoing wallpaper.
    static let settleMilliseconds = 880
    /// One-frame handoff delay (~16 ms) before starting the cut so SwiftUI commits `progress == 0` and the theme
    /// restyle lands first (mirrors `BackgroundIntro.qml:38-41` `revealDelayFrames`).
    static let startDelayMilliseconds = 16

    /// Exact 4-vertex reveal polygon from `Background.qml:595-612` (`progress` clamped to `0...1`).
    static func polygon(in size: CGSize, progress: CGFloat) -> [CGPoint] {
        let clamped = min(max(progress, 0), 1)
        let width = max(0, size.width)
        let height = max(0, size.height)
        let centerTop = width / 2 - slant * height / 2
        let centerBottom = width / 2 + slant * height / 2
        let reach = width / 2 + abs(slant) * height / 2 + edgeOverrun
        let spread = reach * clamped
        return [
            CGPoint(x: centerTop - spread, y: 0),
            CGPoint(x: centerTop + spread, y: 0),
            CGPoint(x: centerBottom + spread, y: height),
            CGPoint(x: centerBottom - spread, y: height)
        ]
    }

    /// Stable identity for a resolved wallpaper (theme + path + optional file stamp). Identical across resizes and
    /// foreground refreshes; changes on theme switch, wallpaper cycle, or updated host wallpaper bytes.
    static func identity(themeID: String, path: String?, stamp: String? = nil) -> String {
        guard let path, !path.isEmpty else { return "\(themeID)|solid" }
        if let stamp, !stamp.isEmpty { return "\(themeID)|\(path)|\(stamp)" }
        return "\(themeID)|\(path)"
    }

    /// Animates only when an animated wallpaper view swaps from an already-displayed wallpaper to a different one
    /// with motion enabled. Initial render (`previous == nil`), unchanged identity, `animated == false`, and Reduce
    /// Motion (`motionEnabled == false`) all swap immediately.
    static func shouldAnimate(from previous: String?, to next: String, animated: Bool, motionEnabled: Bool) -> Bool {
        guard animated, motionEnabled, let previous else { return false }
        return previous != next
    }

    /// Pure transition bookkeeping for rapid switching, Reduce Motion, and generation-guarded settle.
    struct State: Equatable {
        var current: String?
        var outgoing: String?
        var revealProgress: CGFloat = 1
        var generation: Int = 0
    }

    /// Applies a newly resolved wallpaper identity to `state`. Returns whether to run the animated cut and the
    /// monotonic generation token guarding its settle timer.
    @discardableResult
    static func apply(
        _ next: String,
        to state: inout State,
        animated: Bool,
        motionEnabled: Bool
    ) -> (animate: Bool, generation: Int) {
        if state.current == next {
            return (false, state.generation)
        }
        if shouldAnimate(from: state.current, to: next, animated: animated, motionEnabled: motionEnabled) {
            state.generation += 1
            state.outgoing = state.current
            state.current = next
            state.revealProgress = 0
            return (true, state.generation)
        }
        state.generation += 1
        state.outgoing = nil
        state.current = next
        state.revealProgress = 1
        return (false, state.generation)
    }

    /// Clears `outgoing` once the cut settles, ignoring stale timers superseded by a later rapid switch.
    @discardableResult
    static func settle(generation: Int, in state: inout State) -> Bool {
        guard state.generation == generation else { return false }
        state.outgoing = nil
        state.revealProgress = 1
        return true
    }
}
