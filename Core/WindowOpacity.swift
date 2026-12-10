import CoreGraphics
import Foundation

/// Omarchy window transparency. Upstream (`default/hypr/helpers.lua`, `o.transparent_window`) gives terminal and
/// `transparent`-tagged windows `opacity = "0.985 0.96"` (active, inactive); Appearance > Windows > Window Opacity
/// turns that off (opaque) or glassy. Rounding is 0 upstream, so corners stay sharp; glassy adds the frosted blur.
enum WindowOpacityMode: String, Codable, CaseIterable, Equatable {
    case opaque, stock, glassy

    static func parse(_ value: String?) -> WindowOpacityMode { value.flatMap(Self.init(rawValue:)) ?? .stock }

    /// (active, inactive). Stock `0.985 0.96`; `glassy` is upstream's `0.75 0.75` with a frosted blur (`blurRadius`).
    var levels: (active: Double, inactive: Double) {
        switch self {
        case .opaque: return (1, 1)
        case .stock: return (0.985, 0.96)
        case .glassy: return (0.75, 0.75)
        }
    }

    /// Stock transparency applies to terminals only (the `terminal` tag); glassy opts every window in except
    /// live remote displays, which must stay legible.
    func applies(to kind: TileKind) -> Bool {
        switch self {
        case .opaque: return false
        case .stock: return kind == .terminal
        case .glassy: return kind != .remoteDisplay && kind != .gameStream
        }
    }

    /// `floating` windows sit over other tiles rather than the wallpaper, so stock's slight terminal transparency let
    /// the tile underneath read through (R24 P1-9); they stay opaque in the theme's bg. Glassy stays glassy.
    func opacity(for kind: TileKind, focused: Bool, floating: Bool = false) -> Double {
        guard applies(to: kind), !(floating && self == .stock) else { return 1 }
        return focused ? levels.active : levels.inactive
    }

    /// Wallpaper blur behind translucent windows (upstream decoration.blur size 4 x passes 2 ≈ radius 8). Only glassy blurs.
    var blurRadius: CGFloat { self == .glassy ? 8 : 0 }

    var isGlassy: Bool { self == .glassy }
    /// The Style menu toggle: glassy on/off (off returns to stock).
    var toggledGlassy: WindowOpacityMode { isGlassy ? .stock : .glassy }
}
