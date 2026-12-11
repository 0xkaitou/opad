import Foundation
import CoreGraphics

enum ShellGeometry {
    /// Gap between sibling tiles. Hyprland applies `gaps_in = 5` to every window, so neighbours sit 2 x 5 = 10 apart
    /// (the same as `gaps_out`).
    static let innerGap: CGFloat = 10
    /// Terminal content inset (stock alacritty/ghostty padding 14 x 14).
    static let terminalPadding: CGFloat = 14
    static let outerGap: CGFloat = 10
    static let borderWidth: CGFloat = 2
    /// Stock Omarchy (quattro) bar: `bar.size-horizontal` 26 at the 12 px base font.
    static let waybarHeight: CGFloat = 26
    static let quickKeysHeight: CGFloat = 36

    static func areaSize(for size: CGSize, quickKeys: Bool) -> CGSize {
        let strip = quickKeys ? quickKeysHeight + outerGap : 0
        return CGSize(width: max(0, size.width - 2 * outerGap),
                      height: max(0, size.height - waybarHeight - 2 * outerGap - strip))
    }
}

enum TileKind: String, Codable, CaseIterable {
    case terminal, web, pencil, settings
    case remoteDisplay = "remote-display"
    case gameStream = "game-stream"
    case notes
    case share
    case files
    case calculator
    case viewer
}
struct Tile: Codable, Identifiable, Equatable {
    var id = UUID()
    var kind: TileKind
    var address: String?
    var onboardingLocal: Bool?
    var tunnelSource: UUID?
    var tunnelHost: String?
    var tuiCommand: String?
    var tuiAppID: String?
    var tuiTitle: String?
    var webApp: Bool?
    /// Hidden from agents: its title and address are withheld, screenshots black it out, its text is refused.
    var `private`: Bool?
    var isPrivate: Bool { self.`private` == true }
    /// A Private (incognito) browser tile: a throwaway website data store, and its pages are never written back.
    var incognito: Bool?
    var isIncognito: Bool { incognito == true }
}
enum AxisSplit: String, Codable { case columns, rows }
enum Direction: String, CaseIterable { case left, down, up, right }

