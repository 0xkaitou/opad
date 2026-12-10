import Foundation

/// WCAG contrast helpers for 0xRRGGBB colours. Palettes stay verbatim upstream;
/// the shell nudges secondary text toward the theme foreground until it is legible.
enum ThemeContrast {
    static func luminance(_ rgb: Int) -> Double {
        func channel(_ shift: Int) -> Double {
            let c = Double((rgb >> shift) & 255) / 255
            return c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * channel(16) + 0.7152 * channel(8) + 0.0722 * channel(0)
    }

    static func ratio(_ a: Int, _ b: Int) -> Double {
        let (x, y) = (luminance(a), luminance(b))
        return (max(x, y) + 0.05) / (min(x, y) + 0.05)
    }

    static func mix(_ a: Int, _ b: Int, _ t: Double) -> Int {
        func ch(_ s: Int) -> Int {
            let x = Double((a >> s) & 255), y = Double((b >> s) & 255)
            return Int((x + (y - x) * t).rounded())
        }
        return ch(16) << 16 | ch(8) << 8 | ch(0)
    }

    /// `color` unchanged when it already reaches `minimum` against every background;
    /// otherwise the smallest blend toward `anchor` that does (anchor if none does).
    static func legible(_ color: Int, anchor: Int, on backgrounds: [Int], minimum: Double) -> Int {
        func ok(_ c: Int) -> Bool { backgrounds.allSatisfy { ratio(c, $0) >= minimum } }
        if ok(color) { return color }
        for step in 1...20 {
            let candidate = mix(color, anchor, Double(step) / 20)
            if ok(candidate) { return candidate }
        }
        return anchor
    }
}

/// The "›" that marks a submenu row in the Omarchy Menu. At 36% it all but vanished on dark themes; at 72% it reads
/// (at least 3:1, WCAG's bar for UI marks, on every bundled dark surface) and still sits below the row's label.
enum OmarchyMenuChevron {
    static let opacity: Double = 0.72
    /// The chevron's colour as drawn: the foreground at `opacity` over the menu surface.
    static func drawn(fg: Int, on surface: Int) -> Int { ThemeContrast.mix(surface, fg, opacity) }
}
