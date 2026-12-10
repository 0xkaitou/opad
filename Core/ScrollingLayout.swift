import CoreGraphics
import Foundation

/// Omarchy 4.6 scrolling layout (Hyprland `scrolling`, `column_width = 0.49`): every window is a full-height column
/// on a horizontal strip and the strip scrolls so the focused column is centred. OPad clamps the strip to its
/// ends so no empty gutter shows when the first or last column is focused (Hyprland leaves it open).
/// Stateless: the offset is derived from the focused index, so there is nothing to persist.
enum ScrollingLayout {
    static let columnWidthShare: CGFloat = 0.49

    /// A lone window fills the area: a 49% column with nothing beside it left a stuck half-width window and an empty half
    /// (the "locked on the left half, blank right half" report). With two or more, every column keeps `columnWidthShare`.
    static func columnWidth(in area: CGRect, count: Int = 2) -> CGFloat {
        count == 1 ? area.width : (area.width * columnWidthShare).rounded(.down)
    }

    static func contentWidth(count: Int, in area: CGRect, gap: CGFloat = ShellGeometry.innerGap) -> CGFloat {
        guard count > 0 else { return 0 }
        return CGFloat(count) * columnWidth(in: area, count: count) + CGFloat(count - 1) * gap
    }

    /// How far the strip is scrolled (>= 0) with column `focus` centred, clamped to the strip.
    static func offset(focus: Int, count: Int, in area: CGRect, gap: CGFloat = ShellGeometry.innerGap) -> CGFloat {
        let content = contentWidth(count: count, in: area, gap: gap)
        guard count > 1, content > area.width else { return 0 }
        let width = columnWidth(in: area, count: count)
        let index = min(max(focus, 0), count - 1)
        let centred = CGFloat(index) * (width + gap) - (area.width - width) / 2
        return min(max(centred, 0), content - area.width)
    }

    /// The furthest the strip can scroll: its right end flush with the area's right edge.
    static func maxOffset(count: Int, in area: CGRect, gap: CGFloat = ShellGeometry.innerGap) -> CGFloat {
        max(0, contentWidth(count: count, in: area, gap: gap) - area.width)
    }

    /// A free-scroll offset clamped to the strip's ends, so no gutter shows past the first or last column.
    static func clamp(_ proposed: CGFloat, count: Int, in area: CGRect, gap: CGFloat = ShellGeometry.innerGap) -> CGFloat {
        guard proposed.isFinite else { return 0 }
        return min(max(proposed, 0), maxOffset(count: count, in: area, gap: gap))
    }

    /// One frame per id in strip order (area coordinates). Frames may lie outside `area`; see `isVisible`.
    /// `scroll` (a free-scroll offset) overrides the focus-centred offset when set.
    static func frames(ids: [UUID], focus: UUID?, in area: CGRect, gap: CGFloat = ShellGeometry.innerGap,
                       scroll: CGFloat? = nil) -> [(UUID, CGRect)] {
        let width = columnWidth(in: area, count: ids.count)
        let shift = scroll.map { clamp($0, count: ids.count, in: area, gap: gap) }
            ?? offset(focus: focus.flatMap { ids.firstIndex(of: $0) } ?? 0, count: ids.count, in: area, gap: gap)
        return ids.enumerated().map { index, id in
            (id, CGRect(x: area.minX + CGFloat(index) * (width + gap) - shift, y: area.minY, width: width, height: area.height))
        }
    }

    static func isVisible(_ frame: CGRect, in area: CGRect) -> Bool { frame.intersects(area) }
}

extension Workspace {
    var isScrolling: Bool { mode == .scrolling }

    /// Strip order is tree order, so a window added next to the focus lands to its right.
    func scrollingFrames(in area: CGRect) -> [(Tile, CGRect)] {
        guard isScrolling, let tiles = root?.tiles else { return [] }
        let byID = Dictionary(uniqueKeysWithValues: tiles.map { ($0.id, $0) })
        return ScrollingLayout.frames(ids: tiles.map(\.id), focus: focus, in: area, scroll: stripScroll.map { CGFloat($0) }).compactMap { id, frame in byID[id].map { ($0, frame) } }
    }

    /// The strip offset currently shown: the free scroll if set, else the focus-centred one.
    func stripOffset(in area: CGRect) -> CGFloat {
        let ids = root?.tiles.map(\.id) ?? []
        if let stripScroll { return ScrollingLayout.clamp(CGFloat(stripScroll), count: ids.count, in: area) }
        return ScrollingLayout.offset(focus: focus.flatMap { ids.firstIndex(of: $0) } ?? 0, count: ids.count, in: area)
    }

    /// Trackpad / touch scroll of the strip by `dx` points (positive reveals columns to the right), clamped to its
    /// ends. Returns false when there is nothing to scroll (not scrolling, or every column already fits).
    @discardableResult mutating func scrollStrip(by dx: CGFloat, in area: CGRect) -> Bool {
        guard isScrolling, !isFullscreen, let count = root?.tiles.count,
              ScrollingLayout.maxOffset(count: count, in: area) > 0 else { return false }
        let next = ScrollingLayout.clamp(stripOffset(in: area) + dx, count: count, in: area)
        stripScroll = Double(next)
        return true
    }

    /// niri-style snap after a free scroll: settles on the nearest column-centred offset (clamped to the strip ends).
    mutating func snapStrip(in area: CGRect) {
        guard isScrolling, !isFullscreen, stripScroll != nil, let count = root?.tiles.count, count > 1 else { return }
        let current = stripOffset(in: area)
        let best = (0..<count).map { ScrollingLayout.offset(focus: $0, count: count, in: area) }
            .min { abs($0 - current) < abs($1 - current) } ?? current
        stripScroll = Double(best)
    }

    /// Left/right moves focus (or swaps the column) along the strip; up/down do nothing.
    @discardableResult mutating func moveScrolling(_ direction: Direction, swap: Bool = false) -> Bool {
        guard isScrolling, let root, direction == .left || direction == .right else { return false }
        let tiles = root.tiles
        guard let index = tiles.firstIndex(where: { $0.id == focus }) else { return false }
        let target = index + (direction == .right ? 1 : -1)
        guard tiles.indices.contains(target) else { return false }
        if swap { self.root = root.swapping(tiles[index], tiles[target]) } else { focus = tiles[target].id }
        stripScroll = nil
        return true
    }
}

/// Turns a running pan translation into strip scroll steps. The first few points lock the axis, so a mostly vertical
/// scroll (terminal scrollback, a web page) never drags the strip sideways. Dragging content left reveals the
/// columns to the right, like a trackpad scroll of any horizontal list.
struct StripScrollGesture {
    enum Axis: Equatable { case undecided, horizontal, vertical }
    static let lockDistance: CGFloat = 6
    private(set) var axis = Axis.undecided
    private var last = CGPoint.zero

    /// Offset delta for this step (positive scrolls the strip right), or nil while undecided or vertical.
    mutating func step(translation t: CGPoint) -> CGFloat? {
        switch axis {
        case .vertical: return nil
        case .horizontal:
            let dx = last.x - t.x
            last = t
            return dx
        case .undecided:
            guard hypot(t.x, t.y) >= Self.lockDistance else { return nil }
            axis = abs(t.x) > abs(t.y) ? .horizontal : .vertical
            guard axis == .horizontal else { return nil }
            last = t
            return -t.x
        }
    }
}
