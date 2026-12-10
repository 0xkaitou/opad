import SwiftUI
import UIKit
import XCTest
@testable import OPad

/// Icon sweep (Boss, via agy 20261203-161758-e069bc: "app icon centering issues in the search bar some of the icons are
/// getting clipped"). Every icon the shell draws (each Omarchy Menu row, every AppGrid app, every bundled PNG and
/// fallback glyph, every dock badge glyph) is rendered unclipped in a canvas twice its box, and its ink must lie wholly
/// inside the box (nothing a container could clip) and sit centred in it.
@MainActor
final class IconCentringTests: XCTestCase {
    private static let sizes: [CGFloat] = [14 / 0.8, 22, 36, 56]

    private struct Ink { let box: CGRect; let canvas: CGSize }

    /// Renders `view` centred in a 2×`size` transparent canvas at 2x and returns the bounding box of its ink (alpha > 8).
    private func ink<V: View>(_ view: V, size: CGFloat) -> Ink? {
        let side = size * 2
        let renderer = ImageRenderer(content: ZStack { view.frame(width: size, height: size) }
            .frame(width: side, height: side)
            .foregroundStyle(.black))
        renderer.scale = 2
        guard let cg = renderer.cgImage else { return nil }
        let w = cg.width, h = cg.height
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        let ctx = CGContext(data: &pixels, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        var minX = w, minY = h, maxX = -1, maxY = -1
        for y in 0..<h { for x in 0..<w where pixels[(y * w + x) * 4 + 3] > 8 {
            minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
        } }
        guard maxX >= 0 else { return nil }
        // Back to points.
        return Ink(box: CGRect(x: CGFloat(minX) / 2, y: CGFloat(minY) / 2,
                               width: CGFloat(maxX - minX + 1) / 2, height: CGFloat(maxY - minY + 1) / 2),
                   canvas: CGSize(width: side, height: side))
    }

    /// Ink inside the centred `size` box and its centre within `tolerance` of the box centre.
    private func assertCentred(_ label: String, _ ink: Ink?, size: CGFloat, tolerance: CGFloat, margin: CGFloat = 0,
                               file: StaticString = #filePath, line: UInt = #line) {
        guard let ink else { return XCTFail("\(label) @\(size): drew nothing", file: file, line: line) }
        let box = CGRect(x: size / 2, y: size / 2, width: size, height: size).insetBy(dx: margin - 0.5, dy: margin - 0.5)
        XCTAssertTrue(box.contains(ink.box), "\(label) @\(size): ink \(ink.box) leaves its \(size) pt box (would clip)",
                      file: file, line: line)
        let dx = ink.box.midX - size, dy = ink.box.midY - size
        XCTAssertLessThanOrEqual(abs(dx), tolerance, "\(label) @\(size): ink off-centre by dx \(dx)", file: file, line: line)
        XCTAssertLessThanOrEqual(abs(dy), tolerance, "\(label) @\(size): ink off-centre by dy \(dy)", file: file, line: line)
    }

    private func menuIcons() -> [(String, AppIcon)] {
        let wm = WindowManager(storage: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        var out: [(String, AppIcon)] = []
        func walk(_ item: OmarchyMenuItem) {
            if let icon = AppIconResolver.icon(for: item) { out.append((item.id, icon)) }
            item.children?.forEach(walk)
        }
        walk(wm.buildOmarchyMenuRoot())
        return out
    }

    func testEveryMenuRowGlyphIsADrawableOutline() {
        let icons = menuIcons()
        XCTAssertGreaterThan(icons.count, 100)
        for (id, icon) in icons {
            guard case .glyph(let glyph) = icon else { continue }
            // The Text fallback draws a line box that can sit off-centre or overflow: every shipped glyph must have ink.
            XCTAssertNotNil(GlyphInkShape(glyph), "\(id): \(glyph.unicodeScalars.map { String($0.value, radix: 16) }) has no outline")
        }
    }

    func testEveryMenuAndAppIconSitsWholeAndCentredInItsBox() {
        var seen = Set<String>(), checked = 0
        var icons = menuIcons()
        icons += AppIconResolver.bundledImageNames.sorted().map { ("png.\($0)", AppIcon.image($0)) }
        icons += AppIconResolver.glyphCodepoints.sorted { $0.key < $1.key }
            .map { ("glyph.\($0.key)", AppIcon.glyph(String(UnicodeScalar($0.value)!))) }
        icons.append(("monogram", .monogram("W")))
        for (id, icon) in icons {
            let key: String
            switch icon {
            case .image(let n): key = "i" + n
            case .glyph(let g): key = "g" + g
            case .monogram(let m): key = "m" + m
            case .file(let p, _): key = "f" + p
            }
            guard seen.insert(key).inserted else { continue }
            for size in Self.sizes {
                // Glyph and monogram ink is centred by construction: half a device pixel plus antialiasing.
                // PNGs carry their own upstream drop shadow (hey, browser, terminal: up to 1.3% low).
                let tolerance: CGFloat = if case .image = icon { max(0.75, size * 0.02) } else { 0.75 }
                // Every kind leaves a clear rim: images their safe inset, glyphs and monograms the 10% around their 80%.
                let margin = (size * AppIconView.imageInset).rounded(.down) / 2
                assertCentred(id, ink(AppIconView(icon: icon, size: size, ink: .white), size: size), size: size,
                              tolerance: tolerance, margin: margin)
                checked += 1
            }
        }
        XCTAssertGreaterThan(checked, 200)
    }

    func testEveryDockBadgeGlyphIsCentredInItsBadge() {
        for kind in TileKind.allCases {
            let glyph = DockGlyph.glyph(kind)
            // The badge is opaque; render the glyph's ink alone in the badge's place to measure it.
            let view = DockIcon(glyph: glyph, badge: .clear, ink: .black)
            let size = DockModel.iconSize
            let measured = ink(view, size: size)
            assertCentred("dock.\(kind)", measured, size: size, tolerance: 0.75)
            if let box = measured?.box {
                XCTAssertEqual(max(box.width, box.height), DockGlyph.ink, accuracy: 1, "dock.\(kind): ink is the dock's 22 pt")
            }
        }
    }

    // MARK: craft-nitpicker REPORT.md (icon-sweep baseline adf4240): D2, D3, D5, D6, D7

    /// D6 + D2: every bundled PNG's ink has the same long side in its box whatever margin its art ships with (padded
    /// Browser/Terminal/DeepSeek/Qwen, full-bleed Spotify/Zoom, wide YouTube/Docker), and it sits beside a glyph's.
    func testEveryPNGInksTheSameOpticalSizeAsItsNeighbours() {
        for size: CGFloat in [22, 56] {
            for name in AppIconResolver.bundledImageNames.sorted() {
                guard let box = ink(AppIconView(icon: .image(name), size: size), size: size)?.box else { XCTFail(name); continue }
                // The art's own drop shadow / antialiased rim: within a point (two at 56).
                XCTAssertEqual(max(box.width, box.height), AppIconView.imageInk(size), accuracy: size > 30 ? 2 : 1,
                               "\(name) @\(size): ink \(box.size)")
            }
            let glyph = ink(AppIconView(icon: .glyph(String(UnicodeScalar(0xF0430)!)), size: size), size: size)!.box
            XCTAssertEqual(max(glyph.width, glyph.height) / AppIconView.imageInk(size), 0.8 / 0.84, accuracy: 0.06,
                           "a PNG row and a glyph row read one size (D2)")
        }
    }

    /// D3: a toast's glyph is its outline, whole and centred in its box, never a clipped 14 pt line box.
    func testToastGlyphIsWhole() {
        let size = NotificationStackView.glyphBox
        for code: UInt32 in [0xF0430, 0xF04C5, 0xE6AE, 0xF31A, 0xF140B] {
            let measured = ink(AppIconView(icon: .glyph(String(UnicodeScalar(code)!)), size: size), size: size)
            assertCentred("toast.\(String(code, radix: 16))", measured, size: size, tolerance: 0.75)
            if let box = measured?.box { XCTAssertEqual(max(box.width, box.height), size * 0.8, accuracy: 0.75) }
        }
    }

    /// D5: a two-line name (Activity Monitor) leaves its icon on the same row line as a one-line name.
    func testAppGridIconsShareOneRowLineWhateverTheLabel() throws {
        let wm = WindowManager(storage: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        let grid = AppGridView(wm: wm)
        func iconTop(_ label: String) throws -> CGFloat {
            let item = OmarchyMenuItem(id: "apps.\(label)", icon: "", label: label)
            // The icon is the cell's topmost ink; both names resolve to the same monogram kind.
            let renderer = ImageRenderer(content: grid.cellView(item, selected: false))
            renderer.scale = 1
            let cg = try XCTUnwrap(renderer.cgImage)
            let w = cg.width, h = cg.height
            var px = [UInt8](repeating: 0, count: w * h * 4)
            let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
            for y in 0..<h { for x in 0..<w where px[(y * w + x) * 4 + 3] > 8 { return CGFloat(y) } }
            XCTFail("\(label): drew nothing"); return 0
        }
        let one = try iconTop("Zed"), two = try iconTop("Zed Workbench Studio Extended Edition")
        XCTAssertEqual(one, two, accuracy: 1, "one-line and two-line names put their icons on one line")
    }

    /// D7: a running htop shows its own glyph, Google Maps at www.google.com/maps its own PNG, and a running app's PNG
    /// inks the same 32 pt as the badges beside it.
    func testDockShowsEachRunningAppsOwnIconAtTheBadgesSize() throws {
        XCTAssertEqual(AppIconResolver.icon(webURL: "https://www.google.com/maps"), AppIconResolver.known(app: "Google Maps"))
        XCTAssertEqual(AppIconResolver.icon(webURL: "https://www.google.com/maps/place/x"), AppIconResolver.known(app: "Google Maps"))
        XCTAssertEqual(AppIconResolver.icon(webURL: "https://maps.google.com/"), AppIconResolver.known(app: "Google Maps"))
        XCTAssertNil(AppIconResolver.icon(webURL: "https://www.google.com/mapsearch"))
        XCTAssertNil(AppIconResolver.icon(webURL: "https://www.google.com/"))
        guard case .glyph? = AppIconResolver.known(app: "htop") else { return XCTFail("htop has its own glyph") }
        for name in AppIconResolver.bundledImageNames.sorted() {
            let measured = ink(DockAppImage(icon: .image(name)), size: DockModel.iconSize)
            assertCentred("dock.png.\(name)", measured, size: DockModel.iconSize, tolerance: 1)
            if let box = measured?.box { XCTAssertEqual(max(box.width, box.height), DockGlyph.badge, accuracy: 1.5, name) }
        }
    }
}
