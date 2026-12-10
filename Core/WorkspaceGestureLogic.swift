import CoreGraphics
import Foundation

/// Input channel that produced a horizontal workspace swipe gesture.
enum WorkspaceSwipeSource: Equatable {
    /// Direct 3-finger touch on the touchscreen.
    case directTouch
    /// Indirect 3-finger touch on the trackpad (e.g., under Guided Access).
    case trackpadThreeFinger
    /// 2-finger continuous trackpad scroll (see `TwoFingerSwipe.route`).
    case trackpadScroll
    /// Direct 2-finger touch on the touchscreen.
    case directTwoFinger
}

/// Direction of a workspace switch triggered by a natural horizontal swipe.
enum WorkspaceSwipeDirection: Int, Equatable {
    /// Natural swipe right (positive `dx`) → previous workspace (`-1`).
    case previous = -1
    /// Natural swipe left (negative `dx`) → next workspace (`+1`).
    case next = 1

    var step: Int { rawValue }
}

/// Deterministic tuning parameters per swipe input channel.
struct WorkspaceSwipeConfig: Equatable {
    /// Minimum horizontal displacement (pt) to trigger a workspace switch.
    var distanceThreshold: CGFloat
    /// Minimum horizontal displacement (pt) when paired with a fast flick velocity.
    var flickDistanceThreshold: CGFloat
    /// Minimum horizontal speed (pt/s) for a short fast flick to trigger.
    var flickVelocityThreshold: CGFloat
    /// Required horizontal-over-vertical dominance ratio: `abs(dx) > abs(dy) * ratio`.
    var horizontalDominanceRatio: CGFloat
    /// Vertical travel (pt) at which a non-horizontally-dominant drag locks out for the rest of the gesture.
    var verticalLockoutThreshold: CGFloat
    /// Minimum interval (seconds) after a trigger before a subsequent gesture can trigger.
    /// Suppresses trackpad momentum / inertial-tail ghost events and multi-finger bounce.
    var cooldownSeconds: TimeInterval

    static func `default`(for source: WorkspaceSwipeSource) -> WorkspaceSwipeConfig {
        switch source {
        case .directTouch:
            return WorkspaceSwipeConfig(
                distanceThreshold: 48,
                flickDistanceThreshold: 26,
                flickVelocityThreshold: 420,
                horizontalDominanceRatio: 1.35,
                verticalLockoutThreshold: 22,
                cooldownSeconds: 0.22
            )
        case .trackpadThreeFinger:
            return WorkspaceSwipeConfig(
                distanceThreshold: 44,
                flickDistanceThreshold: 24,
                flickVelocityThreshold: 380,
                horizontalDominanceRatio: 1.35,
                verticalLockoutThreshold: 22,
                cooldownSeconds: 0.25
            )
        case .trackpadScroll:
            return WorkspaceSwipeConfig(
                distanceThreshold: 42,
                flickDistanceThreshold: 24,
                flickVelocityThreshold: 360,
                horizontalDominanceRatio: TwoFingerSwipe.dominance,
                verticalLockoutThreshold: 18,
                cooldownSeconds: 0.38
            )
        case .directTwoFinger:
            return WorkspaceSwipeConfig(
                distanceThreshold: 56,
                flickDistanceThreshold: 30,
                flickVelocityThreshold: 480,
                horizontalDominanceRatio: TwoFingerSwipe.dominance,
                verticalLockoutThreshold: 20,
                cooldownSeconds: 0.3
            )
        }
    }
}

/// Pure, deterministic single-step state machine for horizontal workspace swipe gestures.
///
/// Guarantees:
/// - Horizontal-vs-vertical dominance (`abs(dx) > abs(dy) * ratio`) so normal vertical scrolling never misfires.
/// - Vertical axis lockout so diagonal drift mid-scroll cannot late-trigger a switch.
/// - Single-step latch per gesture so one swipe switches at most 1 workspace.
/// - Cooldown latched at gesture start so trackpad inertial-tail momentum cannot double-switch.
/// - Natural swipe direction: negative `dx` (swipe left) → `.next` (+1); positive `dx` (swipe right) → `.previous` (-1).
struct WorkspaceSwipeMachine: Equatable {
    let source: WorkspaceSwipeSource
    let config: WorkspaceSwipeConfig

    private(set) var isGestureActive = false
    private(set) var hasTriggeredInGesture = false
    private(set) var isLockedOutVertically = false
    private(set) var isSuppressedByCooldown = false
    private(set) var lastTriggerTime: TimeInterval?

    init(source: WorkspaceSwipeSource, config: WorkspaceSwipeConfig? = nil) {
        self.source = source
        self.config = config ?? .default(for: source)
    }