indirect enum Node: Codable, Equatable {
    case leaf(Tile)
    case split(UUID, AxisSplit, Double, Node, Node)

    func layout(in rect: CGRect, gap: CGFloat = 0) -> [(Tile, CGRect)] {
        switch self {
        case let .leaf(tile): return [(tile, rect)]
        case let .split(_, axis, ratio, a, b):
            let (first, second) = Self.parts(rect, axis, ratio, gap)
            return a.layout(in: first, gap: gap) + b.layout(in: second, gap: gap)
        }
    }

    static func parts(_ rect: CGRect, _ axis: AxisSplit, _ ratio: Double, _ gap: CGFloat) -> (CGRect, CGRect) {
        let length = axis == .columns ? rect.width : rect.height
        let edge: CGRectEdge = axis == .columns ? .minXEdge : .minYEdge
        let midpoint = (length * ratio * 2).rounded() / 2
        let first = rect.divided(atDistance: max(0, midpoint - gap/2), from: edge).slice
        let second = rect.divided(atDistance: min(length, midpoint + gap/2), from: edge).remainder
        return (first, second)
    }
    func dividers(in rect: CGRect) -> [(UUID, AxisSplit, CGRect, Double)] {
        guard case let .split(id, axis, ratio, a, b) = self else { return [] }
        let (first, second) = Self.parts(rect, axis, ratio, ShellGeometry.innerGap)
        return [(id, axis, rect, ratio)] + a.dividers(in: first) + b.dividers(in: second)
    }

    func replacing(_ id: UUID, with replacement: (Tile) -> Node?) -> Node? {
        switch self {
        case let .leaf(tile): return tile.id == id ? replacement(tile) : self
        case let .split(key, axis, ratio, a, b):
            let first = a.replacing(id, with: replacement), second = b.replacing(id, with: replacement)
            if let first, let second { return .split(key, axis, ratio, first, second) }
            return first ?? second
        }
    }

    var tiles: [Tile] {
        switch self {
        case .leaf(let tile): return [tile]
        case .split(_, _, _, let a, let b): return a.tiles + b.tiles
        }
    }

    // This accounts for every existing split below a divider, preserving its ratio.
    private var minimumSize: CGSize {
        switch self {
        case .leaf: return CGSize(width: 160, height: 100)
        case let .split(_, axis, ratio, a, b):
            let left = a.minimumSize, right = b.minimumSize
            func span(_ first: CGFloat, _ second: CGFloat) -> CGFloat {
                max((first + ShellGeometry.innerGap / 2) / ratio, (second + ShellGeometry.innerGap / 2) / (1 - ratio))
            }
            if axis == .columns { return CGSize(width: span(left.width, right.width), height: max(left.height, right.height)) }
            return CGSize(width: max(left.width, right.width), height: span(left.height, right.height))
        }
    }

    func resized(_ id: UUID, ratio value: Double, in bounds: CGRect? = nil) -> Node {
        guard value.isFinite, case let .split(key, axis, ratio, a, b) = self else { return self }
        if key == id {
            var newRatio = min(0.999, max(0.001, value))
            if let bounds {
                let horizontal = axis == .columns
                let length = horizontal ? bounds.width : bounds.height
                let lo = ceil(((horizontal ? a.minimumSize.width : a.minimumSize.height) + ShellGeometry.innerGap / 2) * 2) / 2
                let hi = floor((length - (horizontal ? b.minimumSize.width : b.minimumSize.height) - ShellGeometry.innerGap / 2) * 2) / 2
                guard length > 0, lo <= hi else { return self }
                newRatio = max(lo, min(hi, (length * newRatio * 2).rounded() / 2)) / length
            }
            return .split(key, axis, newRatio, a, b)
        }
        let parts = bounds.map { Self.parts($0, axis, ratio, ShellGeometry.innerGap) }
        return .split(key, axis, ratio, a.resized(id, ratio: value, in: parts?.0), b.resized(id, ratio: value, in: parts?.1))
    }

    func swapping(_ a: Tile, _ b: Tile) -> Node {
        switch self {
        case .leaf(let tile):
            if tile.id == a.id { return .leaf(b) }
            if tile.id == b.id { return .leaf(a) }
            return self
        case .split(let id, let axis, let ratio, let first, let second):
            return .split(id, axis, ratio, first.swapping(a, b), second.swapping(a, b))
        }
    }

    func validate(ids: inout Set<UUID>) -> Bool {
        switch self {
        case .leaf(let tile): return ids.insert(tile.id).inserted
        case let .split(id, _, ratio, a, b):
            return ratio > 0 && ratio < 1 && ids.insert(id).inserted && a.validate(ids: &ids) && b.validate(ids: &ids)
        }
    }
}

struct Workspace: Codable, Equatable {
    var root: Node?
    // Optional to decode workspaces saved before focus history was recorded.
    private var recency: [UUID]?
    var focus: UUID? {
        didSet {
            guard let focus, oldValue != focus else { return }
            // A focus change re-centres the scrolling strip (Omarchy: the focused column is centred).
            stripScroll = nil
            recency = [focus] + (recency ?? []).filter { $0 != focus }.prefix(7)
        }
    }
    var monocle = false
    var fullscreen: Bool?
    /// Per-workspace layout (Omarchy 4.6 SUPER+L). Nil = tiling. Floating state is only kept while floating.
    var layoutMode: WorkspaceLayoutMode?
    var floating: FloatingState?
    /// Tiles popped out of the BSP onto a tiled workspace (Omarchy SUPER+T / SUPER+O). Nil = none.
    var popouts: PopoutState?
    /// Free scroll of the scrolling-layout strip (points from its left end) set by trackpad or touch drag.
    /// Nil = derived from the focused column. Cleared whenever focus moves.
    var stripScroll: Double?

