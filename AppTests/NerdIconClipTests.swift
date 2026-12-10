import XCTest
import SwiftUI
import UIKit
@testable import OPad

/// Nerd Font Material glyphs have ink wider than the font's one-cell advance: drawn as a bare Text, their right side was
/// sliced off (Files toolbar and sidebar). NerdIcon draws the outline instead, whole and centred in its box.
@MainActor final class NerdIconClipTests: XCTestCase {
    /// Every glyph the Files, Viewer and Present views draw through NerdIcon.
    static let codes: [UInt32] = [0xF0140, 0xF0141, 0xF0142, 0xF0143, 0xF0156, 0xF0190, 0xF0214, 0xF0219, 0xF021F, 0xF0223,
                                  0xF0226, 0xF022B, 0xF024B, 0xF0257, 0xF0293, 0xF02D7, 0xF02DA, 0xF0349, 0xF03E4, 0xF0403,
                                  0xF040A, 0xF0415, 0xF0467, 0xF048B, 0xF05C4, 0xF075A, 0xF0770, 0xF082E, 0xF0A7A, 0xF0E4D]
    static var glyphs: [String] {
        codes.map(BarGlyph.g) + [BarGlyph.alertCircle, BarGlyph.check, BarGlyph.chevronDown, BarGlyph.chevronLeft, BarGlyph.chevronRight,
                                 BarGlyph.chevronUp, BarGlyph.close, BarGlyph.draw, BarGlyph.magnify, BarGlyph.minus, BarGlyph.plus]
    }

