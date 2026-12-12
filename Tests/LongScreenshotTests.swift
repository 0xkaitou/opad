import UIKit
import XCTest

final class LongScreenshotTests: XCTestCase {
    private let bg = LongScreenshotRGB(hex: 0x1A1B26)
    private let fg = LongScreenshotRGB(hex: 0xC0CAF5)
    private let accent = LongScreenshotRGB(hex: 0x7AA2F7)

    private func blankRow(cols: Int) -> [LongScreenshotCell] {
        (0..<cols).map { _ in
            LongScreenshotCell(text: "", width: 1, fg: fg, bg: bg)
        }
    }

    private func textRow(_ text: String, cols: Int, fg: LongScreenshotRGB? = nil, bg: LongScreenshotRGB? = nil, explicitBG: Bool = false, bold: Bool = false, dim: Bool = false) -> [LongScreenshotCell] {
        var cells: [LongScreenshotCell] = []
        let resolvedFG = fg ?? self.fg
        let resolvedBG = bg ?? self.bg
        for ch in text.prefix(cols) {
            cells.append(LongScreenshotCell(
                text: String(ch),
                width: 1,
                fg: resolvedFG,
                bg: resolvedBG,
                bold: bold,
                dim: dim,
                hasExplicitBG: explicitBG
            ))
        }
        while cells.count < cols {
            cells.append(LongScreenshotCell(text: "", width: 1, fg: resolvedFG, bg: resolvedBG, hasExplicitBG: explicitBG))
        }
        return cells
    }

    func testTrimBlankRowsRetainsPaddingAndCapsToMostRecentMaxRows() {
        let cols = 20
        var rows: [[LongScreenshotCell]] = []
        for _ in 0..<5 { rows.append(blankRow(cols: cols)) }
        rows.append(textRow("first line", cols: cols))
        rows.append(textRow("middle line", cols: cols))
        rows.append(textRow("last line", cols: cols))
        for _ in 0..<8 { rows.append(blankRow(cols: cols)) }

        let trimmed = LongScreenshotRenderer.trimmedAndCappedRows(rows, maxRows: 600, paddingRows: 1)
        // 1 leading blank + 3 content rows + 1 trailing blank = 5 rows
        XCTAssertEqual(trimmed.count, 5)
        XCTAssertTrue(LongScreenshotRenderer.isBlankRow(trimmed[0]))
        XCTAssertFalse(LongScreenshotRenderer.isBlankRow(trimmed[1]))
        XCTAssertFalse(LongScreenshotRenderer.isBlankRow(trimmed[3]))
        XCTAssertTrue(LongScreenshotRenderer.isBlankRow(trimmed[4]))

        // Capping to maxRows keeps the bottom/most-recent rows
        let huge = (0..<720).map { textRow("row-\($0)", cols: cols) }
        let capped = LongScreenshotRenderer.trimmedAndCappedRows(huge, maxRows: 600, paddingRows: 0)
        XCTAssertEqual(capped.count, 600)
        let firstText = capped.first!.map(\.text).joined().trimmingCharacters(in: .whitespaces)
        let lastText = capped.last!.map(\.text).joined().trimmingCharacters(in: .whitespaces)
        XCTAssertEqual(firstText, "row-120")
        XCTAssertEqual(lastText, "row-719")
    }

    func testEffectiveScaleClampsHeightToMax16384Pixels() {
        // Normal height stays at 2.0x Retina
        XCTAssertEqual(LongScreenshotRenderer.effectiveScale(contentHeightPoints: 3000), 2.0, accuracy: 0.001)

        // Very tall 600-row capture downscales cleanly so pixel height <= 16,384 px
        let tallPt: CGFloat = 14_000
        let scale = LongScreenshotRenderer.effectiveScale(contentHeightPoints: tallPt)
        XCTAssertLessThan(scale, 2.0)
        XCTAssertLessThanOrEqual(Int((tallPt * scale).rounded(.up)), LongScreenshotRenderer.maxPixelHeight)
    }

