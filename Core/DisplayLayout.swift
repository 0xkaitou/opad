import Foundation

struct DisplayMemory: Codable, Equatable {
    var externalScratchpad: Scratchpad?
    var paired: Bool?
    var parkedScratchWorkspace: Int?
    var externalWorkspace = 0
    var tabletWorkspace = 5
    var saved: [Workspace] = []
    var returned: [UUID:Int] = [:]
}

extension Desktop {
    /// Try each leaf before declaring a workspace full. Preserve focus on failure.
    @discardableResult mutating func insertDisplayTile(_ tile:Tile, into index:Int, bounds:CGRect) -> Bool {
        var proposed = spaces[index]
        let focus = proposed.focus
        let candidates = (proposed.root?.layout(in:bounds,gap:ShellGeometry.innerGap) ?? []).sorted { $0.1.width*$0.1.height > $1.1.width*$1.1.height }
        for candidate in [focus] + candidates.map({Optional($0.0.id)}) {
            proposed.focus = candidate
            if proposed.add(tile,in:bounds) { spaces[index] = proposed; return true }
        }
        return false
    }

    @discardableResult mutating func transferDisplayTile(_ tile:Tile, from:Int, into:Int, bounds:CGRect) -> Bool {
        guard from != into, spaces[from].root?.tiles.contains(where:{$0.id == tile.id}) == true,
              insertDisplayTile(tile,into:into,bounds:bounds) else { return false }
        let oldFocus = spaces[from].focus
        spaces[from].focus = tile.id
        spaces[from].close()
        if let oldFocus, spaces[from].root?.tiles.contains(where:{$0.id == oldFocus}) == true { spaces[from].focus = oldFocus }
        return true
    }

    mutating func joinDisplays(tabletBounds:CGRect) {
        var memory = displayMemory ?? DisplayMemory()
        if let slot = memory.parkedScratchWorkspace, spaces.indices.contains(slot), let pad = memory.externalScratchpad {
            if let tile = spaces[slot].root?.tiles.first(where: { $0.id == pad.tile.id }) {
                memory.externalScratchpad?.tile = tile
                let focus = spaces[slot].focus
                spaces[slot].focus = tile.id
                spaces[slot].close()
                if let focus, spaces[slot].root?.tiles.contains(where: { $0.id == focus }) == true { spaces[slot].focus = focus }
            } else { memory.externalScratchpad = nil }
            memory.parkedScratchWorkspace = nil
        }
        memory.paired = true
        // Reclaim tiles only while they still exist in the workspace where unplug put them.
        for (source,snapshot) in memory.saved.prefix(5).enumerated() {
            let prior = snapshot.root?.tiles ?? []
            let current = spaces[source].root?.tiles ?? []
            if current.allSatisfy({ t in prior.contains(where:{$0.id == t.id}) }) {
                var restored = snapshot
                for savedTile in prior {
                    let id = savedTile.id
                    if let updated = current.first(where:{$0.id == id}) {
                        restored.root = restored.root?.replacing(id){ _ in .leaf(updated) }
                    } else if let dest = memory.returned[id], (5..<9).contains(dest),
                              let updated = spaces[dest].root?.tiles.first(where:{$0.id == id}) {
                        restored.root = restored.root?.replacing(id){ _ in .leaf(updated) }
                        let focus = spaces[dest].focus
                        spaces[dest].focus = id; spaces[dest].close()
                        if let focus, spaces[dest].root?.tiles.contains(where:{$0.id == focus}) == true { spaces[dest].focus = focus }
                    } else {
                        restored.root = restored.root?.replacing(id){ _ in nil }
                    }
                }
                if restored.root?.tiles.contains(where:{$0.id == restored.focus}) != true { restored.focus = restored.root?.tiles.first?.id }
                if restored.root == nil { restored.monocle = false }
                spaces[source] = restored
            }
        }
        memory.returned.removeAll(); memory.saved.removeAll()
        if (5..<9).contains(active) { memory.tabletWorkspace = active }
        else if displayMemory == nil { memory.externalWorkspace = active }
        for src in 0..<5 {
            for tile in (spaces[src].root?.tiles ?? []) where tile.kind == .pencil {
                for dst in 5..<9 where transferDisplayTile(tile,from:src,into:dst,bounds:tabletBounds) { break }
            }
        }
        active = min(8,max(5,memory.tabletWorkspace))
        displayMemory = memory
    }

    mutating func leaveDisplays(external:Int,tablet:Int,tabletBounds:CGRect) {
        var memory = DisplayMemory(externalWorkspace:external,tabletWorkspace:tablet)
        memory.externalScratchpad = displayMemory?.externalScratchpad
        memory.paired = false
        memory.saved = Array(spaces.prefix(5))
        for src in 0..<5 {
            for tile in spaces[src].root?.tiles ?? [] {
                for dst in 5..<9 where transferDisplayTile(tile,from:src,into:dst,bounds:tabletBounds) {
                    memory.returned[tile.id] = dst
                    break
                }
                // All nine workspaces are available on iPad now. When 6–9 are
                // saturated, leaving the tile in its original slot preserves it.
            }
        }
        if let tile = memory.externalScratchpad?.tile {
            // The scratch tile remains reachable on the tablet after unplugging.
            for index in Array(5..<9) + Array(0..<5) where insertDisplayTile(tile, into: index, bounds: tabletBounds) {
                memory.parkedScratchWorkspace = index
                break
            }
        }
        displayMemory = memory; active = tablet
    }
}
