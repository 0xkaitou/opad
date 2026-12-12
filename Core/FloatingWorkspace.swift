import CoreGraphics
import Foundation

/// Floating-mode state of one workspace: a frame per tile (area coordinates), a back-to-front stack, and minimized ids.
struct FloatingState: Codable, Equatable {
    var frames: [UUID: CGRect] = [:]
    /// Back to front; the last id is on top.
    var order: [UUID] = []
    var minimized: [UUID] = []
    /// Windows opened so far; drives the cascade step.
    var opened = 0
    /// Pre-maximize frames of windows the titlebar double-click maximized; nil while none is.
    var restore: [UUID: CGRect]?
    /// Windows tiled one by one with the titlebar's ◫ button while the workspace stays floating (no titlebar, in the BSP).
    var tiled: [UUID]?
    /// Where a tiled window was floating, so floating it again puts it back (workspace-modes.lua `place` otherwise).
    var lastFrames: [UUID: CGRect]?
}

/// `omarchy-hyprland-window-tile`: the first ◫ click says which key floats a window again, and never again.
enum WindowTileHint {
    static let defaultsKey = "window-tile-hinted"
    static let glyph = "\u{F106C}"
    static let title = "Window tiled"
    static let replaceKey = "window-tile-hint"
    /// OPad's binding for the float toggle (upstream: Super + T).
    static let floatShortcut = "Option + T"
    static func body(floatShortcut: String = WindowTileHint.floatShortcut) -> String { "Float it again using \(floatShortcut)." }
    static func shouldShow(hinted: Bool) -> Bool { !hinted }
}

extension Workspace {
    var mode: WorkspaceLayoutMode { layoutMode ?? .tiling }
    var isFloating: Bool { mode == .floating }

    /// Switches layout. Tiled -> floating keeps each window near its tiled spot (`FloatingLayout.floatedFrame`);
    /// floating -> tiled keeps the BSP tree (it was never discarded) and drops floating state.
    mutating func setMode(_ new: WorkspaceLayoutMode, in area: CGRect) {
        guard new != mode else { return }
        if new == .floating {
            var state = FloatingState()
            for (tile, spot) in tiledFrames(in: area) {
                state.frames[tile.id] = FloatingLayout.floatedFrame(from: spot, in: area, cascadeIndex: state.opened)
                state.order.append(tile.id)
                state.opened += 1
            }
            // Tiles already popped out keep their spot and stay above the rest.
            for (tile, frame) in popoutFrames(in: area) {
                state.frames[tile.id] = frame
                state.order.append(tile.id)
                state.opened += 1
            }
            if let focus { state.order = FloatingLayout.raised(focus, in: state.order) }
            floating = state
            // Pop-outs stay recorded: they were floating on their own account, so the mode never claims them
            // and they are still floating when it ends (workspace-modes.lua `float_for_mode` / `tile_for_mode`).
            monocle = false
            layoutMode = .floating
        } else {
            // Unclaimed windows (popped out before the mode began) stay floating, where the user left them.
            if var pops = popouts, let state = floating {
                for id in pops.order {
                    if let frame = state.frames[id], !(state.tiled ?? []).contains(id) { pops.frames[id] = frame }
                }
                popouts = pops
            }
            floating = nil
            if new == .scrolling {
                popouts = nil
                monocle = false
                fullscreen = nil
            }
            layoutMode = new == .tiling ? nil : new
            // R22c w-NEW-W2: leaving a floating workspace whose windows were all minimized left focus nil, so the tiled
            // windows showed with nothing focused and typed keys went nowhere. Focus a visible tile again.
            if focus == nil { focus = root?.tiles.first?.id }
        }
    }

    /// Windows on screen: the visible floating ones plus any tiled one on a floating workspace (not minimized). A floating
    /// workspace whose windows are all tiled is occupied too, so a `first-app` dock tucks.
    func visibleWindowCount(in area: CGRect) -> Int {
        guard isFloating else { return root?.tiles.count ?? 0 }
        let minimized = Set(floating?.minimized ?? [])
        let tiled = (floating?.tiled ?? []).filter { id in !minimized.contains(id) && root?.tiles.contains { $0.id == id } == true }
        return floatingFrames(in: area).count + tiled.count
    }

    /// Visible windows back-to-front with their frames, for rendering and hit testing. Minimized windows are omitted.
    func floatingFrames(in area: CGRect) -> [(Tile, CGRect)] {
        guard isFloating, let state = floating else { return [] }
        let tiles = Dictionary(uniqueKeysWithValues: (root?.tiles ?? []).map { ($0.id, $0) })
        return state.order.compactMap { id in
            guard let tile = tiles[id], !state.minimized.contains(id) else { return nil }
            let frame = FloatingLayout.clamped(state.frames[id] ?? FloatingLayout.openFrame(in: area, cascadeIndex: 0), in: area)
            return (tile, frame)
        }
    }

