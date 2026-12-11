import CoreGraphics
import Foundation

/// Pure Hyprland `follow_mouse = 1` hover-focus hit-test and re-focus policy.
/// - Picks the frontmost active region containing the pointer (`zOrder` descending: floating/pop-out > tiled).
/// - Focuses immediately on entering a new region (`target != previous`).
/// - Inside an already-entered unfocused region (e.g. after a keyboard chord, workspace switch, or closing a neighbor),
///   never steals focus while stationary, and re-focuses once the pointer moves `>= 6 pt`.
enum PointerFocusPolicy {
    static let refocusMoveThreshold: CGFloat = 6

    struct Candidate: Equatable, Sendable {
        let id: UUID
        let zOrder: Double
        let isFocused: Bool
    }

    struct State: Equatable, Sendable {
        var lastRegionID: UUID?
        var lastFocusPoint: CGPoint?

        mutating func reset() {
            lastRegionID = nil
            lastFocusPoint = nil
        }
    }

    /// Selects the highest-priority candidate containing the cursor (highest `zOrder`, deterministic tie-break).
    static func pickTarget(from candidates: [Candidate]) -> Candidate? {
        candidates.max { lhs, rhs in
            if lhs.zOrder != rhs.zOrder { return lhs.zOrder < rhs.zOrder }
            return lhs.id.uuidString < rhs.id.uuidString
        }
    }

    /// Evaluates one pointer hover event at `point` (window coordinates) against active candidates under the cursor.
    /// Returns the tile ID that should receive focus, or `nil` if focus should remain unchanged.
    static func evaluate(
        candidates: [Candidate],
        at point: CGPoint,
        state: inout State
    ) -> UUID? {
        guard let target = pickTarget(from: candidates) else {
            state.reset()
            return nil
        }

        // Entering a new tile region always focuses it immediately.
        if target.id != state.lastRegionID {
            state.lastRegionID = target.id
            state.lastFocusPoint = point
            return target.id
        }

        // Still inside the same region: if already focused, keep the anchor point fresh.
        if target.isFocused {
            state.lastFocusPoint = point
            return nil
        }

        // Resting inside an unfocused region (e.g. keyboard chord shifted focus elsewhere):
        // stay quiet while stationary; re-focus once the cursor moves >= 6 pt.
        guard let anchor = state.lastFocusPoint else {
            state.lastFocusPoint = point
            return nil
        }
        let distance = hypot(point.x - anchor.x, point.y - anchor.y)
        if distance >= refocusMoveThreshold {
            state.lastFocusPoint = point
            return target.id
        }
        return nil
    }
}
