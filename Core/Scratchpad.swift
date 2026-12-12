import Foundation
import CoreGraphics

struct Scratchpad: Codable, Equatable {
    var tile: Tile
    var visible: Bool
    var monocle = false
    var origin: Origin?

    struct Origin: Codable, Equatable {
        var workspace: Int
        var slot: Slot?
    }

    // Closing a BSP leaf collapses its parent. Its sibling's persistent ID
    // anchors reconstruction even after ancestors resize or unrelated leaves move.
    struct Slot: Codable, Equatable {
        var parent: UUID
        var sibling: UUID
        var axis: AxisSplit
        var ratio: Double
        var first: Bool
    }

    static func frame(in area: CGRect, monocle: Bool) -> CGRect {
        guard !monocle else { return area }
        func snap(_ value: CGFloat) -> CGFloat { (value * 2).rounded() / 2 }
        let width = snap(area.width * 0.75), height = snap(area.height * 0.75)
        return CGRect(x: snap(area.midX - width / 2), y: snap(area.midY - height / 2), width: width, height: height)
    }
}

private extension Node {
    var nodeID: UUID {
        switch self {
        case .leaf(let tile): return tile.id
        case .split(let id, _, _, _, _): return id
        }
    }
    func slot(for tile: UUID) -> Scratchpad.Slot? {
        guard case let .split(id, axis, ratio, a, b) = self else { return nil }
        if a.nodeID == tile || b.nodeID == tile {
            let first = a.nodeID == tile
            return .init(parent: id, sibling: first ? b.nodeID : a.nodeID, axis: axis, ratio: ratio, first: first)
        }
        return a.slot(for: tile) ?? b.slot(for: tile)
    }

    func restoring(_ tile: Tile, to slot: Scratchpad.Slot) -> Node? {
        if nodeID == slot.sibling {
            let leaf = Node.leaf(tile)
            return .split(slot.parent, slot.axis, slot.ratio, slot.first ? leaf : self, slot.first ? self : leaf)
        }
        guard case let .split(id, axis, ratio, a, b) = self else { return nil }
        if let branch = a.restoring(tile, to: slot) { return .split(id, axis, ratio, branch, b) }
        if let branch = b.restoring(tile, to: slot) { return .split(id, axis, ratio, a, branch) }
        return nil
    }
}

extension Desktop {
    var focusedTile: Tile? {
        if let scratchpad, scratchpad.visible { return scratchpad.tile }
        if let guestTile { return guestTile }
        // A minimized (hidden) focus is no current tile: chords and keys never act on a window the user cannot see.
        guard let focus = current.visibleFocus else { return nil }
        return current.root?.tiles.first { $0.id == focus }
    }

    mutating func toggleScratchpad(defaultHost: String? = nil) {
        if scratchpad != nil { scratchpad?.visible.toggle() }
        else { scratchpad = Scratchpad(tile: Tile(kind: .terminal, address: defaultHost), visible: true) }
    }

    @discardableResult mutating func moveScratchpad(in bounds: CGRect) -> Bool {
        if let pad = scratchpad, pad.visible { return returnScratchpad(pad, in: bounds) }
        // R22h w-G1 audit: only a window of the active workspace moves; a guest pop-out (owned elsewhere) is not in
        // `current.root`, and closing `current`'s focus for it would lose that window and copy the guest.
        guard let tile = focusedTile, let root = current.root, root.tiles.contains(where: { $0.id == tile.id }) else { return false }
        var origin: Scratchpad.Origin?
        if let previous = scratchpad {
            current.root = root.replacing(tile.id) { _ in .leaf(previous.tile) }
            // Drop floating/popout bookkeeping for the tile moving into the scratchpad, and float the incoming one if needed.
            current.pruneFloating()
            current.floatNewTile(previous.tile.id, in: bounds)
            current.focus = previous.tile.id
            // The old slot is now occupied; move-back will split the focused leaf.
        } else {
            origin = .init(workspace: active, slot: root.slot(for: tile.id))
            current.close()
        }
        scratchpad = Scratchpad(tile: tile, visible: true, origin: origin)
        return true
    }

    private mutating func returnScratchpad(_ pad: Scratchpad, in bounds: CGRect) -> Bool {
        if let origin = pad.origin, spaces.indices.contains(origin.workspace) {
            let index = origin.workspace
            if let slot = origin.slot, let root = spaces[index].root, root.tiles.count < 8,
               let restored = root.restoring(pad.tile, to: slot),
               spaces[index].isScrolling || spaces[index].isFloating
                || restored.layout(in: bounds, gap: ShellGeometry.innerGap).allSatisfy({ $0.1.width >= 160 && $0.1.height >= 100 }) {
                spaces[index].root = restored
                spaces[index].floatNewTile(pad.tile.id, in: bounds)
                spaces[index].focus = pad.tile.id
                active = index
                scratchpad = nil
                return true
            }
            if origin.slot == nil, spaces[index].root == nil, spaces[index].add(pad.tile, in: bounds) {
                spaces[index].floatNewTile(pad.tile.id, in: bounds)
                active = index
                scratchpad = nil
                return true
            }
        }
        guard current.add(pad.tile, in: bounds) else { return false }
        current.floatNewTile(pad.tile.id, in: bounds)
        scratchpad = nil
        return true
    }
}