    @discardableResult mutating func add(_ tile: Tile, in bounds: CGRect) -> Bool {
        guard bounds.width >= 160, bounds.height >= 100 else { return false }
        if let root {
            // Popped-out tiles do not take BSP room, so the new tile splits among the tiled ones; the scrolling strip
            // has no per-column size limit, and floating windows overlap freely so the BSP minimum does not apply. All still cap the workspace at 8 windows.
            let frames = tiledFrames(in: bounds)
            let all = root.tiles
            guard all.count < 8, !all.contains(where: { $0.id == tile.id }) else { return false }
            let anchor = frames.first(where: { $0.0.id == focus }) ?? frames.first
            guard let (old, frame) = anchor ?? all.first.map({ ($0, bounds) }) else { return false }
            let axis: AxisSplit = frame.width >= frame.height ? .columns : .rows
            let (first, second) = Node.parts(frame, axis, 0.5, ShellGeometry.innerGap)
            guard isScrolling || isFloating || (min(first.width, second.width) >= 160 && min(first.height, second.height) >= 100) else { return false }
            self.root = root.replacing(old.id) { .split(UUID(), axis, 0.5, .leaf($0), .leaf(tile)) }
        } else { root = .leaf(tile) }
        focus = tile.id
        return true
    }

    mutating func close() {
        guard let focused = focus else { return }
        // ⌥W must never kill a window the user cannot see: a minimized (hidden) focus makes close a no-op.
        if floating?.minimized.contains(focused) == true { return }
        root = root?.replacing(focused) { _ in nil }
        let remaining = root?.tiles ?? []
        recency = recency?.filter { id in remaining.contains { $0.id == id } }
        focus = recency?.first ?? remaining.first?.id
        if root == nil { monocle = false; fullscreen = nil }
        pruneFloating()
        // A closed floating window must not hand focus to a minimized (hidden) one while a visible window remains.
        if let state = floating, let current = focus, state.minimized.contains(current),
           let visible = state.order.last(where: { !state.minimized.contains($0) }) {
            focus = visible
        } else if let state = floating, let current = focus, state.minimized.contains(current) {
            focus = nil // only hidden windows remain: nothing is focused until one is restored from the dock
        }
    }

    mutating func move(_ direction: Direction, in bounds: CGRect, swap: Bool = false) {
        guard let root else { return }
        if isScrolling { moveScrolling(direction, swap: swap); return }
        let frames = tiledFrames(in: bounds)
        guard let (origin, frame) = frames.first(where: { $0.0.id == focus }) else { return }
        let horizontal = direction == .left || direction == .right
        struct Neighbor {
            var tile: Tile
            var distance: CGFloat
            var overlap: CGFloat
            var lastFocused: Int
        }
        let neighbors: [Neighbor] = frames.compactMap { tile, candidate in
            let distance: CGFloat
            switch direction {
            case .right: distance = candidate.minX - frame.maxX
            case .left: distance = frame.minX - candidate.maxX
            case .down: distance = candidate.minY - frame.maxY
            case .up: distance = frame.minY - candidate.maxY
            }
            let overlap = horizontal ? min(frame.maxY, candidate.maxY) - max(frame.minY, candidate.minY)
                                     : min(frame.maxX, candidate.maxX) - max(frame.minX, candidate.minX)
            guard distance >= 0, overlap > 0 else { return nil }
            return Neighbor(tile: tile, distance: distance, overlap: overlap, lastFocused: recency?.firstIndex(of: tile.id) ?? .max)
        }
        guard let target = neighbors.min(by: { lhs, rhs in
            if lhs.distance != rhs.distance { return lhs.distance < rhs.distance }
            if lhs.overlap != rhs.overlap { return lhs.overlap > rhs.overlap }
            return lhs.lastFocused < rhs.lastFocused
        })?.tile else { return }
        if swap { self.root = root.swapping(origin, target) }
        else { focus = target.id }
    }
}
extension CGRect { static let unit = CGRect(x: 0, y: 0, width: 1, height: 1) }

