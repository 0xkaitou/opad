import CoreGraphics

/// Classic horizontal workspace slide. Every workspace's tiles stay alive in one strip; only their x offset
/// depends on how far each workspace is from the active one, so terminals and web views are never rebuilt.
enum WorkspaceSlide {
    enum Direction: Equatable { case left, right, none }

    /// `wm.workspaceTransition`: "slide" (default) or "none".
    static func isEnabled(preference: String?) -> Bool { (preference ?? "slide").lowercased() != "none" }

    /// R22f W-F1: whether pages ride their horizontal offsets. A fullscreen workspace keeps them: turning slides off
    /// there put every neighbour page at offset 0, so leaving fullscreen showed ws3's floating windows over ws2 for
    /// ~100-120 ms while they slid out. Neighbour pages stay a whole page away (and clipped) the whole time.
    static func slides(motion: Bool, preference: String?, fullscreen: Bool) -> Bool {
        motion && isEnabled(preference: preference)
    }

    /// Horizontal offset of a workspace's tiles while `active` is on screen. Higher workspaces wait to the right.
    static func offset(space: Int, active: Int, width: CGFloat) -> CGFloat { CGFloat(space - active) * width }

    /// R22d w-NEW-D1: each workspace is clipped to its own page. A Scrolling column sticking past the right edge (even
    /// 4 pt) used to ride along when its workspace slid one page left and showed on the next workspace as a dead ghost
    /// terminal. Returns the page in the window's own coordinates, for a mask; a window fully on its page is untouched.
    static func pageClip(frame: CGRect, page: CGRect) -> CGRect {
        page.offsetBy(dx: -frame.minX, dy: -frame.minY)
    }

    /// The part of a window its own page shows (what the mask leaves), in page coordinates.
    static func shownPart(frame: CGRect, page: CGRect) -> CGRect { frame.intersection(page) }

    /// Which way the outgoing workspace leaves: moving to a higher workspace pushes it left.
    static func direction(from old: Int, to new: Int) -> Direction { new > old ? .left : (new < old ? .right : .none) }
}

/// 1-to-1 finger-follow 3-finger touchscreen workspace drag. The strip tracks the fingers exactly; dragging past the
/// first or last navigable workspace rubber-bands; release snaps (StockMotion.workspaceSlide, never a spring) either to
/// the neighbour or back home. Pure state so the feel is unit-tested; the window gesture only feeds it samples.
struct WorkspaceDrag: Equatable {
    enum Axis: Equatable { case undecided, horizontal, vertical }

    /// Travel (pt) before the drag commits to an axis; vertical intent locks the drag out for the whole gesture.
    static let axisSlop: CGFloat = 10
    /// Horizontal travel must beat vertical by this ratio to claim the gesture (same as the swipe machine).
    static let dominance: CGFloat = 1.35
    /// Released past this share of the width, the drag commits to the neighbour.
    static let commitShare: CGFloat = 0.3
    /// A flick commits from this far (pt) when it is this fast (pt/s) in the drag's direction.
    static let flickDistance: CGFloat = 26, flickVelocity: CGFloat = 420
    /// Rubber-band stiffness (UIScrollView's constant): the further past the edge, the less the strip moves.
    static let rubberBand: CGFloat = 0.55

    let width: CGFloat
    /// Whether a workspace exists before / after the active one in this display's range.
    let hasPrevious: Bool, hasNext: Bool
    private(set) var axis: Axis = .undecided

    init(width: CGFloat, hasPrevious: Bool, hasNext: Bool) {
        self.width = max(width, 1)
        self.hasPrevious = hasPrevious
        self.hasNext = hasNext
    }

    /// Damped travel past an edge: grows with `distance` but never reaches `width`.
    static func rubberBanded(_ distance: CGFloat, width: CGFloat) -> CGFloat {
        let d = abs(distance)
        let banded = (1 - 1 / (d * rubberBand / width + 1)) * width
        return distance < 0 ? -banded : banded
    }

    /// Strip offset (pt) for a finger translation, or nil while undecided / locked vertical (strip stays put).
    mutating func offset(for translation: CGPoint) -> CGFloat? {
        if axis == .undecided {
            let ax = abs(translation.x), ay = abs(translation.y)
            guard max(ax, ay) >= Self.axisSlop else { return nil }
            axis = ax > ay * Self.dominance ? .horizontal : .vertical
        }
        guard axis == .horizontal else { return nil }
        return clampedOffset(translation.x)
    }

    /// Fingers moving right (positive) reveal the previous workspace; left (negative) the next.
    func clampedOffset(_ x: CGFloat) -> CGFloat {
        let open = x > 0 ? hasPrevious : hasNext
        guard open else { return Self.rubberBanded(x, width: width) }
        return max(-width, min(width, x))
    }

    /// Release decision: the neighbour to snap to, or nil to snap back home.
    func settle(translation: CGPoint, velocity: CGPoint) -> WorkspaceSwipeDirection? {
        guard axis == .horizontal else { return nil }
        let x = translation.x
        guard x != 0 else { return nil }
        let direction: WorkspaceSwipeDirection = x < 0 ? .next : .previous
        guard direction == .next ? hasNext : hasPrevious else { return nil }
        let far = abs(x) >= width * Self.commitShare
        let flick = abs(x) >= Self.flickDistance && (x < 0 ? velocity.x <= -Self.flickVelocity : velocity.x >= Self.flickVelocity)
        let reversing = x < 0 ? velocity.x >= Self.flickVelocity : velocity.x <= -Self.flickVelocity
        return (far && !reversing) || flick ? direction : nil
    }
}

/// R22e w-NEW-E1: which windows draw a floating titlebar, and when it shows. The titlebar is drawn from the same
/// placement as its body, so the rule mirrors the body's own opacity.
enum WindowChrome {
    /// Windows on a floating workspace and popped-out tiles carry one (hidden while they sit tiled or fullscreen).
    static func carriesTitlebar(floatingSpace: Bool, popped: Bool) -> Bool { floatingSpace || popped }

    /// Shown while the window floats (z > 0) and is on screen, or slides in from a neighbouring page.
    static func showsTitlebar(z: Double, scratch: Bool, visible: Bool, hidden: Bool, slides: Bool) -> Bool {
        !scratch && z > 0 && (visible || (slides && !hidden))
    }

    /// R22f w-NEW-E1: a titlebar and its body are one page-sized container with one frame, one slide offset and one
    /// animation. The container's scale-in (0.87 → 1) is anchored on the window's centre, given as a unit point of
    /// the page, so it looks as the body-only scale did and the titlebar scales with it instead of staying put.
    static func scaleAnchor(of frame: CGRect, in page: CGRect) -> CGPoint {
        guard page.width > 0, page.height > 0 else { return CGPoint(x: 0.5, y: 0.5) }
        return CGPoint(x: (frame.midX - page.minX) / page.width, y: (frame.midY - page.minY) / page.height)
    }

    /// The whole window a titlebar-carrying placement draws: the titlebar band on top of the body.
    static func windowFrame(body: CGRect, titlebar: Bool, height: CGFloat) -> CGRect {
        titlebar ? CGRect(x: body.minX, y: body.minY - height, width: body.width, height: body.height + height) : body
    }
}
