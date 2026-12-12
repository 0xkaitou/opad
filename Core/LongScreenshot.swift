import CoreGraphics
import Foundation
import UIKit

/// 8-bit sRGB triple used by `LongScreenshotRenderer` (pure, `Sendable`, zero SwiftTerm coupling).
struct LongScreenshotRGB: Equatable, Hashable, Sendable {
    var r: UInt8
    var g: UInt8
    var b: UInt8

    init(r: UInt8, g: UInt8, b: UInt8) {
        self.r = r
        self.g = g
        self.b = b
    }

    init(hex: UInt32) {
        self.r = UInt8((hex >> 16) & 0xFF)
        self.g = UInt8((hex >> 8) & 0xFF)
        self.b = UInt8(hex & 0xFF)
    }

    init(uiColor: UIColor) {
        var rr: CGFloat = 0
        var gg: CGFloat = 0
        var bb: CGFloat = 0
        var aa: CGFloat = 0
        if uiColor.getRed(&rr, green: &gg, blue: &bb, alpha: &aa) {
            self.r = UInt8(min(255, max(0, Int((rr * 255.0).rounded()))))
            self.g = UInt8(min(255, max(0, Int((gg * 255.0).rounded()))))
            self.b = UInt8(min(255, max(0, Int((bb * 255.0).rounded()))))
        } else {
            self.r = 0x1A
            self.g = 0x1B
            self.b = 0x26
        }
    }

    func uiColor(alpha: CGFloat = 1.0) -> UIColor {
        UIColor(
            red: CGFloat(r) / 255.0,
            green: CGFloat(g) / 255.0,
            blue: CGFloat(b) / 255.0,
            alpha: alpha
        )
    }

    /// Standard xterm 256-color fallback table (indices 0..15 prefer `ansi16`, 16..231 6x6x6 cube, 232..255 grayscale).
    static func xterm256(_ code: UInt8, ansi16: [LongScreenshotRGB]) -> LongScreenshotRGB {
        let idx = Int(code)
        if idx < 16 {
            if idx < ansi16.count { return ansi16[idx] }
            return defaultANSI16[idx]
        }
        if idx < 232 {
            let cube = idx - 16
            let rIdx = cube / 36
            let gIdx = (cube % 36) / 6
            let bIdx = cube % 6
            let levels: [UInt8] = [0, 95, 135, 175, 215, 255]
            return LongScreenshotRGB(r: levels[rIdx], g: levels[gIdx], b: levels[bIdx])
        }
        let gray = UInt8(8 + (idx - 232) * 10)
        return LongScreenshotRGB(r: gray, g: gray, b: gray)
    }

    static let defaultANSI16: [LongScreenshotRGB] = [
        LongScreenshotRGB(hex: 0x15161E), LongScreenshotRGB(hex: 0xF7768E),
        LongScreenshotRGB(hex: 0x9ECE6A), LongScreenshotRGB(hex: 0xE0AF68),
        LongScreenshotRGB(hex: 0x7AA2F7), LongScreenshotRGB(hex: 0xBB9AF7),
        LongScreenshotRGB(hex: 0x7DCFFF), LongScreenshotRGB(hex: 0xA9B1D6),
        LongScreenshotRGB(hex: 0x414868), LongScreenshotRGB(hex: 0xF7768E),
        LongScreenshotRGB(hex: 0x9ECE6A), LongScreenshotRGB(hex: 0xE0AF68),
        LongScreenshotRGB(hex: 0x7AA2F7), LongScreenshotRGB(hex: 0xBB9AF7),
        LongScreenshotRGB(hex: 0x7DCFFF), LongScreenshotRGB(hex: 0xC0CAF5)
    ]
}

/// One resolved terminal cell ready for direct CoreGraphics rendering.
struct LongScreenshotCell: Equatable, Sendable {
    var text: String
    /// Display column width (`1`, `2` for wide characters, or `0` for continuation cells).
    var width: Int
    var fg: LongScreenshotRGB
    var bg: LongScreenshotRGB
    var bold: Bool = false
    var italic: Bool = false
    var dim: Bool = false
    var underline: Bool = false
    var strikethrough: Bool = false
    /// True when the cell carries a non-default background (including inverse video or tinted bands).
    var hasExplicitBG: Bool = false

