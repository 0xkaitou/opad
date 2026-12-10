import CoreGraphics
import Foundation

/// Two-finger trackpad swipe → Back / Forward in a Web tile. iPadOS' `allowsBackForwardNavigationGestures` only
/// covers the touchscreen edge swipe, so the trackpad path is driven by this machine.
///
/// One flick navigates exactly one page: the gesture fires once, on release past `threshold`, and a flick that
/// starts within `cooldown` of the last one (trackpad momentum tail, an accidental double flick) is ignored.
/// Option + two fingers stays workspace switching and is never seen here.
struct WebHistorySwipeMachine: Equatable {
    enum Direction: Equatable { case back, forward }

    struct Output: Equatable {
        /// The edge chevron to show while pulling, and how far toward the threshold (0...1).
        var indicator: Direction?
        var progress: CGFloat = 0
        /// Navigate now.
        var fire: Direction?
    }

    static let axisLock: CGFloat = 8
    static let previewDistance: CGFloat = 20
    static let threshold: CGFloat = 60
    static let dominance: CGFloat = 2.5
    static let cooldown: TimeInterval = 0.42
    /// A flick starting this soon after the page scrolled something sideways belongs to that scroller.
    static let pageScrollGrace: TimeInterval = 0.3

    private enum Phase: Equatable { case idle, deciding, horizontal, ignored }
    private var phase: Phase = .idle
    private var lastFire: TimeInterval = -.infinity
    private var lastPageScroll: TimeInterval = -.infinity
    private var canBack = false
    private var canForward = false
    private var current: Direction?
    private var distance: CGFloat = 0

    /// - Parameters:
    ///   - atLeftEdge / atRightEdge: the page is scrolled to that horizontal edge, so a horizontally scrollable
    ///     table or carousel scrolls first and only an edge swipe navigates.
    ///   - canGoBack / canGoForward: WebKit history has somewhere to go.
    /// Whether a trackpad scroll may start a history swipe at all. Checked when the scroll starts, so an ordinary
    /// vertical or diagonal scroll never runs the swipe (no per-tick work beside the page's own native scrolling):
    /// it must head sideways by the same 2.5 ratio, and the page must have somewhere to go.
    static func mayBegin(translation: CGPoint, velocity: CGPoint, canGoBack: Bool, canGoForward: Bool) -> Bool {
        guard canGoBack || canGoForward else { return false }
        let motion = max(abs(translation.x), abs(translation.y)) >= 1 ? translation : velocity
        return motion.x != 0 && abs(motion.x) > abs(motion.y) * dominance
    }

    mutating func begin(now: TimeInterval, atLeftEdge: Bool, atRightEdge: Bool, canGoBack: Bool, canGoForward: Bool) {
        current = nil
        distance = 0
        canBack = atLeftEdge && canGoBack
        canForward = atRightEdge && canGoForward
        phase = now - lastFire < Self.cooldown || now - lastPageScroll < Self.pageScrollGrace
            || !(canBack || canForward) ? .ignored : .deciding
    }

    /// The page consumed a horizontal wheel event (an inner scroller moved, or a canvas/map app called
    /// `preventDefault`). Like Safari and Chromium, only overscroll navigates, so this gesture is the page's.
    /// - Returns: true when it cancelled a gesture in progress (hide the indicator).
    @discardableResult
    mutating func pageScrolled(now: TimeInterval) -> Bool {
        lastPageScroll = now
        guard phase == .deciding || phase == .horizontal else { return false }
        phase = .ignored
        current = nil
        distance = 0
        return true
    }

    mutating func update(translation: CGPoint) -> Output {
        switch phase {
        case .idle, .ignored: return Output()
        case .deciding:
            guard max(abs(translation.x), abs(translation.y)) >= Self.axisLock else { return Output() }
            phase = abs(translation.x) > abs(translation.y) * Self.dominance ? .horizontal : .ignored
            return phase == .horizontal ? update(translation: translation) : Output()
        case .horizontal:
            // Content follows the fingers: dragging right reveals the previous page.
            let direction: Direction? = translation.x > 0 ? (canBack ? .back : nil) : (canForward ? .forward : nil)
            current = direction
            distance = direction == nil ? 0 : abs(translation.x)
            guard direction != nil, distance >= Self.previewDistance else { return Output() }
            return Output(indicator: direction, progress: min(1, distance / Self.threshold))
        }
    }

    /// Release: navigate once if pulled past the threshold.
    mutating func end(now: TimeInterval) -> Output {
        defer { phase = .idle; current = nil; distance = 0 }
        guard phase == .horizontal, let current, distance >= Self.threshold else { return Output() }
        lastFire = now
        return Output(fire: current)
    }

    mutating func cancel() {
        phase = .idle
        current = nil
        distance = 0
    }
}
