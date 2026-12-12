import Foundation
import SwiftTerm
import UIKit
import WebKit

/// Captures full scrollable terminal / Codex TUI buffers and scrollable `WKWebView` pages
/// into crisp Retina PNGs for OPad's `capture-long` ("Long Screenshot") pipeline.
@MainActor enum LongScreenshotCapture {
    static let maxWebSlices = 12
    static let maxWebPixelHeight = 12_000

    /// Extracts the entire retained normal buffer from a SwiftTerm `TerminalView` via SwiftTerm 2.0's
    /// thread-safe `terminalContentSnapshot(region: .all, buffer: .normal)` and renders it into one crisp PNG.
    static func captureTerminal(session: TerminalSession, theme: Theme) -> (image: UIImage, rowCount: Int)? {
        let view = session.view
        guard let snapshot = view.terminalContentSnapshot(region: .all, buffer: .normal)
            ?? view.terminalContentSnapshot(region: .all, buffer: .active) else {
            return nil
        }

        let defaultBG = snapshot.backgroundColor.map(rgb(from:)) ?? LongScreenshotRGB(uiColor: theme.bg)
        let defaultFG = snapshot.foregroundColor.map(rgb(from:)) ?? LongScreenshotRGB(uiColor: theme.fg)
        let accentBorder = LongScreenshotRGB(uiColor: theme.accent)

        var ansi16: [LongScreenshotRGB] = []
        if !snapshot.palette.isEmpty {
            ansi16 = snapshot.palette.prefix(16).map(rgb(from:))
        } else {
            ansi16 = theme.palette.ansi.prefix(16).map { LongScreenshotRGB(hex: $0) }
        }
        let fullPalette = snapshot.palette.map(rgb(from:))

        func resolveColor(_ color: Attribute.Color, isForeground: Bool) -> (rgb: LongScreenshotRGB, explicit: Bool) {
            switch color {
            case .defaultColor:
                return (isForeground ? defaultFG : defaultBG, false)
            case .defaultInvertedColor:
                return (isForeground ? defaultBG : defaultFG, false)
            case .ansi256(let code):
                let idx = Int(code)
                if idx < fullPalette.count {
                    return (fullPalette[idx], true)
                }
                return (LongScreenshotRGB.xterm256(code, ansi16: ansi16), true)
            case .trueColor(let r, let g, let b):
                return (LongScreenshotRGB(r: r, g: g, b: b), true)
            }
        }

        var gridRows: [[LongScreenshotCell]] = []
        gridRows.reserveCapacity(snapshot.rows.count)

        for rowSnap in snapshot.rows {
            var cells: [LongScreenshotCell] = []
            cells.reserveCapacity(rowSnap.cells.count)
            for cellSnap in rowSnap.cells {
                let attr = cellSnap.attribute
                let style = attr.style
                let fgResolved = resolveColor(attr.fg, isForeground: true)
                let bgResolved = resolveColor(attr.bg, isForeground: false)

                var fg = fgResolved.rgb
                var bg = bgResolved.rgb
                var hasExplicitBG = bgResolved.explicit

                if style.contains(.inverse) {
                    let oldFG = fg
                    fg = bg
                    bg = oldFG
                    hasExplicitBG = true
                }
                if style.contains(.invisible) {
                    fg = bg
                }
                if bg == defaultBG && !style.contains(.inverse) {
                    hasExplicitBG = false
                }

                cells.append(LongScreenshotCell(
                    text: cellSnap.text,
                    width: cellSnap.width,
                    fg: fg,
                    bg: bg,
                    bold: style.contains(.bold),
                    italic: style.contains(.italic),
                    dim: style.contains(.dim),
                    underline: style.contains(.underline),
                    strikethrough: style.contains(.crossedOut),
                    hasExplicitBG: hasExplicitBG
                ))
            }
            gridRows.append(cells)
        }

        let grid = LongScreenshotGrid(
            cols: max(1, snapshot.dimensions.cols),
            rows: gridRows,
            defaultBG: defaultBG,
            defaultFG: defaultFG,
            accentBorder: accentBorder
        )
        return LongScreenshotRenderer.render(grid: grid, font: view.font)
    }