    var isVisuallyBlank: Bool {
        if hasExplicitBG { return false }
        if text.isEmpty || text == "\0" { return true }
        return text.trimmingCharacters(in: .whitespaces).isEmpty && !underline && !strikethrough
    }
}

/// Complete resolved scrollable terminal buffer ready to render into one crisp PNG.
struct LongScreenshotGrid: Equatable, Sendable {
    var cols: Int
    var rows: [[LongScreenshotCell]]
    var defaultBG: LongScreenshotRGB
    var defaultFG: LongScreenshotRGB
    var accentBorder: LongScreenshotRGB
}

/// Renders a full scrollable terminal/Codex TUI grid into a single crisp Retina PNG with
/// edge-to-edge cell backgrounds, geometric half-block/bar rendering (`▀▄█┃`), and batched text runs.
enum LongScreenshotRenderer {
    static let maxRows = 600
    static let maxPixelHeight = 16_384
    static let defaultScale: CGFloat = 2.0
    static let horizontalPadding: CGFloat = 16
    static let verticalPadding: CGFloat = 14
    static let borderWidth: CGFloat = 1.5

    static func fileName(at date: Date = Date()) -> String {
        let stamp = DateFormatter()
        stamp.locale = Locale(identifier: "en_US_POSIX")
        stamp.timeZone = TimeZone(secondsFromGMT: 0)
        stamp.dateFormat = "yyyyMMdd-HHmmss"
        return "long-" + stamp.string(from: date) + ".png"
    }

    static func isBlankRow(_ row: [LongScreenshotCell]) -> Bool {
        row.allSatisfy(\.isVisuallyBlank)
    }

    /// Trims leading and trailing completely blank rows, retains up to `paddingRows` (default 1) blank
    /// visual padding rows when present, and caps cleanly to the most-recent `maxRows` rows.
    static func trimmedAndCappedRows(
        _ rows: [[LongScreenshotCell]],
        maxRows: Int = maxRows,
        paddingRows: Int = 1
    ) -> [[LongScreenshotCell]] {
        guard !rows.isEmpty else { return [] }
        guard let firstNonBlank = rows.firstIndex(where: { !isBlankRow($0) }),
              let lastNonBlank = rows.lastIndex(where: { !isBlankRow($0) }) else {
            return Array(rows.suffix(min(rows.count, 1)))
        }
        let pad = max(0, paddingRows)
        let lo = max(0, firstNonBlank - pad)
        let hi = min(rows.count - 1, lastNonBlank + pad)
        let sliced = Array(rows[lo...hi])
        let cap = max(1, maxRows)
        if sliced.count > cap {
            return Array(sliced.suffix(cap))
        }
        return sliced
    }

    /// Computes a safe rendering scale (default 2.0x Retina) guaranteed to keep total pixel height <= `maxPixelHeight`.
    static func effectiveScale(
        contentHeightPoints: CGFloat,
        preferredScale: CGFloat = defaultScale,
        maxPixelHeight: Int = maxPixelHeight
    ) -> CGFloat {
        let safeHeight = max(1.0, contentHeightPoints)
        let maxScale = CGFloat(max(1, maxPixelHeight)) / safeHeight
        let capped = min(preferredScale, maxScale)
        // Ensure rounded pixel height never exceeds `maxPixelHeight`.
        if Int((safeHeight * capped).rounded(.up)) > maxPixelHeight {
            return max(0.25, floor((CGFloat(maxPixelHeight) / safeHeight) * 100.0) / 100.0)
        }
        return max(0.25, capped)
    }

    private struct TextRunStyle: Equatable {
        var fg: LongScreenshotRGB
        var bold: Bool
        var italic: Bool
        var dim: Bool
        var underline: Bool
        var strikethrough: Bool
    }

    private static let geometricGlyphs: Set<String> = ["▀", "▄", "█", "┃"]

