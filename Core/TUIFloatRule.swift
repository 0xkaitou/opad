import CoreGraphics
import Foundation

/// TUIs that upstream Omarchy floats on launch (`default/hypr/apps/system.lua`: `org.omarchy.btop` 875x600,
/// `org.omarchy.about` 920x480 then fitted to the logo plus modules). OPad floats them too, at a size that gives the
/// app its minimum grid: btop needs 80x24 (asks 82x26 for headroom) and the full Omarchy fastfetch needs 116 cols.
/// Pure geometry so it is unit-tested and a Kotlin port can mirror it.
enum TUIFloatRule {
    struct Grid: Equatable { var cols: Int; var rows: Int }

    static let minimumGrid: [String: Grid] = [
        "org.omarchy.btop": Grid(cols: 82, rows: 26),
        // htop hides its CPU% numbers and Command column below ~77 cols (R24 P2), so it floats like btop.
        "org.omarchy.htop": Grid(cols: 80, rows: 24),
        "org.omarchy.fastfetch": Grid(cols: 118, rows: 32),
    ]
    /// SwiftTerm's JetBrainsMono NF cell at 13pt, measured 8 x 18 pt; it scales with the terminal font size.
    static let cellAt13 = CGSize(width: 8, height: 18)
    /// Float chrome around the grid: the terminal's 14 pt padding on each side plus the titlebar.
    static let chrome = CGSize(width: 28, height: 40)
    /// R24b: SwiftTerm's real cell runs a hair wider than 8 pt, so every float came up one column short
    /// (btop 81/82, About 117/118, htop 79/80). Two spare columns per float keep each at or above its target.
    static let marginCols = 2

    static func floats(_ appID: String) -> Bool { minimumGrid[appID] != nil }

    /// Window size that holds `grid` at `fontSize`, never smaller than a plain new float.
    static func size(for grid: Grid, fontSize: Int, in area: CGRect) -> CGSize {
        let scale = CGFloat(fontSize) / 13
        let open = FloatingLayout.openSize(in: area)
        let w = (CGFloat(grid.cols + marginCols) * cellAt13.width * scale).rounded(.up) + chrome.width
        let h = (CGFloat(grid.rows) * cellAt13.height * scale).rounded(.up) + chrome.height
        return CGSize(width: max(open.width, w), height: max(open.height, h))
    }

    /// Centred launch frame for `appID`, clamped into `area`; nil when the app tiles like any other.
    /// R24b: btop, About and htop opened one after another used to stack on the same centred frame. Each new one
    /// steps down and right (`FloatingLayout.cascadeStep`) to the first slot no open window already sits at.
    static func frame(for appID: String, fontSize: Int, in area: CGRect, avoiding others: [CGRect]) -> CGRect? {
        guard let base = frame(for: appID, fontSize: fontSize, in: area) else { return nil }
        // R24d t-N3: past the four primary slots it keeps looking (further down, then up) instead of slot 0.
        return FloatingLayout.freeSlot(for: base, avoiding: others, in: area, covers: coversTitlebar)
    }

    /// R24c t2 / R24e t-P1-1: a slot is taken when the new window (its titlebar and body, drawn on top) would cover any
    /// part of another window's titlebar band, the `titlebarBand` above its frame. Comparing top edges alone let a
    /// window 36pt higher pass as free while its body hid the bar below it.
    static let titlebarBand: CGFloat = 32
    static func coversTitlebar(_ other: CGRect, of r: CGRect) -> Bool {
        let band = CGRect(x: other.minX, y: other.minY - titlebarBand, width: other.width, height: titlebarBand)
        let whole = CGRect(x: r.minX, y: r.minY - FloatingLayout.titlebarHeight, width: r.width, height: r.height + FloatingLayout.titlebarHeight)
        return band.intersects(whole) && !band.intersection(whole).isEmpty
    }

    static func frame(for appID: String, fontSize: Int, in area: CGRect) -> CGRect? {
        guard let grid = minimumGrid[appID] else { return nil }
        var s = size(for: grid, fontSize: fontSize, in: area)
        // Never taller than the area below the floating titlebar, so a small screen still shows the whole window.
        s.width = min(s.width, area.width)
        s.height = min(s.height, area.height - FloatingLayout.titlebarHeight)
        return FloatingLayout.clamped(CGRect(x: area.midX - s.width / 2, y: area.midY - s.height / 2, width: s.width, height: s.height), in: area)
    }
}
