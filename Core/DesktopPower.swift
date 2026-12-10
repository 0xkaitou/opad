import Foundation
import CoreGraphics

extension Node {
    static let resizeMinRatio: Double = 0.15
    static let resizeMaxRatio: Double = 0.85

    struct SplitMatch: Equatable {
        let id: UUID
        let axis: AxisSplit
        let ratio: Double
        let inFirst: Bool
    }

    func contains(tile id: UUID) -> Bool {
        switch self {
        case .leaf(let tile): return tile.id == id
        case .split(_, _, _, let a, let b): return a.contains(tile: id) || b.contains(tile: id)
        }
    }

    /// Nearest enclosing split containing `tileID` (or nil if the leaf is root).
    func parentSplit(containing tileID: UUID) -> SplitMatch? {
        switch self {
        case .leaf:
            return nil
        case let .split(id, axis, ratio, a, b):
            if a.contains(tile: tileID) {
                return a.parentSplit(containing: tileID) ?? SplitMatch(id: id, axis: axis, ratio: ratio, inFirst: true)
            }
            if b.contains(tile: tileID) {
                return b.parentSplit(containing: tileID) ?? SplitMatch(id: id, axis: axis, ratio: ratio, inFirst: false)
            }
            return nil
        }
    }

    /// Nearest enclosing split along `axis` containing `tileID`.
    func enclosingSplit(containing tileID: UUID, matching targetAxis: AxisSplit) -> SplitMatch? {
        switch self {
        case .leaf:
            return nil
        case let .split(id, axis, ratio, a, b):
            if a.contains(tile: tileID) {
                if let deeper = a.enclosingSplit(containing: tileID, matching: targetAxis) { return deeper }
                return axis == targetAxis ? SplitMatch(id: id, axis: axis, ratio: ratio, inFirst: true) : nil
            }
            if b.contains(tile: tileID) {
                if let deeper = b.enclosingSplit(containing: tileID, matching: targetAxis) { return deeper }
                return axis == targetAxis ? SplitMatch(id: id, axis: axis, ratio: ratio, inFirst: false) : nil
            }
            return nil
        }
    }

    /// Flips the immediate parent split axis of `tileID` between columns and rows.
    func togglingSplit(for tileID: UUID) -> Node {
        guard let parent = parentSplit(containing: tileID) else { return self }
        return togglingSplit(id: parent.id)
    }

    private func togglingSplit(id targetID: UUID) -> Node {
        switch self {
        case .leaf:
            return self
        case let .split(id, axis, ratio, a, b):
            if id == targetID {
                let flipped: AxisSplit = axis == .columns ? .rows : .columns
                return .split(id, flipped, ratio, a, b)
            }
            return .split(id, axis, ratio, a.togglingSplit(id: targetID), b.togglingSplit(id: targetID))
        }
    }
}

extension Workspace {
    var isFullscreen: Bool {
        get { fullscreen == true }
        set { fullscreen = newValue ? true : nil }
    }

    /// Tiled/monocle fullscreen of the focused window. Scrolling has no monocle, so it is a no-op there rather
    /// than a hidden flag that fires on the next switch to tiling.
    @discardableResult mutating func toggleMonocle() -> Bool {
        guard visibleFocus != nil, !isScrolling else { return false }
        monocle.toggle()
        return true
    }

    @discardableResult mutating func toggleFullscreen() -> Bool {
        guard visibleFocus != nil, root != nil else { // R22b w-NEW-2: no ghost fullscreen of a minimized window
            fullscreen = nil
            return false
        }
        isFullscreen.toggle()
        return isFullscreen
    }

    /// Keyboard BSP pane resize (Option+Ctrl+H/J/K/L, or Shift for 1% fine step).
    /// Moves the nearest enclosing split divider along the requested axis, clamped 0.15...0.85.
    @discardableResult mutating func resize(_ direction: Direction, step: Double = 0.05, in bounds: CGRect) -> Bool {
        guard !monocle, !isFullscreen, let root, let focused = focus else { return false }
        let axis: AxisSplit = (direction == .left || direction == .right) ? .columns : .rows
        let match = root.enclosingSplit(containing: focused, matching: axis)
        guard let match else { return false }
        let delta: Double
        switch direction {
        case .right, .down: delta = abs(step)
        case .left, .up: delta = -abs(step)
        }
        let targetRatio = min(Node.resizeMaxRatio, max(Node.resizeMinRatio, match.ratio + delta))
        let candidate = root.resized(match.id, ratio: targetRatio, in: bounds)
        guard candidate != root,
              candidate.layout(in: bounds, gap: ShellGeometry.innerGap).allSatisfy({ $0.1.width >= 160 && $0.1.height >= 100 }) else {
            return false
        }
        self.root = candidate
        return true
    }

    /// Toggles the focused tile's parent split orientation between horizontal and vertical.
    @discardableResult mutating func toggleSplit(in bounds: CGRect) -> Bool {
        guard !monocle, !isFullscreen, let root, let focused = focus else { return false }
        let candidate = root.togglingSplit(for: focused)
        guard candidate != root else { return false }
        let frames = candidate.layout(in: bounds, gap: ShellGeometry.innerGap)
        guard frames.allSatisfy({ $0.1.width >= 160 && $0.1.height >= 100 }) else { return false }
        self.root = candidate
        return true
    }

    /// Cycles focus across the tiles in this workspace (wrapping around).
    /// R24j w-K1: `skipping` windows another workspace's pinned pop-out hides are passed over too.
    @discardableResult mutating func cycleFocus(forward: Bool, skipping covered: Set<UUID> = []) -> UUID? {
        // Minimized (hidden) windows are skipped: cycling must never land focus on a window the user cannot see.
        let hidden = Set(floating?.minimized ?? []).union(covered.subtracting([focus].compactMap { $0 }))
        guard let tiles = root?.tiles.filter({ !hidden.contains($0.id) }), !tiles.isEmpty else { return focus }
        guard let currentIndex = tiles.firstIndex(where: { $0.id == focus }) else {
            focus = tiles[0].id // nothing visible was focused (all others minimized): take the first visible window
            return focus
        }
        guard tiles.count > 1 else { return focus }
        let nextIndex = (currentIndex + (forward ? 1 : tiles.count - 1)) % tiles.count
        focus = tiles[nextIndex].id
        return focus
    }
}
