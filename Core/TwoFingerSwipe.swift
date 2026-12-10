import CoreGraphics
import Foundation

/// Where a horizontal two-finger swipe goes. On the trackpad it follows the pointer, like a Mac: over the bar, the
/// Dock or the empty desktop it switches workspaces; over a Web tile it walks that page's history; over Files it walks
/// the folder history; over any other window it never switches (wide terminal output, a PDF, an image pan stay put).
/// Option + two fingers always switches. On the touchscreen two fingers switch workspaces anywhere but the remote
/// display and a scrolling strip, and a one-finger edge pull is Back / Forward.
enum TwoFingerRoute: Equatable, Sendable {
    case workspace
    case webHistory
    case filesHistory
    case strip
    case none
}

enum TwoFingerSwipe {
    /// Horizontal must beat vertical by this much before a two-finger swipe counts.
    static let dominance: CGFloat = 1.4

    /// What the pointer (or the fingers) sat over when the swipe started.
    enum Under: Equatable, Sendable {
        /// Outside every window: margins, gaps, an empty workspace.
        case desktop
        /// The bar (top or bottom) or the Dock.
        case chrome
        case web
        case files
        case remoteDisplay
        /// Any other window: Terminal, Notes, Viewer, Calculator, Sketch, Settings.
        case otherTile
    }

    struct Context: Equatable, Sendable {
        var command = false
        var option = false
        var under = Under.desktop
        var stripOwns = false
    }

    /// The trackpad. Option and the bar or Dock always switch; a Web or Files window keeps the swipe for its history
    /// (even with nowhere to go, so it never turns into a switch); other windows keep it; a scrolling strip with room
    /// keeps its pan; only the bare desktop switches.
    static func route(_ context: Context) -> TwoFingerRoute {
        if context.option || context.under == .chrome { return .workspace }
        switch context.under {
        case .web: return .webHistory
        case .files: return .filesHistory
        case .remoteDisplay: return .none
        case .otherTile: return context.stripOwns && !context.command ? .strip : .none
        case .desktop, .chrome:
            if context.command { return .none }
            return context.stripOwns ? .strip : .workspace
        }
    }

    /// The touchscreen (no modifiers): two fingers switch over any window; the bar and Dock always; the strip and the
    /// remote display keep theirs. Back / Forward on the glass is the one-finger edge pull.
    static func routeTouch(_ context: Context) -> TwoFingerRoute {
        if context.under == .chrome { return .workspace }
        if context.stripOwns { return .strip }
        if context.under == .remoteDisplay { return .none }
        return .workspace
    }

    /// The topmost window under `point`, from window frames and their stacking order.
    static func topmost<ID>(at point: CGPoint, in placements: [(id: ID, frame: CGRect, z: Int)]) -> ID? {
        placements.filter { $0.frame.contains(point) }.max { $0.z < $1.z }?.id
    }

    /// The bottom bar's strip (Style > Bar > Position: Bottom) in a window `height` tall.
    static func isPointInBottomBar(_ point: CGPoint, height: CGFloat, barHidden: Bool, isFullscreen: Bool) -> Bool {
        guard !barHidden, !isFullscreen else { return false }
        return point.y <= height && point.y >= height - ShellGeometry.waybarHeight - ShellGeometry.outerGap
    }

    /// Which directions a swipe may switch to, decided when the swipe starts (Safari-like): a page or canvas that
    /// scrolls sideways scrolls first, and only a swipe that starts at its edge switches.
    struct EdgeGate: Equatable, Sendable {
        var allowsPrevious: Bool
        var allowsNext: Bool

        static let open = EdgeGate(allowsPrevious: true, allowsNext: true)
        static let closed = EdgeGate(allowsPrevious: false, allowsNext: false)

        func allows(_ direction: WorkspaceSwipeDirection) -> Bool {
            direction == .previous ? allowsPrevious : allowsNext
        }

        /// Content that does not overflow sideways never blocks. Swiping right (previous) needs the left edge,
        /// swiping left (next) needs the right edge.
        static func scroll(offsetX: CGFloat, minX: CGFloat, maxX: CGFloat) -> EdgeGate {
            guard maxX - minX > 1 else { return .open }
            return EdgeGate(allowsPrevious: offsetX <= minX + 1, allowsNext: offsetX >= maxX - 1)
        }

