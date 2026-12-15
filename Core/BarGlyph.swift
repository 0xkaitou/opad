import Foundation

/// The one icon family of the bar: Material Design glyphs from the bundled JetBrainsMono Nerd Font, exactly what stock
/// Omarchy's bar draws. Every bar icon is a single `Character` so size, weight and baseline are identical.
enum BarGlyph {
    static let fontName = "JetBrainsMonoNF-Regular"
    /// Optical size shared by every bar icon (stock bar: 12 px text, icons a notch larger).
    static let size: Double = 15

    static func g(_ code: UInt32) -> String { String(UnicodeScalar(code)!) }

    static var wifi: String { g(0xF0928) }
    static var wifiLimited: String { g(0xF0929) }
    static var wifiOff: String { g(0xF092E) }
    /// Upstream `panels/audio/Panel.qml` outputIcon: Font Awesome speakers by level, muted cross, headphones.
    static var volumeHigh: String { g(0xF028) }
    static var volumeMid: String { g(0xF027) }
    static var volumeLow: String { g(0xF026) }
    static var volumeMuted: String { g(0xEEE8) }
    static var volume: String { volumeHigh }
    static var headphones: String { g(0xF02CB) }
    static var cast: String { g(0xF0118) }
    static var mic: String { g(0xF036C) }
    static var micOff: String { g(0xF036D) }
    /// md-eye: an agent is looking (a screen or text read).
    static var eye: String { g(0xF0208) }
    /// md-layers_triple: hidden background agent spaces active.
    static var agentBg: String { g(0xF1104) }
    /// Stay-awake indicator: a mug without a saucer (upstream `indicators/StayAwake.qml`).
    static var awake: String { g(0xEF59) }
    static var awakeOff: String { g(0xF06CA) }
    static var chevronLeft: String { g(0xF0141) }
    static var chevronRight: String { g(0xF0142) }
    static var check: String { g(0xF012C) }
    static var checkCircle: String { g(0xF05E1) }
    static var alertCircle: String { g(0xF05D6) }
    static var magnify: String { g(0xF0349) }
    static var file: String { g(0xF0219) }
    static var plus: String { g(0xF0415) }
    static var minus: String { g(0xF0374) }
    // Settings section headers.
    static var cog: String { g(0xF0493) }
    static var palette: String { g(0xF03D8) }
    static var keyboard: String { g(0xF030C) }
    static var server: String { g(0xF048B) }
    static var lan: String { g(0xF0318) }
    static var pin: String { g(0xF0403) }
    static var info: String { g(0xF02FC) }
    static var console: String { g(0xF018D) }
    static var upload: String { g(0xF0552) }
    static var chevronUp: String { g(0xF0143) }
    static var chevronDown: String { g(0xF0140) }
    static var close: String { g(0xF0156) }
    static var refresh: String { g(0xF0450) }
    static var copy: String { g(0xF018F) }
    static var shield: String { g(0xF0498) }
    static var draw: String { g(0xF0F49) }
    static var clipboard: String { g(0xF0147) }
    static var clipboardOutline: String { g(0xF014C) }
    static var fileImage: String { g(0xF021F) }
    static var fileVideo: String { g(0xF022B) }
    static var folderOutline: String { g(0xF0256) }
    static var incognito: String { g(0xF05F9) }
    static var web: String { g(0xF059F) }
    static var bellOff: String { g(0xF009B) }
    static var clipboardPush: String { g(0xF0C57) }
    static var tileActions: String { g(0xF13B8) }
    static var recordDot: String { g(0xF044A) }
    static var camera: String { g(0xF0100) }
    static var eraser: String { g(0xF01FE) }
    static var undo: String { g(0xF054C) }
    static var crop: String { g(0xF019E) }
    static var play: String { g(0xF040A) }
    static var pause: String { g(0xF03E4) }
    /// Workspace layout glyphs: a square tiles, a circle scrolls, a triangle floats.
    static var layoutTiling: String { g(0xF14FB) }
    static var layoutScrolling: String { g(0xF0765) }
    static var layoutFloating: String { g(0xF0536) }

    /// Upstream `volume` (0...1) icon thresholds.
    static func volume(level: Double, muted: Bool) -> String {
        if muted { return volumeMuted }
        if level >= 0.67 { return volumeHigh }
        if level >= 0.34 { return volumeMid }
        if level > 0 { return volumeLow }
        return volumeMuted
    }

    private static let batteryDefault: [UInt32] = [0xF007A, 0xF007B, 0xF007C, 0xF007D, 0xF007E, 0xF007F, 0xF0080, 0xF0081, 0xF0082, 0xF0079]
    private static let batteryCharging: [UInt32] = [0xF089C, 0xF0086, 0xF0087, 0xF0088, 0xF089D, 0xF0089, 0xF089E, 0xF008A, 0xF008B, 0xF0085]
    /// Upstream `power/Model.js batteryIcon`: ten steps by `floor(pct * 10)`, never an alert glyph; full charge is `md-battery_charging_100`.
    static func battery(percent: Int, charging: Bool, full: Bool = false) -> String {
        let index = max(0, min(9, Int((Double(percent) / 100 * 10).rounded(.down))))
        if full { return g(0xF0085) }
        return g((charging ? batteryCharging : batteryDefault)[index])
    }