struct Host: Codable, Identifiable, Equatable {
    var name: String
    var hostname: String
    var username: String
    var port: Int?
    var hostKey: String?
    var attachCommand: String?
    var syncTheme: Bool?
    var followTheme: Bool?
    var colorsPath: String?
    var backgroundPath: String?
    var waybar: WaybarHostPreferences?
    var proxyJump: String?
    var autoTmux: Bool?
    var predictiveEcho: Bool?
    var imported: Bool?
    var viaTailscale: Bool?
    var tailnet: Bool?
    /// Omarchy 4.6 keeps the current theme under ~/.local/state; a 3.x host is still read through
    /// `OmarchyHostPaths`' fallback, so either stock value means "not customised".
    static let stockColorsPath = OmarchyHostPaths.current46 + "/theme/colors.toml"
    static let stockBackgroundPath = OmarchyHostPaths.current46 + "/background"
    static let stockTmuxCommand = "tmux new-session -A -s opad"
    var effectiveAttachCommand: String? {
        if let custom = attachCommand?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty { return custom }
        return autoTmux == true ? Self.stockTmuxCommand : nil
    }
    var usesTailscale: Bool {
        get { viaTailscale == true || tailnet == true }
        set {
            viaTailscale = newValue ? true : nil
            tailnet = nil
        }
    }
    var id: String { "\(username)@\(hostname):\(port ?? 22)" }
    var waybarImport: Bool {
        get { waybar?.import ?? false }
        set { waybar = WaybarHostPreferences(import: newValue) }
    }
}
struct WebPreset: Codable, Equatable {
    var name: String
    var url: String
    /// A PNG in Documents/icons/ ("foo" or "foo.png"); without one, "<slugified name>.png" there is used if present.
    var icon: String? = nil
}
enum WMLeader: String, Codable, CaseIterable {
    case option, rightOption, cmdOption