    static func render(
        grid: LongScreenshotGrid,
        font: UIFont,
        preferredScale: CGFloat = defaultScale
    ) -> (image: UIImage, rowCount: Int)? {
        let rows = trimmedAndCappedRows(grid.rows)
        guard !rows.isEmpty else { return nil }

        let colCount = max(1, max(grid.cols, rows.map(\.count).max() ?? 1))
        let cellWidth = max(4.0, ceil(("M" as NSString).size(withAttributes: [.font: font]).width))
        let cellHeight = max(8.0, ceil(font.lineHeight))

        let widthPt = ceil(CGFloat(colCount) * cellWidth + horizontalPadding * 2)
        let heightPt = ceil(CGFloat(rows.count) * cellHeight + verticalPadding * 2)
        let scale = effectiveScale(contentHeightPoints: heightPt, preferredScale: preferredScale)

        let regularFont = font
        let boldFont = fontVariant(font, traits: .traitBold)
        let italicFont = fontVariant(font, traits: .traitItalic)
        let boldItalicFont = fontVariant(font, traits: [.traitBold, .traitItalic])

        func resolvedFont(bold: Bool, italic: Bool) -> UIFont {
            switch (bold, italic) {
            case (true, true): return boldItalicFont
            case (true, false): return boldFont
            case (false, true): return italicFont
            case (false, false): return regularFont
            }
        }

        let format = UIGraphicsImageRendererFormat()
        format.opaque = true
        format.scale = scale

        let canvasSize = CGSize(width: widthPt, height: heightPt)
        let renderer = UIGraphicsImageRenderer(size: canvasSize, format: format)
        let image = renderer.image { renderCtx in
            let ctx = renderCtx.cgContext
            let fullRect = CGRect(origin: .zero, size: canvasSize)

            // 1. Solid terminal background
            ctx.setFillColor(grid.defaultBG.uiColor().cgColor)
            ctx.fill(fullRect)

            // 2. Render each row: coalesced backgrounds + razor-sharp geometric blocks + batched text runs
            for (rowIdx, row) in rows.enumerated() {
                let y = verticalPadding + CGFloat(rowIdx) * cellHeight

                // Pass A1: Coalesce consecutive explicit cell backgrounds edge-to-edge (zero seam gaps)
                var col = 0
                while col < row.count {
                    let cell = row[col]
                    guard cell.hasExplicitBG else {
                        col += 1
                        continue
                    }
                    let bg = cell.bg
                    let startCol = col
                    col += 1
                    while col < row.count && row[col].hasExplicitBG && row[col].bg == bg {
                        col += 1
                    }
                    let rect = CGRect(
                        x: horizontalPadding + CGFloat(startCol) * cellWidth,
                        y: y,
                        width: CGFloat(col - startCol) * cellWidth,
                        height: cellHeight
                    )
                    ctx.setFillColor(bg.uiColor().cgColor)
                    ctx.fill(rect)
                }

                // Pass A2: Draw geometric half-blocks & vertical bars (`▀`, `▄`, `█`, `┃`) via CGContext.fill
                for (cIdx, cell) in row.enumerated() where geometricGlyphs.contains(cell.text) {
                    let span = max(1, cell.width)
                    let x = horizontalPadding + CGFloat(cIdx) * cellWidth
                    let w = CGFloat(span) * cellWidth
                    let alpha: CGFloat = cell.dim ? 0.55 : 1.0
                    ctx.setFillColor(cell.fg.uiColor(alpha: alpha).cgColor)

                    switch cell.text {
                    case "▀":
                        let halfH = ceil(cellHeight * 0.5)
                        ctx.fill(CGRect(x: x, y: y, width: w, height: halfH))
                    case "▄":
                        let halfH = floor(cellHeight * 0.5)
                        ctx.fill(CGRect(x: x, y: y + halfH, width: w, height: cellHeight - halfH))
                    case "█":
                        ctx.fill(CGRect(x: x, y: y, width: w, height: cellHeight))
                    case "┃":
                        let barW = max(2.0, (cellWidth * 0.28).rounded())
                        let barX = x + ((cellWidth - barW) * 0.5).rounded()
                        ctx.fill(CGRect(x: barX, y: y, width: barW, height: cellHeight))
                    default:
                        break
                    }
                }

                // Pass B: Batched text runs for identical attributes on single-width glyphs; exact placement for wide glyphs
                var tCol = 0
                while tCol < row.count {
                    let cell = row[tCol]
                    if cell.width == 0 || geometricGlyphs.contains(cell.text) {
                        tCol += 1
                        continue
                    }
                    let rawText = (cell.text.isEmpty || cell.text == "\0") ? " " : cell.text
                    let isDrawableSpace = rawText == " " && (cell.underline || cell.strikethrough)
                    if rawText == " " && !isDrawableSpace {
                        tCol += max(1, cell.width)
                        continue
                    }

                    let style = TextRunStyle(
                        fg: cell.fg,
                        bold: cell.bold,
                        italic: cell.italic,
                        dim: cell.dim,
                        underline: cell.underline,
                        strikethrough: cell.strikethrough
                    )
                    let startCol = tCol

                    if cell.width > 1 {
                        // Wide / double-width glyph drawn at exact column origin
                        let attrs = textAttributes(for: style, font: resolvedFont(bold: style.bold, italic: style.italic))
                        let x = horizontalPadding + CGFloat(startCol) * cellWidth
                        (rawText as NSString).draw(at: CGPoint(x: x, y: y), withAttributes: attrs)
                        tCol += cell.width
                        continue
                    }

                    // Batch consecutive 1-col cells with identical style (including single internal spaces so spacing stays fast)
                    var runText = rawText
                    tCol += 1
                    while tCol < row.count {
                        let next = row[tCol]
                        guard next.width == 1, !geometricGlyphs.contains(next.text) else { break }
                        let nextChar = (next.text.isEmpty || next.text == "\0") ? " " : next.text
                        let nextStyle = TextRunStyle(
                            fg: next.fg,
                            bold: next.bold,
                            italic: next.italic,
                            dim: next.dim,
                            underline: next.underline,
                            strikethrough: next.strikethrough
                        )
                        if nextChar == " " && !style.underline && !style.strikethrough {
                            // Keep short space runs inside the same attributed string only if followed by same-styled text
                            if tCol + 1 < row.count {
                                let peek = row[tCol + 1]
                                let peekStyle = TextRunStyle(
                                    fg: peek.fg,
                                    bold: peek.bold,
                                    italic: peek.italic,
                                    dim: peek.dim,
                                    underline: peek.underline,
                                    strikethrough: peek.strikethrough
                                )
                                if peek.width == 1 && !geometricGlyphs.contains(peek.text) && peek.text != " " && !peek.text.isEmpty && peek.text != "\0" && peekStyle == style {
                                    runText.append(" ")
                                    tCol += 1
                                    continue
                                }
                            }
                            break
                        }
                        guard nextStyle == style else { break }
                        runText.append(nextChar)
                        tCol += 1
                    }

                    let attrs = textAttributes(for: style, font: resolvedFont(bold: style.bold, italic: style.italic))
                    let x = horizontalPadding + CGFloat(startCol) * cellWidth
                    (runText as NSString).draw(at: CGPoint(x: x, y: y), withAttributes: attrs)
                }
            }

            // 3. Sharp 1.5 pt Omarchy theme accent border around the card
            let inset = borderWidth * 0.5
            ctx.setStrokeColor(grid.accentBorder.uiColor().cgColor)
            ctx.setLineWidth(borderWidth)
            ctx.stroke(fullRect.insetBy(dx: inset, dy: inset))
        }

        return (image, rows.count)
    }

    private static func textAttributes(for style: TextRunStyle, font: UIFont) -> [NSAttributedString.Key: Any] {
        var attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: style.fg.uiColor(alpha: style.dim ? 0.55 : 1.0)
        ]
        if style.underline {
            attrs[.underlineStyle] = NSUnderlineStyle.single.rawValue
        }
        if style.strikethrough {
            attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
        }
        return attrs
    }

    private static func fontVariant(_ base: UIFont, traits: UIFontDescriptor.SymbolicTraits) -> UIFont {
        guard let desc = base.fontDescriptor.withSymbolicTraits(traits) else { return base }
        return UIFont(descriptor: desc, size: base.pointSize)
    }
}