    /// Registers a tile added to the tree while floating: opens centred with the cascade step.
    mutating func floatNewTile(_ id: UUID, in area: CGRect) {
        guard isFloating else { return }
        var state = floating ?? FloatingState()
        guard state.frames[id] == nil else { return }
        // A new window leaves any maximized sibling at its normal size (workspace-modes.lua `unmaximize_others`).
        for (other, previous) in state.restore ?? [:] { state.frames[other] = FloatingLayout.clamped(previous, in: area) }
        state.restore = nil
        // R24f P2-1: a plain new window (⌥Return) steps past every titlebar it would cover, as TUIs and pop-outs do; the
        // four-slot cascade wrapped and the 5th terminal landed exactly on the 1st.
        let others = state.order.compactMap { other in state.minimized.contains(other) ? nil : state.frames[other] }
        state.frames[id] = FloatingLayout.freeSlot(for: FloatingLayout.openFrame(in: area, cascadeIndex: state.opened),
                                                   avoiding: others, in: area, covers: TUIFloatRule.coversTitlebar)
        state.order = FloatingLayout.raised(id, in: state.order)
        state.opened += 1
        floating = state
    }

    mutating func raiseFloating(_ id: UUID) {
        guard var state = floating, state.order.contains(id) else { return }
        state.minimized.removeAll { $0 == id }
        state.order = FloatingLayout.raised(id, in: state.order)
        floating = state
        focus = id
    }

    mutating func setFloatingFrame(_ id: UUID, _ frame: CGRect, in area: CGRect) {
        guard var state = floating else { return }
        state.frames[id] = FloatingLayout.clamped(frame, in: area)
        // Moving or resizing a maximized window by hand makes its new frame the real one.
        state.restore?.removeValue(forKey: id)
        if state.restore?.isEmpty == true { state.restore = nil }
        floating = state
    }

    /// ⌥⌃H/J/K/L on a floating or popped-out focused window: grow or shrink it from its bottom-right corner by `step`
    /// (upstream `resizeactive`), left/up shrinking. False when the focus is a tiled window, which moves BSP dividers.
    @discardableResult mutating func resizeFocusedFloat(_ direction: Direction, step: CGFloat, in area: CGRect) -> Bool {
        guard let id = focus else { return false }
        let delta: (CGFloat, CGFloat)
        switch direction {
        case .left: delta = (-step, 0)
        case .right: delta = (step, 0)
        case .up: delta = (0, -step)
        case .down: delta = (0, step)
        }
        if isFloating, !isTiledOnFloating(id), (root?.tiles ?? []).contains(where: { $0.id == id }) {
            let current = FloatingLayout.clamped(floating?.frames[id] ?? FloatingLayout.openFrame(in: area, cascadeIndex: 0), in: area)
            setFloatingFrame(id, FloatingLayout.resizedByKeys(current, dx: delta.0, dy: delta.1, in: area), in: area)
            return true
        }
        if let current = popouts?.frames[id] {
            setPopoutFrame(id, FloatingLayout.resizedByKeys(current, dx: delta.0, dy: delta.1, in: area), in: area)
            return true
        }
        return false
    }

    func isMaximized(_ id: UUID) -> Bool { floating?.restore?[id] != nil }

    /// Titlebar double-click: maximize to the area, or put the window back where it was before.
    mutating func toggleMaximized(_ id: UUID, in area: CGRect) {
        guard var state = floating, state.order.contains(id) else { return }
        var restore = state.restore ?? [:]
        if let previous = restore.removeValue(forKey: id) {
            state.frames[id] = FloatingLayout.clamped(previous, in: area)
        } else {
            restore[id] = state.frames[id] ?? FloatingLayout.openFrame(in: area, cascadeIndex: 0)
            state.frames[id] = FloatingLayout.maximized(in: area)
        }
        state.restore = restore.isEmpty ? nil : restore
        state.order = FloatingLayout.raised(id, in: state.order)
        floating = state
        focus = id
    }