        func intersect(_ other: EdgeGate) -> EdgeGate {
            EdgeGate(allowsPrevious: allowsPrevious && other.allowsPrevious, allowsNext: allowsNext && other.allowsNext)
        }
    }

    /// A page that took a horizontal wheel event itself (inner scroller, map, canvas app) this recently owns the swipe.
    static let pageScrollGrace: TimeInterval = 0.3

    static func pageOwnsSwipe(lastPageScroll: TimeInterval?, gestureStart: TimeInterval, now: TimeInterval) -> Bool {
        guard let lastPageScroll else { return false }
        return lastPageScroll >= gestureStart - pageScrollGrace && lastPageScroll <= now
    }
}

/// One-finger touch pan from a Web tile's left or right edge → Back / Forward (the touchscreen half of
/// Safari's swipe). Tile-relative: `UIScreenEdgePanGestureRecognizer` only sees the screen's edges.
enum WebEdgePan {
    /// Measured from the tile's own edge (its border and gap sit just outside), so a little wider than a screen edge.
    static let band: CGFloat = 28
    static let distance: CGFloat = 80
    static let flickDistance: CGFloat = 36
    static let flickVelocity: CGFloat = 700

    /// The edge a touch at `x` in a tile `width` wide starts from: the left edge goes back, the right goes forward.
    static func edge(x: CGFloat, width: CGFloat) -> WebHistorySwipeMachine.Direction? {
        guard width > band * 4 else { return nil }
        if x <= band { return .back }
        if x >= width - band { return .forward }
        return nil
    }

    /// Whether the pan is a horizontal pull inward from `edge`, far or fast enough.
    static func fires(edge: WebHistorySwipeMachine.Direction, translation: CGPoint, velocity: CGPoint) -> Bool {
        let inward: CGFloat = edge == .back ? translation.x : -translation.x
        let speed: CGFloat = edge == .back ? velocity.x : -velocity.x
        guard inward > 0, inward > abs(translation.y) * TwoFingerSwipe.dominance else { return false }
        return inward >= distance || (inward >= flickDistance && speed >= flickVelocity)
    }

    /// Batch B r2 P0-6: a finger held this long before it moved is a long-press (text selection, link preview), not an
    /// edge pull: Safari's pull starts moving at once.
    static let holdLimit: TimeInterval = 0.3

    /// Whether a pull may go on: started moving within `holdLimit` of touch-down, and the page has no text selection,
    /// long-press or horizontal scroll of its own under way (`pageGesture`), which wins over the pull.
    static func proceeds(heldFor: TimeInterval, pageGesture: Bool) -> Bool {
        heldFor < holdLimit && !pageGesture
    }

    /// Batch B r3 P0-2: the finger counts as moving once it is this far from touch-down; the hold ends there, not at the
    /// pan's `.began` (which also waits out UIKit's touch slop, so a slow first movement looked like a hold).
    static let moveSlop: CGFloat = 4

    /// Seconds the finger sat still: touch-down to first movement past `moveSlop` (still unmoved: to now).
    static func held(downAt: TimeInterval, firstMoveAt: TimeInterval?, now: TimeInterval) -> TimeInterval {
        max(0, (firstMoveAt ?? now) - downAt)
    }

    /// Batch B r3 P0-2: WebKit's Live Text / image-analysis recognizer is a long-press with a 0.1 s minimum that begins
    /// under any still finger, even on a blank page. It selects nothing, so it never outranks the pull.
    static func isPassiveLongPress(className: String) -> Bool {
        ["ImageAnalysis", "LiveText", "VisualLookup"].contains { className.localizedCaseInsensitiveContains($0) }
    }

    /// How far toward firing (0...1), for the edge chevron.
    static func progress(edge: WebHistorySwipeMachine.Direction, translation: CGPoint) -> CGFloat {
        let inward: CGFloat = edge == .back ? translation.x : -translation.x
        return max(0, min(1, inward / distance))
    }
}