    /// Captures a scrollable `WKWebView` by stepping `contentOffset.y` in bounded viewport slices
    /// (capped at 12 slices / 12,000 px), compositing vertically, and always restoring scroll state.
    static func captureWebView(_ webView: WKWebView) async -> (image: UIImage, sliceCount: Int)? {
        let viewport = webView.bounds.size
        guard viewport.width >= 10, viewport.height >= 10 else { return nil }

        let scrollView = webView.scrollView
        let savedOffset = scrollView.contentOffset
        let savedShowsV = scrollView.showsVerticalScrollIndicator
        let savedShowsH = scrollView.showsHorizontalScrollIndicator

        scrollView.showsVerticalScrollIndicator = false
        scrollView.showsHorizontalScrollIndicator = false
        defer {
            scrollView.setContentOffset(savedOffset, animated: false)
            scrollView.showsVerticalScrollIndicator = savedShowsV
            scrollView.showsHorizontalScrollIndicator = savedShowsH
        }

        let preferredScale: CGFloat = min(2.0, webView.window?.screen.scale ?? 2.0)
        let rawContentHeight = max(viewport.height, scrollView.contentSize.height)
        let maxHeightBySlices = viewport.height * CGFloat(maxWebSlices)
        let maxHeightByPixels = CGFloat(maxWebPixelHeight) / max(1.0, preferredScale)
        let targetHeight = min(rawContentHeight, min(maxHeightBySlices, maxHeightByPixels))

        let maxScrollY = max(0, scrollView.contentSize.height - viewport.height)
        var slices: [(image: UIImage, drawY: CGFloat, cropTopPt: CGFloat)] = []
        var offsetY: CGFloat = 0

        while offsetY < targetHeight - 0.5 && slices.count < maxWebSlices {
            let clampedOffset = min(offsetY, maxScrollY)
            let overlap = offsetY - clampedOffset
            scrollView.setContentOffset(CGPoint(x: savedOffset.x, y: clampedOffset), animated: false)
            try? await Task.sleep(for: .milliseconds(70))

            let cfg = WKSnapshotConfiguration()
            cfg.rect = CGRect(origin: .zero, size: viewport)
            guard let snap = try? await webView.takeSnapshot(configuration: cfg) else {
                break
            }
            slices.append((image: snap, drawY: offsetY, cropTopPt: max(0, overlap)))
            if clampedOffset >= maxScrollY && offsetY + viewport.height >= targetHeight - 0.5 {
                break
            }
            offsetY += viewport.height
        }

        guard !slices.isEmpty else { return nil }
        let finalHeight = min(targetHeight, slices.last.map { $0.drawY + (viewport.height - $0.cropTopPt) } ?? viewport.height)
        let scale = LongScreenshotRenderer.effectiveScale(
            contentHeightPoints: finalHeight,
            preferredScale: preferredScale,
            maxPixelHeight: maxWebPixelHeight
        )

        let format = UIGraphicsImageRendererFormat()
        format.opaque = true
        format.scale = scale
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: viewport.width, height: finalHeight), format: format)
        let composed = renderer.image { renderCtx in
            let ctx = renderCtx.cgContext
            for slice in slices {
                let sliceHeight = min(viewport.height - slice.cropTopPt, finalHeight - slice.drawY)
                guard sliceHeight > 0 else { continue }
                ctx.saveGState()
                ctx.clip(to: CGRect(x: 0, y: slice.drawY, width: viewport.width, height: sliceHeight))
                slice.image.draw(in: CGRect(x: 0, y: slice.drawY - slice.cropTopPt, width: viewport.width, height: viewport.height))
                ctx.restoreGState()
            }
        }
        return (composed, slices.count)
    }

    private static func rgb(from color: SwiftTerm.Color) -> LongScreenshotRGB {
        LongScreenshotRGB(
            r: UInt8(min(255, Int((Double(color.red) / 65535.0 * 255.0).rounded()))),
            g: UInt8(min(255, Int((Double(color.green) / 65535.0 * 255.0).rounded()))),
            b: UInt8(min(255, Int((Double(color.blue) / 65535.0 * 255.0).rounded())))
        )
    }
}