    mutating func begin(at timestamp: TimeInterval) {
        isGestureActive = true
        hasTriggeredInGesture = false
        isLockedOutVertically = false
        if let last = lastTriggerTime, timestamp - last < config.cooldownSeconds {
            isSuppressedByCooldown = true
        } else {
            isSuppressedByCooldown = false
        }
    }

    /// Evaluates translation & velocity during `.began` or `.changed`.
    /// Returns `.next` or `.previous` at most once per gesture, or `nil` when suppressed or below threshold.
    mutating func update(
        translation: CGPoint,
        velocity: CGPoint = .zero,
        at timestamp: TimeInterval
    ) -> WorkspaceSwipeDirection? {
        if !isGestureActive {
            begin(at: timestamp)
        }
        guard !hasTriggeredInGesture, !isLockedOutVertically, !isSuppressedByCooldown else {
            return nil
        }
        if let last = lastTriggerTime, timestamp - last < config.cooldownSeconds {
            isSuppressedByCooldown = true
            return nil
        }

        let absX = abs(translation.x)
        let absY = abs(translation.y)
        let isHorizontallyDominant = absX > absY * config.horizontalDominanceRatio

        if absY >= config.verticalLockoutThreshold && !isHorizontallyDominant {
            isLockedOutVertically = true
            return nil
        }

        guard isHorizontallyDominant else {
            return nil
        }

        let meetsDistance = absX >= config.distanceThreshold
        let velocityAligned = (translation.x < 0 && velocity.x <= -config.flickVelocityThreshold)
            || (translation.x > 0 && velocity.x >= config.flickVelocityThreshold)
        let meetsFlick = absX >= config.flickDistanceThreshold && velocityAligned

        guard meetsDistance || meetsFlick else {
            return nil
        }

        hasTriggeredInGesture = true
        lastTriggerTime = timestamp
        return translation.x < 0 ? .next : .previous
    }

    mutating func end(at timestamp: TimeInterval) {
        isGestureActive = false
        hasTriggeredInGesture = false
        isLockedOutVertically = false
        isSuppressedByCooldown = false
    }

    mutating func cancel() {
        isGestureActive = false
        hasTriggeredInGesture = false
        isLockedOutVertically = false
        isSuppressedByCooldown = false
    }

    mutating func resetAll() {
        cancel()
        lastTriggerTime = nil
    }
}

/// Pure workspace navigation and Waybar hit-zone helpers shared across single iPad,
/// dual display (external 1–5 / iPad 6–9), and compact iPhone (1–5) modes.
enum WorkspaceNavigation {
    /// Resolves the ordered 0-based workspace indices navigable by swipe for the active display context.
    /// - Single iPad: `0...8` (workspaces 1–9)
    /// - External monitor (dual display): `0...4` (workspaces 1–5)
    /// - iPad (dual display): `5...8` (workspaces 6–9)
    /// - Compact iPhone mode: `0...4` (workspaces 1–5)
    static func availableSpaces(
        visibleSpaces: [Int],
        isCompact: Bool,
        isExternal: Bool
    ) -> [Int] {
        let sorted = Array(Set(visibleSpaces)).sorted()
        if isCompact && !isExternal {
            let compact = sorted.filter { $0 < 5 }
            return compact.isEmpty ? sorted : compact
        }
        return sorted
    }

    /// Computes the target 0-based workspace index for a swipe direction, clamped to `spaces`.
    /// Returns `nil` when already at the boundary or when `spaces` is empty.
    static func targetWorkspace(
        current: Int,
        direction: WorkspaceSwipeDirection,
        spaces: [Int]
    ) -> Int? {
        guard !spaces.isEmpty else { return nil }
        let sorted = Array(Set(spaces)).sorted()
        if let currentIndex = sorted.firstIndex(of: current) {
            let nextIndex = min(max(0, currentIndex + direction.step), sorted.count - 1)
            let target = sorted[nextIndex]
            return target == current ? nil : target
        }
        // Defensive recovery when `current` lies outside the active range (e.g. entering compact mode from ws 7).
        switch direction {
        case .previous:
            return sorted.last(where: { $0 < current })
        case .next:
            return sorted.first(where: { $0 > current })
        }
    }

    /// Returns whether a pointer location in window coordinates falls inside the visible Waybar strip
    /// (top safe area + Waybar height + outer gap directly above the tile layout area).
    static func isPointInWaybarStrip(
        _ point: CGPoint,
        safeAreaTop: CGFloat,
        barHidden: Bool,
        isFullscreen: Bool
    ) -> Bool {
        guard !barHidden, !isFullscreen else { return false }
        let limit = safeAreaTop + ShellGeometry.waybarHeight + ShellGeometry.outerGap
        return point.y >= 0 && point.y <= limit
    }
}
