import Foundation

/// Which edge the bar sits on (Omarchy 4.5 `bar.position`). Top is the stock default.
enum BarPosition: String, Codable, CaseIterable, Equatable {
    case top, bottom
    static func normalized(_ value: String?) -> BarPosition {
        BarPosition(rawValue: (value ?? "").trimmingCharacters(in: .whitespaces).lowercased()) ?? .top
    }
    var label: String { self == .top ? "Top" : "Bottom" }
}

/// What is drawn behind the bar (Omarchy 4.5 `bar.background`): `none` (stock, the wallpaper shows through),
/// `opaque` (the theme's background), or `glassy` (a frosted blur over the wallpaper).
enum BarBackground: String, Codable, CaseIterable, Equatable {
    case opaque, glassy, none
    static func normalized(_ value: String?) -> BarBackground {
        switch (value ?? "").trimmingCharacters(in: .whitespaces).lowercased() {
        case "opaque", "solid": return .opaque
        case "glassy", "glass", "blur", "translucent": return .glassy
        default: return .none
        }
    }
    var label: String {
        switch self {
        case .opaque: return "Opaque"
        case .glassy: return "Glassy"
        case .none: return "None"
        }
    }
    /// The next background when the bar's empty space is double-clicked (Omarchy's Bar.qml cycle):
    /// transparent, then glassy, then opaque, then back to transparent.
    var next: BarBackground {
        switch self {
        case .none: return .glassy
        case .glassy: return .opaque
        case .opaque: return .none
        }
    }
}

/// Pure bar settings: read the effective values from `BarPreferences` and change one key at a time for saving.
enum BarSettings {
    /// The run action that shows or hides the bar (⌥⇧⌃Space, Omarchy's toggle-bar chord on OPad's leader).
    static let toggleAction = "toggle-bar"

    static func position(_ p: BarPreferences?) -> BarPosition { .normalized(p?.position) }
    static func background(_ p: BarPreferences?) -> BarBackground { .normalized(p?.background) }
    static func hidden(_ p: BarPreferences?) -> Bool { p?.hidden ?? false }

    static func setting(position: BarPosition, in p: BarPreferences?) -> BarPreferences {
        var out = p ?? BarPreferences(); out.position = position.rawValue; return out
    }
    static func setting(background: BarBackground, in p: BarPreferences?) -> BarPreferences {
        var out = p ?? BarPreferences(); out.background = background.rawValue; return out
    }
    static func setting(hidden: Bool, in p: BarPreferences?) -> BarPreferences {
        var out = p ?? BarPreferences(); out.hidden = hidden; return out
    }

    /// Opacity of the fill behind the bar for a background, or nil when nothing is drawn.
    static func fillOpacity(_ b: BarBackground) -> Double? {
        switch b {
        case .opaque: return 1
        case .glassy: return 0.55
        case .none: return nil
        }
    }
}

extension DockModel {
    /// The dock pin id an Apps-menu action launches, so the AppGrid can offer Keep in / Remove from Dock.
    /// Only OPad's own tile kinds can be pinned; web apps, GUI and TUI presets cannot.
    static func pinID(for action: OmarchyMenuAction) -> String? {
        switch action {
        case .openTerminal: return TileKind.terminal.rawValue
        case .openBrowser: return TileKind.web.rawValue
        case .openSketch: return TileKind.pencil.rawValue
        case .openNotes: return TileKind.notes.rawValue
        case .openFiles: return TileKind.files.rawValue
        case .openCalculator: return TileKind.calculator.rawValue
        case .openCodex: return TileKind.codex.rawValue
        default: return nil
        }
    }
}