    func testRenderMultiLineANSIWithAuroraHalfBlocksUserBandAndBorderProducesValidPNG() throws {
        let cols = 48
        let auroraTop = LongScreenshotRGB(hex: 0x7DCFFF)
        let auroraBot = LongScreenshotRGB(hex: 0xBB9AF7)
        let bandBG = LongScreenshotRGB(hex: 0x292E42)

        // Row 0: 24-bit half-block aurora shader (`▀` with explicit bottom bg)
        var auroraRow: [LongScreenshotCell] = []
        for c in 0..<cols {
            if c < 12 {
                auroraRow.append(LongScreenshotCell(
                    text: "▀",
                    width: 1,
                    fg: auroraTop,
                    bg: auroraBot,
                    hasExplicitBG: true
                ))
            } else {
                auroraRow.append(LongScreenshotCell(text: "", width: 1, fg: fg, bg: bg))
            }
        }

        // Row 1: Tinted user prompt band with `┃` accent bar
        var bandRow = textRow("┃  Ask Codex anything", cols: cols, fg: fg, bg: bandBG, explicitBG: true, bold: true)
        bandRow[0].fg = accent

        // Row 2: Dim + inverse + regular styled row
        var styledRow = textRow("── ● done · 2.4s · GPT-6.3-Astra", cols: cols, fg: LongScreenshotRGB(hex: 0x9ECE6A), dim: true)
        styledRow[3].dim = false
        styledRow[3].bold = true

        let grid = LongScreenshotGrid(
            cols: cols,
            rows: [blankRow(cols: cols), auroraRow, bandRow, styledRow, blankRow(cols: cols)],
            defaultBG: bg,
            defaultFG: fg,
            accentBorder: accent
        )

        let font = UIFont.monospacedSystemFont(ofSize: 13, weight: .regular)
        let rendered = try XCTUnwrap(LongScreenshotRenderer.render(grid: grid, font: font))
        XCTAssertEqual(rendered.rowCount, 5)

        let png = try XCTUnwrap(rendered.image.pngData())
        XCTAssertGreaterThan(png.count, 512)
        // PNG magic header
        XCTAssertEqual(Array(png.prefix(8)), [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])

        let cg = try XCTUnwrap(rendered.image.cgImage)
        XCTAssertGreaterThan(cg.width, 200)
        XCTAssertGreaterThan(cg.height, 80)
        XCTAssertLessThanOrEqual(cg.height, LongScreenshotRenderer.maxPixelHeight)

        // Inspect actual RGBA pixels to confirm non-blank rendering (multiple distinct colors: bg, accent border, aurora)
        let bytesPerRow = cg.width * 4
        var pixels = [UInt8](repeating: 0, count: bytesPerRow * cg.height)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let ctx = try XCTUnwrap(CGContext(
            data: &pixels,
            width: cg.width,
            height: cg.height,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))

        var distinctColors = Set<UInt32>()
        for i in stride(from: 0, to: pixels.count, by: 16) {
            let rgb = (UInt32(pixels[i]) << 16) | (UInt32(pixels[i + 1]) << 8) | UInt32(pixels[i + 2])
            distinctColors.insert(rgb)
        }
        XCTAssertGreaterThan(distinctColors.count, 5, "Rendered image must contain bg, accent border, aurora half-blocks, band tint, and glyphs")
        XCTAssertTrue(LongScreenshotRenderer.fileName().hasPrefix("long-"))
        XCTAssertTrue(LongScreenshotRenderer.fileName().hasSuffix(".png"))
    }

    func testCaptureModeLongKeyHasNoCollisionsAndEntryPointsExist() {
        let localModes = CaptureMode.available(hostEnabled: false)
        XCTAssertTrue(localModes.contains(.long))
        XCTAssertEqual(CaptureMode.long.key, "L")
        XCTAssertEqual(CaptureMode.long.action, "capture-long")
        XCTAssertFalse(CaptureMode.long.needsHost)

        let allModes = CaptureMode.available(hostEnabled: true)
        let keys = allModes.map { $0.key.uppercased() }
        XCTAssertEqual(keys.count, Set(keys).count, "CaptureMode keys must have zero collisions when host is enabled")

        let kb = KeybindingsCatalog.entries(leader: .option)
        XCTAssertTrue(kb.contains(where: { $0.action == "capture-long" }))
    }

    func testCodexTUISlashShotEmitsCaptureLongScreenshotAction() {
        var state = CodexTUIState(cols: 80, rows: 24, cwd: "/workspace", tints: .ansi16)
        _ = state.startFrame()

        let slashMatches = CodexTUISlashCatalog.matches(for: "/sh")
        XCTAssertTrue(slashMatches.contains(where: { $0.name == "/shot" }))

        let f1 = state.handleRawInput(Data("/shot\r".utf8))
        XCTAssertEqual(f1.actions, [.captureLongScreenshot])

        let f2 = state.handleRawInput(Data("/screenshot\r".utf8))
        XCTAssertEqual(f2.actions, [.captureLongScreenshot])
    }
}