    /// Bounding box of the drawn pixels, in points, inside an image rendered at scale 2.
    private func inkRect<V: View>(_ view: V) throws -> (ink: CGRect, size: CGSize) {
        let renderer = ImageRenderer(content: view.foregroundStyle(Color.black))
        renderer.scale = 2
        let cg = try XCTUnwrap(renderer.cgImage)
        let w = cg.width, h = cg.height
        var px = [UInt8](repeating: 0, count: w * h * 4)
        let ctx = try XCTUnwrap(CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        var minX = w, minY = h, maxX = -1, maxY = -1
        for y in 0..<h { for x in 0..<w where px[(y * w + x) * 4 + 3] > 8 {
            minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
        } }
        let size = CGSize(width: CGFloat(w) / 2, height: CGFloat(h) / 2)
        guard maxX >= 0 else { return (.null, size) }
        return (CGRect(x: CGFloat(minX) / 2, y: CGFloat(minY) / 2, width: CGFloat(maxX - minX + 1) / 2, height: CGFloat(maxY - minY + 1) / 2), size)
    }

    func testEveryFilesAndViewerGlyphIsDrawnWholeAndCentred() throws {
        for glyph in Self.glyphs {
            let name = String(format: "U+%X", glyph.unicodeScalars.first!.value)
            for size: CGFloat in [10, 13, 14, 22, 40] {
                let layout = try XCTUnwrap(NerdIcon.layout(glyph, size: size), "\(name) is in the font")
                let (ink, box) = try inkRect(NerdIcon(glyph, size: size))
                XCTAssertFalse(ink.isNull, "\(name) draws")
                XCTAssertEqual(box.width, layout.box.width, accuracy: 0.5)
                // Whole: the drawn ink is as wide and tall as the glyph's outline, so no edge was cut.
                XCTAssertEqual(ink.width, layout.ink.width, accuracy: 1.5, "\(name) at \(size) pt is drawn full width")
                XCTAssertEqual(ink.height, layout.ink.height, accuracy: 1.5, "\(name) at \(size) pt is drawn full height")
                // Inside, with room on every edge, and centred.
                XCTAssertGreaterThan(ink.minX, 0, "\(name) left edge"); XCTAssertLessThan(ink.maxX, box.width, "\(name) right edge")
                XCTAssertGreaterThanOrEqual(ink.minY, 0, "\(name) top edge"); XCTAssertLessThanOrEqual(ink.maxY, box.height, "\(name) bottom edge")
                XCTAssertEqual(ink.midX, box.width / 2, accuracy: 1.0, "\(name) centred across")
                XCTAssertEqual(ink.midY, box.height / 2, accuracy: 1.0, "\(name) centred down")
            }
        }
    }

    /// The bug the audit saw: a bare Text of the Recents clock is cut, NerdIcon of it is not.
    func testBareTextCutsTheRecentsClockAndNerdIconDoesNot() throws {
        let clock = BarGlyph.g(0xF02DA)
        let layout = try XCTUnwrap(NerdIcon.layout(clock, size: 13))
        let bare = try inkRect(Text(clock).font(.custom(BarGlyph.fontName, fixedSize: 13)))
        let icon = try inkRect(NerdIcon(clock, size: 13))
        XCTAssertLessThan(bare.ink.width, layout.ink.width - 1, "a bare Text slices the clock's right side")
        XCTAssertEqual(icon.ink.width, layout.ink.width, accuracy: 1.0, "NerdIcon draws the whole clock")
    }

    /// The sidebar and the toolbar draw in fixed slots: the icon box fits them, so neighbours never overlap the ink.
    func testFilesSlotsHoldTheirIcons() throws {
        let files = FilesController(documents: FileManager.default.temporaryDirectory, defaults: UserDefaults(suiteName: "nerd-" + UUID().uuidString)!)
        for entry in files.sidebar { XCTAssertLessThanOrEqual(try XCTUnwrap(NerdIcon.layout(entry.glyph, size: 13)).box.width, 16, entry.title) }
        for code in Self.codes { XCTAssertLessThanOrEqual(try XCTUnwrap(NerdIcon.layout(BarGlyph.g(code), size: 14)).box.width, 26) }
    }

    // MARK: Every Nerd glyph in the app source

    /// Every private-use glyph App/ and Core/ name (literal, `\u{...}` or `BarGlyph.g(0x...)`): the bar and its panels
    /// (Network/Wi-Fi, Audio, Power, Calendar, Bluetooth), the Omarchy menu, pickers, Clipboard, Files, Viewer, OSD, dock.
    static func sourceGlyphs() throws -> [String] {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        var codes = Set<UInt32>()
        let escape = try NSRegularExpression(pattern: #"\\u\{0*([0-9a-fA-F]{4,6})\}|\bg\(0x([0-9a-fA-F]{4,6})\)"#)
        for dir in ["App", "Core"] {
            let files = try XCTUnwrap(FileManager.default.enumerator(at: root.appendingPathComponent(dir), includingPropertiesForKeys: nil))
            for case let url as URL in files where url.pathExtension == "swift" {
                let text = try String(contentsOf: url, encoding: .utf8)
                for scalar in text.unicodeScalars where (0xE000...0xF8FF).contains(scalar.value) || scalar.value >= 0xF0000 {
                    codes.insert(scalar.value)
                }
                for m in escape.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                    for i in 1...2 where m.range(at: i).location != NSNotFound {
                        let v = UInt32(String(text[Range(m.range(at: i), in: text)!]), radix: 16)!
                        if (0xE000...0xF8FF).contains(v) || v >= 0xF0000 { codes.insert(v) }
                    }
                }
            }
        }
        return codes.sorted().map(BarGlyph.g)
    }

    func testEveryGlyphTheAppDrawsIsWholeAtPanelSizes() throws {
        let glyphs = try Self.sourceGlyphs()
        XCTAssertGreaterThan(glyphs.count, 100, "the source scan found the app's glyphs")
        // The ones Boss saw clipped: the Network panel's option rows, checks and forget buttons.
        for g in ["\u{F0142}", "\u{F012C}", BarGlyph.close, BarGlyph.magnify, BarGlyph.chevronRight, "\u{F0209}", "\u{F00ED}"] {
            XCTAssertTrue(glyphs.contains(g), String(format: "U+%X", g.unicodeScalars.first!.value))
        }
        var drawn = 0
        for glyph in glyphs {
            let name = String(format: "U+%X", glyph.unicodeScalars.first!.value)
            for size: CGFloat in [11, 13, 15, 24, 32] {
                guard let layout = NerdIcon.layout(glyph, size: size) else { continue }  // not in the font: nothing to clip
                let (ink, box) = try inkRect(NerdIcon(glyph, size: size))
                guard !ink.isNull else { continue }  // a blank glyph (space-like) has no ink
                drawn += 1
                XCTAssertEqual(ink.width, layout.ink.width, accuracy: 1.5, "\(name) at \(size) pt is drawn full width")
                XCTAssertEqual(ink.height, layout.ink.height, accuracy: 1.5, "\(name) at \(size) pt is drawn full height")
                XCTAssertGreaterThan(ink.minX, 0, "\(name) \(size) left"); XCTAssertLessThan(ink.maxX, box.width, "\(name) \(size) right")
                XCTAssertGreaterThanOrEqual(ink.minY, 0, "\(name) \(size) top"); XCTAssertLessThanOrEqual(ink.maxY, box.height, "\(name) \(size) bottom")
            }
        }
        XCTAssertGreaterThan(drawn, glyphs.count * 4, "nearly every glyph is in the font and drawn")
    }

    /// The bar icon and the address-strip icon put NerdIcon in a fixed slot: the slot holds the whole ink.
    func testBarAndAddressSlotsHoldTheWholeIcon() throws {
        for glyph in [BarGlyph.close, BarGlyph.magnify, "\u{F05A9}", "\u{F0E0C}", "\u{F0142}"] {
            guard let bar = NerdIcon.layout(glyph, size: BarGlyph.fontSize(for: glyph)) else { continue }
            let (ink, box) = try inkRect(BarIcon(glyph: glyph, color: .black))
            XCTAssertEqual(ink.width, bar.ink.width, accuracy: 1.5); XCTAssertEqual(ink.height, bar.ink.height, accuracy: 1.5)
            XCTAssertEqual(ink.midX, box.width / 2, accuracy: 1.0); XCTAssertEqual(ink.midY, box.height / 2, accuracy: 1.0)
            let address = try XCTUnwrap(NerdIcon.layout(glyph, size: 13))
            let (aInk, _) = try inkRect(AddressIcon(glyph))
            XCTAssertEqual(aInk.width, address.ink.width, accuracy: 1.5)
        }
    }
}