    var glyph: String {
        switch self {
        case .option: return "⌥"
        case .rightOption: return "⌥R"
        case .cmdOption: return "⌘⌥"
        }
    }
}
struct WMPreferences: Codable, Equatable {
    var leader: WMLeader?
    var graveAsEscape: Bool?
    var dictationHotkey: DictationHotkey?
    /// "slide" (default) or "none".
    var workspaceTransition: String?
    /// Layout new workspaces start in: "tiling" (default) or "floating".
    var workspaceLayout: String?
    /// "stock" (default), "opaque" or "glassy" (see WindowOpacityMode).
    var windowOpacity: String?
}
struct PointerPreferences: Codable, Equatable, Sendable {
    /// Matches Hyprland / Omarchy default (`follow_mouse = 1`).
    static let defaultFollowFocus = true
    var followFocus: Bool?
    var effectiveFollowFocus: Bool { followFocus ?? Self.defaultFollowFocus }
    static func effectiveFollowFocus(_ prefs: PointerPreferences?) -> Bool {
        prefs?.effectiveFollowFocus ?? defaultFollowFocus
    }
}
/// `"discovery": { "bonjour": false }` turns off the Nearby LAN hosts list (kiosks, demo films).
struct DiscoveryConfig: Codable, Equatable { var bonjour: Bool? }
struct PluginsConfig: Codable, Equatable {
    var installed: [String]?
    var workspacePreviewEnabled: Bool?
    var emojiShortcodesEnabled: Bool?
}
struct Config: Codable {
    var wm: WMPreferences?
    var font: FontPreferences?
    var bar: BarPreferences?
    var pointer: PointerPreferences?
    var hosts: [Host]?
    var webApps: [WebPreset]?
    var guiApps: [GuiAppPreset]?
    var theme: String?
    var workspaces: [[TileKind]]?
    var tuiApps: [TUIAppEntry]?
    var removedWebApps: [String]?
    var removedTUIApps: [String]?
    var widgets: WidgetsConfig?
    var plugins: PluginsConfig?
    var menu: OmarchyMenuExtension?
    var tailscale: TailscaleConfig?
    var tailnet: TailscaleConfig?
    var dictation: DictationEngineConfig?
    var clipboardSync: ClipboardSyncConfig?
    /// Opt-in OPad extras (tile actions, clipboard push, DND/caffeine, themes, tailscale, widgets, mic button) behind the bar's chevron
    /// drawer. Off by default: out of the box the bar is stock Omarchy and the chevron does not exist (stock hides it with no tray icons).
    var barExtras: Bool?
    var fileServer: FileServerConfig?
    /// Options for the corner capture card (see `CaptureConfig`).
    var capture: CaptureConfig?
    var control: ControlConfig?
    /// Custom URL schemes opened as a Terminal tile running a host command (see `URLHandlerSpec`). None by default.
    var urlHandlers: [URLHandlerSpec]?
    /// Held-key repeat for Delete and the arrows (see `KeyRepeatPolicy`); Omarchy's 250 ms / 40 Hz by default.
    var keyboard: KeyboardConfig?
    var dock: DockConfig?
    var lock: LockConfig?
    var discovery: DiscoveryConfig?
    var effectiveTailscale: TailscaleConfig? {
        get { tailscale ?? tailnet }
        set {
            tailscale = newValue
            tailnet = nil
        }
    }
    static func load(at dir: URL) throws -> Self {
        let file = dir.appendingPathComponent("omarchy-pad.json")
        guard FileManager.default.fileExists(atPath: file.path) else { return Config() }
        return try decode(Data(contentsOf: file))
    }
    /// Strict decode plus semantic validation. An empty file is treated as no config at all.
    static func decode(_ data: Data) throws -> Self {
        if data.allSatisfy({ [0x20, 0x09, 0x0A, 0x0D].contains($0) }) { return Config() }
        let config = try JSONDecoder().decode(Self.self, from: data)
        try config.validate()
        return config
    }
    func validate() throws {
        var ids = Set<String>()
        for host in hosts ?? [] {
            guard !host.name.isEmpty, !host.hostname.isEmpty, !host.username.isEmpty, (1...65535).contains(host.port ?? 22), ids.insert(host.id).inserted else {
                throw CocoaError(.fileReadCorruptFile)
            }
        }
        for app in guiApps ?? [] {
            guard !app.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !app.command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw CocoaError(.fileReadCorruptFile)
            }
        }
        var schemes = Set<String>()
        for handler in urlHandlers ?? [] {
            guard handler.scheme == handler.scheme.lowercased(), URLHandlerPolicy.validHandler(handler),
                  schemes.insert(handler.scheme).inserted else { throw CocoaError(.fileReadCorruptFile) }
        }
        try effectiveTailscale?.validate()
    }
}
struct Desktop: Codable, Equatable {
    var spaces = Array(repeating: Workspace(), count: 9)
    var active = 0
    var displayMemory: DisplayMemory?
    var scratchpad: Scratchpad?
    var theme: String
    /// R22g N-P1: a pinned pop-out from another workspace holding the keys on the active one.
    var guest: GuestFocus?
    var current: Workspace {
        get { spaces[active] }
        set { spaces[active] = newValue }
    }
    init(config: Config) {
        theme = config.theme ?? "Tokyo Night"
        for (i, kinds) in (config.workspaces ?? [[.terminal, .web, .pencil]]).prefix(9).enumerated() {
            let bounds = CGRect(origin: .zero, size: ShellGeometry.areaSize(for: CGSize(width: 1194, height: 834), quickKeys: false))
            for kind in kinds.prefix(8) {
                let tile = Tile(kind: kind)
                if spaces[i].add(tile, in: bounds) { continue }
                let frames = spaces[i].root?.layout(in: bounds, gap: ShellGeometry.innerGap) ?? []
                for (candidate, _) in frames.sorted(by: { $0.1.width * $0.1.height > $1.1.width * $1.1.height }) {
                    spaces[i].focus = candidate.id
                    if spaces[i].add(tile, in: bounds) { break }
                }
            }
            spaces[i].focus = spaces[i].root?.layout(in: .unit).first?.0.id
        }
    }
    static func restore(from file: URL, config: Config) -> Self {
        guard let data = try? Data(contentsOf: file), let state = try? JSONDecoder().decode(Self.self, from: data),
              state.spaces.count == 9, state.spaces.indices.contains(state.active) else { return Self(config: config) }
        var ids = Set<UUID>()
        for space in state.spaces {
            guard let root = space.root else {
                if space.focus != nil || space.monocle || space.fullscreen == true { return Self(config: config) }
                continue
            }
            guard root.tiles.count <= 8, root.validate(ids: &ids),
                  root.tiles.contains(where: { $0.id == space.focus }) else { return Self(config: config) }
        }
        if let pad = state.scratchpad, ids.contains(pad.tile.id) { return Self(config: config) }
        return state
    }
    func save(to file: URL) throws { try JSONEncoder().encode(self).write(to: file, options: .atomic) }
}
