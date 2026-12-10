import CoreText
import UIKit
import XCTest
@testable import OPad

/// Every app in the AppGrid draws a real icon from the app bundle: an upstream PNG that loads, or a Nerd Font glyph
/// with ink in the bundled JetBrainsMono Nerd Font (never a missing-glyph box).
@MainActor
final class AppIconBundleTests: XCTestCase {
    private func storage() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString) }

    /// Non-nil, non-empty outline for the glyph in the bundled Regular face.
    private func assertInk(_ glyph: String, _ label: String, file: StaticString = #filePath, line: UInt = #line) {
        let font = CTFontCreateWithName("JetBrainsMonoNF-Regular" as CFString, 56, nil)
        XCTAssertEqual(CTFontCopyPostScriptName(font) as String, "JetBrainsMonoNF-Regular", "bundled font not registered", file: file, line: line)
        let utf16 = Array(glyph.utf16)
        var glyphs = [CGGlyph](repeating: 0, count: utf16.count)
        XCTAssertTrue(CTFontGetGlyphsForCharacters(font, utf16, &glyphs, utf16.count), "\(label): no glyph in cmap", file: file, line: line)
        XCTAssertNotEqual(glyphs[0], 0, "\(label): .notdef", file: file, line: line)
        guard let path = CTFontCreatePathForGlyph(font, glyphs[0], nil) else {
            return XCTFail("\(label): glyph has no outline", file: file, line: line)
        }
        let box = path.boundingBoxOfPath
        XCTAssertTrue(box.width > 1 && box.height > 1, "\(label): empty ink \(box)", file: file, line: line)
    }

    func testEveryAppGridAppLoadsABundledPNGOrAnInkedGlyph() {
        let wm = WindowManager(storage: storage())
        let apps = (wm.buildOmarchyMenuRoot().children?.first { $0.id == "root.apps" }?.children ?? []).filter { $0.action != nil }
        XCTAssertGreaterThanOrEqual(apps.count, 32)
        var images = 0, glyphs = 0
        for app in apps {
            switch AppIconResolver.icon(for: app) {
            case .image(let name)?:
                images += 1
                let image = UIImage(named: name, in: Bundle.main, compatibleWith: nil)
                XCTAssertNotNil(image, "\(app.label): \(name).png not in the app bundle")
                XCTAssertGreaterThanOrEqual(image?.size.width ?? 0, 256, app.label)
                XCTAssertNotNil(AppIconImages.image(name, side: 56, scale: 2), app.label)
            case .glyph(let glyph)?:
                glyphs += 1
                XCTAssertFalse(["\u{F059F}", "\u{F07B7}", "\u{F018D}", "\u{F00FB}"].contains(glyph), "\(app.label): generic glyph")
                assertInk(glyph, app.label)
            case .monogram?, .file?, nil:
                XCTFail("\(app.label) has no real icon")
            }
        }
        XCTAssertEqual(images, 22)
        XCTAssertEqual(glyphs, 14)
    }

    func testEveryResolverAssetShipsAndEveryFallbackGlyphHasInk() {
        for name in AppIconResolver.bundledImageNames {
            XCTAssertNotNil(UIImage(named: name, in: Bundle.main, compatibleWith: nil), name)
        }
        for (app, code) in AppIconResolver.glyphCodepoints {
            assertInk(String(UnicodeScalar(code)!), app)
        }
    }
}