    /// Font size at which this glyph's ink measures 12 pt on its longer side, so every bar icon is the same visual size.
    static let inkSize: Double = 12
    static func fontSize(for glyph: String) -> Double {
        guard let scalar = glyph.unicodeScalars.first, let ink = BarGlyphMetrics.ink[scalar.value] else { return size }
        let longest = max(ink.xMax - ink.xMin, ink.yMax - ink.yMin)
        return longest > 0 ? inkSize * BarGlyphMetrics.unitsPerEm / longest : size
    }
}

/// Dock icons: the same Material Design family as the bar, one glyph per OPad tile kind, so every app in the dock is
/// drawn in one unified style (Omarchy's dock draws one icon theme; OPad's tiles have no app icons of their own).
enum DockGlyph {
    /// Each app is a sharp 0 px badge filling `badge` of the 36 pt icon box, its glyph's measured ink scaled to `ink`.
    static let badge: Double = 32, ink: Double = 22

    /// Font size that makes the glyph's measured ink (larger side) exactly `target` points, so every dock glyph reads the
    /// same optical size whatever its outline bounds. Falls back to `target` for an unmeasured glyph.
    static func fontSize(for glyph: String, ink target: Double = ink) -> Double {
        guard let scalar = glyph.unicodeScalars.first, let m = BarGlyphMetrics.ink[scalar.value] else { return target }
        let side = max(m.xMax - m.xMin, m.yMax - m.yMin)
        return side > 0 ? target * BarGlyphMetrics.unitsPerEm / side : target
    }

    /// Badge fill per app: an index into the theme's 16 ANSI colours (1 red, 2 green, 3 yellow, 4 blue, 5 magenta, 6 cyan,
    /// 7 white; 9-15 their bright twins), so the dock is coloured by the active Omarchy theme and every app stays distinct.
    static func badgeANSI(_ kind: TileKind) -> Int {
        switch kind {
        case .terminal: return 2
        case .web: return 4
        case .notes: return 3
        case .pencil: return 5
        case .settings: return 7
        case .remoteDisplay: return 6
        case .gameStream: return 10                  // bright green
        case .share: return 1
        case .files: return 14                       // bright cyan: the normal 1-7 are all taken
        case .calculator: return 11                  // bright yellow
        case .viewer: return 13                      // bright magenta
        case .codex: return 12                       // bright blue
        }
    }

    /// Edge of the 3x3 drawn "all apps" grid (`DockWindow.qml` AppsSlot): squares 0.185 and spacing 0.09 of the icon size.
    static func appsGrid(iconSize: Double) -> (square: Double, spacing: Double) {
        ((iconSize * 0.185).rounded(), (iconSize * 0.09).rounded())
    }

    static func glyph(_ kind: TileKind) -> String {
        switch kind {
        case .terminal: return BarGlyph.g(0xF018D)        // md-console
        case .web: return BarGlyph.g(0xF059F)             // md-web
        case .pencil: return BarGlyph.g(0xF0F49)          // md-draw
        case .settings: return BarGlyph.g(0xF0493)        // md-cog
        case .remoteDisplay: return BarGlyph.g(0xF0379)   // md-monitor
        case .gameStream: return BarGlyph.g(0xF0EB5)      // md-gamepad_square
        case .notes: return BarGlyph.g(0xF082E)           // md-notebook
        case .share: return BarGlyph.g(0xF024B)           // md-folder
        case .files: return BarGlyph.g(0xF0256)           // md-folder-outline (Folio)
        case .calculator: return BarGlyph.g(0xF00EC)      // md-calculator
        case .viewer: return BarGlyph.g(0xF02E9)          // md-image (Omaview / Papers)
        case .codex: return BarGlyph.g(0xF06A9)           // md-robot (Codex)
        }
    }
}

/// Tight ink rectangle of a glyph in font units (y up from the baseline).
struct Ink: Equatable { var xMin: Double; var xMax: Double; var yMin: Double; var yMax: Double }

/// Optical centring: Nerd Font glyphs are not symmetric inside their line box (nor inside their advance), so the offset that
/// puts the glyph's measured INK dead centre of a box is computed from the outline bounds, never eyeballed.
/// The text is drawn leading-aligned in a box of `boxWidth` × `boxHeight`, line box centred vertically.
enum OpticalGlyph {
    /// Measured on the iPad Pro (live `/v1/screenshot`, 2x): SwiftUI places this font's baseline 1 pt lower than the hhea line box
    /// predicts (CoreText rounds ascent/descent up to whole points), so every glyph is lifted by this amount.
    static let renderBias = 0.0
    static func offset(for glyph: String, size: Double, boxWidth: Double, boxHeight: Double) -> (dx: Double, dy: Double) {
        guard let scalar = glyph.unicodeScalars.first, let ink = BarGlyphMetrics.ink[scalar.value] else { return (0, 0) }
        let k = size / BarGlyphMetrics.unitsPerEm
        // Vertical: the line box spans ascent above to descent below the baseline and is centred in the frame.
        let lineCentreAboveBaseline = (BarGlyphMetrics.ascent - BarGlyphMetrics.descent) / 2 * k
        let inkCentreAboveBaseline = (ink.yMin + ink.yMax) / 2 * k
        let dy = lineCentreAboveBaseline - inkCentreAboveBaseline - renderBias   // positive = move glyph down
        // Horizontal: glyph origin sits at the box's leading edge.
        let dx = boxWidth / 2 - (ink.xMin + ink.xMax) / 2 * k
        return (dx, dy)
    }
}