    mutating func setMinimized(_ id: UUID, _ minimized: Bool) {
        guard var state = floating else { return }
        // A tiled window of a floating workspace has no titlebar to minimize into; minimizing would hide it from the dock count
        // and bring it back as a ghost titlebar-only window. It ignores minimize.
        if minimized, state.tiled?.contains(id) == true { return }
        state.minimized.removeAll { $0 == id }
        if minimized {
            state.minimized.append(id)
            if focus == id { fullscreen = nil } // a minimized fullscreen window must not hand fullscreen to the next one
            // R22b w-NEW-1/2, d-N2: with every window minimized nothing is focused. Leaving focus on the hidden window let
            // ⌥⇧N copy it into two workspaces, ⌥F draw it as a ghost fullscreen and typed keys reach its terminal.
            if focus == id { focus = state.order.last(where: { !state.minimized.contains($0) }) ?? state.tiled?.last }
        } else {
            state.order = FloatingLayout.raised(id, in: state.order)
            focus = id
        }
        floating = state
    }

    // MARK: Mixed tiled + floating windows on one floating workspace

    func isTiledOnFloating(_ id: UUID) -> Bool { floating?.tiled?.contains(id) == true }

    /// The focus when the user can see it: nil while the focused window is minimized (hidden) on a floating workspace.
    var visibleFocus: UUID? {
        guard let focus else { return nil }
        return floating?.minimized.contains(focus) == true ? nil : focus
    }

    /// Titlebar ◫ / the float hotkey on a floating window: tile only THIS window. It drops its titlebar and joins
    /// the BSP behind the windows still floating; the workspace stays floating.
    @discardableResult mutating func tileFloating(_ id: UUID) -> Bool {
        guard isFloating, var state = floating, state.order.contains(id) else { return false }
        state.lastFrames = (state.lastFrames ?? [:]).merging([id: state.restore?[id] ?? state.frames[id] ?? .zero]) { _, new in new }
        state.restore?.removeValue(forKey: id)
        if state.restore?.isEmpty == true { state.restore = nil }
        state.order.removeAll { $0 == id }
        state.minimized.removeAll { $0 == id }
        state.tiled = (state.tiled ?? []).filter { $0 != id } + [id]
        floating = state
        tuck(id) // a pop-out that is tiled leaves the floating layer for good
        focus = id
        return true
    }

    /// Float a tiled window of a floating workspace again: back to where it floated, else near its tiled spot.
    @discardableResult mutating func floatTiled(_ id: UUID, in area: CGRect) -> Bool {
        guard isFloating, var state = floating, state.tiled?.contains(id) == true else { return false }
        let spot = floatingTiledFrames(in: area).first { $0.0.id == id }?.1 ?? area
        let frame = state.lastFrames?[id].map { FloatingLayout.clamped($0, in: area) }
            ?? FloatingLayout.floatedFrame(from: spot, in: area, cascadeIndex: state.opened)
        state.tiled = state.tiled?.filter { $0 != id }
        if state.tiled?.isEmpty == true { state.tiled = nil }
        state.lastFrames?.removeValue(forKey: id)
        if state.lastFrames?.isEmpty == true { state.lastFrames = nil }
        state.frames[id] = frame
        state.order = FloatingLayout.raised(id, in: state.order)
        state.opened += 1
        floating = state
        focus = id
        return true
    }

    /// The float hotkey on a floating workspace: a floating window tiles, a tiled one floats.
    @discardableResult mutating func toggleFloatSingle(_ id: UUID, in area: CGRect) -> Bool {
        isTiledOnFloating(id) ? floatTiled(id, in: area) : tileFloating(id)
    }

    /// The individually tiled windows of a floating workspace, laid out among themselves (zero titlebars, 50/50 for two).
    func floatingTiledFrames(in area: CGRect) -> [(Tile, CGRect)] {
        guard isFloating, let tiled = floating?.tiled, !tiled.isEmpty else { return [] }
        var node = root
        for tile in root?.tiles ?? [] where !tiled.contains(tile.id) { node = node?.replacing(tile.id) { _ in nil } }
        return node?.layout(in: area, gap: ShellGeometry.innerGap) ?? []
    }

    /// Drops floating bookkeeping for tiles no longer in the tree.
    mutating func pruneFloating() {
        prunePopouts()
        guard var state = floating else { return }
        let live = Set((root?.tiles ?? []).map(\.id))
        state.frames = state.frames.filter { live.contains($0.key) }
        state.order.removeAll { !live.contains($0) }
        state.minimized.removeAll { !live.contains($0) }
        state.tiled = state.tiled?.filter { live.contains($0) }
        if state.tiled?.isEmpty == true { state.tiled = nil }
        state.lastFrames = state.lastFrames?.filter { live.contains($0.key) }
        if state.lastFrames?.isEmpty == true { state.lastFrames = nil }
        state.restore = state.restore?.filter { live.contains($0.key) }
        if state.restore?.isEmpty == true { state.restore = nil }
        floating = state
    }
}
