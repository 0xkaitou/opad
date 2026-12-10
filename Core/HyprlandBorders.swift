import CoreGraphics
import Foundation

/// Per-theme window border overrides from upstream `themes/<name>/hyprland.lua`
/// (`active_border_color`, `inactive_border_color`, `decoration.rounding`) plus the stock defaults from
/// `default/hypr/looknfeel.lua` (inactive `rgba(595959aa)`, rounding 0).
struct HyprlandBorderStyle: Equatable {
    struct RGBA: Equatable {
        var rgb: UInt32
        var alpha: Double
    }

    /// One colour = solid; several = gradient at `angle` degrees. Nil keeps the theme accent.
    var active: [RGBA]?
    var angle: Double?
    var inactive: RGBA?
    var rounding: CGFloat?

    static let stockInactive = RGBA(rgb: 0x595959, alpha: Double(0xaa) / 255)
    static let none = HyprlandBorderStyle()

    var isEmpty: Bool { active == nil && inactive == nil && rounding == nil }

    /// Parses a theme's `hyprland.lua`. Unknown content is ignored; malformed colours leave the field nil.
    static func parse(_ lua: String) -> HyprlandBorderStyle {
        var style = HyprlandBorderStyle()
        for raw in lua.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("--") { continue }
            if line.hasPrefix("local active_border_color") {
                let colors = colorTokens(in: line)
                if !colors.isEmpty {
                    style.active = colors
                    if colors.count > 1 {
                        style.angle = number(after: "angle", in: line) ?? 45
                    }
                }
            } else if line.hasPrefix("local inactive_border_color") {
                style.inactive = colorTokens(in: line).first
            } else if line.hasPrefix("rounding"), !line.hasPrefix("rounding_power"),
                      let value = number(after: "rounding", in: line) {
                style.rounding = CGFloat(value)
            }
        }
        return style
    }

    private static func number(after key: String, in line: String) -> Double? {
        guard let range = line.range(of: key) else { return nil }
        let tail = line[range.upperBound...]
        var digits = ""
        var started = false
        for ch in tail {
            if ch.isNumber || ch == "." { digits.append(ch); started = true }
            else if started { break }
        }
        return Double(digits)
    }

    /// `rgb(rrggbb)` / `rgba(rrggbbaa)` tokens in order of appearance.
    private static func colorTokens(in line: String) -> [RGBA] {
        var result: [RGBA] = []
        var rest = Substring(line)
        while let open = rest.range(of: "rgb") {
            var tail = rest[open.upperBound...]
            let hasAlpha = tail.first == "a"
            if hasAlpha { tail = tail.dropFirst() }
            guard tail.first == "(", let close = tail.firstIndex(of: ")") else { rest = rest[open.upperBound...]; continue }
            let hex = String(tail[tail.index(after: tail.startIndex)..<close])
            if hasAlpha, hex.count == 8, let v = UInt32(hex, radix: 16) {
                result.append(RGBA(rgb: v >> 8, alpha: Double(v & 255) / 255))
            } else if !hasAlpha, hex.count == 6, let v = UInt32(hex, radix: 16) {
                result.append(RGBA(rgb: v, alpha: 1))
            }
            rest = tail[close...]
        }
        return result
    }
}
