import Foundation
import XCTest

final class ThemeTests: XCTestCase {
    private func stock(_ name: String) throws -> String {
        let file = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "colors", withExtension: "toml", subdirectory: "Themes/" + name))
        return try String(contentsOf: file, encoding: .utf8)
    }

    func testAllBundledThemesExposeTerminalAndChromeColors() throws {
        let names = ["tokyo-night", "catppuccin", "gruvbox", "nord", "everforest", "kanagawa", "rose-pine", "matte-black", "ristretto"]
        for name in names {
            let palette = try OmarchyPalette(stock(name))
            for key in ["background", "lighter_background", "muted", "accent", "foreground", "dark_foreground", "green", "yellow", "red", "selection", "cursor"] {
                XCTAssertNotNil(palette.values[key], "\(name) missing \(key)")
            }
            XCTAssertEqual(palette.ansi.count, 16)
            XCTAssertEqual(palette.light, name == "rose-pine")
        }
    }

    func testNamedThemeSuppliesOptionalFallbacks() throws {
        let minimal = try stock("rose-pine").components(separatedBy: .newlines).filter {
            !$0.hasPrefix("bright_") && !$0.hasPrefix("mode ") && !$0.hasPrefix("selection ")
        }.joined(separator: "\n")
        let palette = try OmarchyPalette(minimal)
        XCTAssertEqual(palette.values["selection"], palette.values["muted"])
        XCTAssertEqual(palette.values["cursor"], palette.values["foreground"])
        XCTAssertEqual(palette.ansi[9], palette.values["red"])
        XCTAssertTrue(palette.light)
    }

    func testRejectsMissingOrMalformedRequiredColor() throws {
        let original = try stock("gruvbox")
        let missing = original.components(separatedBy: .newlines).filter { !$0.hasPrefix("dark_foreground ") }.joined(separator: "\n")
        XCTAssertThrowsError(try OmarchyPalette(missing)) { XCTAssertTrue($0.localizedDescription.contains("dark_foreground")) }
        XCTAssertThrowsError(try OmarchyPalette(original + "\naccent = '#ff00ee'"))
        XCTAssertThrowsError(try OmarchyPalette(original.replacingOccurrences(of: "#282828", with: "#xyzxyz")))
    }

    func testLegacyThemeAndNamedOverrides() throws {
        let fields = (0..<16).map { "color\($0) = '#\(String(format: "%06x", $0))' # ANSI" }
        let header = ["background = '#000000'", "foreground = '#FFFFFF'", "accent = '#aaABbc'", "green = '#ABCDEF'", "selection_background = '#012345'"]
        let palette = try OmarchyPalette((header + fields).joined(separator: "\n"))
        XCTAssertEqual(palette.values["green"], 0xabcdef)
        XCTAssertEqual(palette.values["lighter_background"], 0x0f0f0f)
        XCTAssertEqual(palette.values["dark_foreground"], 8)
        XCTAssertEqual(palette.values["selection"], 0x012345)
        XCTAssertEqual(palette.ansi[2], 0xabcdef)
        XCTAssertFalse(palette.light)
    }
}

final class StockThemeCatalogTests: XCTestCase {
    static let all = ["anduril-bluechip", "catppuccin", "catppuccin-latte", "ethereal", "everforest", "flexoki-light", "gruvbox", "hackerman", "jade-horse", "kanagawa", "last-horizon", "lumon", "lupine", "matte-black", "miasma", "nord", "retro-82", "ristretto", "rose-pine", "solitude", "starship", "tokyo-night", "vantablack", "white"]
    static let light: Set<String> = ["catppuccin-latte", "flexoki-light", "lupine", "rose-pine", "white"]
    private let bundle = Bundle(for: StockThemeCatalogTests.self)

    private func palette(_ name: String) throws -> OmarchyPalette {
        let url = try XCTUnwrap(bundle.url(forResource: "colors", withExtension: "toml", subdirectory: "Themes/" + name), name)
        return try OmarchyPalette(String(contentsOf: url, encoding: .utf8))
    }

    func testAll24UpstreamThemesLoadWithWallpaper() throws {
        XCTAssertEqual(Self.all.count, 24)
        for name in Self.all {
            let p = try palette(name)
            XCTAssertEqual(p.ansi.count, 16, name)
            for key in ["background", "lighter_background", "muted", "accent", "foreground", "dark_foreground", "green", "yellow", "red"] {
                XCTAssertNotNil(p.values[key], "\(name) \(key)")
                XCTAssertLessThanOrEqual(p.values[key] ?? 0, 0xFFFFFF)
            }
            XCTAssertEqual(p.light, Self.light.contains(name), name)
            let folder = bundle.bundleURL.appendingPathComponent("Wallpapers/\(name)")
            let files = WallpaperCatalog.discover(themeID: "builtin:" + name, hostStorageID: nil, documents: URL(fileURLWithPath: "/nonexistent"), bundleURL: bundle.bundleURL)
            XCTAssertGreaterThanOrEqual(files.count, 1, "\(name) wallpaper in \(folder.path)")
        }
    }

    func testShellTextIsLegibleOnEveryThemeIncludingLight() throws {
        for name in Self.all {
            let v = try palette(name).values.mapValues { Int($0) }
            let backgrounds = [v["background"]!, v["lighter_background"]!]
            XCTAssertGreaterThanOrEqual(ThemeContrast.ratio(v["foreground"]!, v["background"]!), 4.5, "\(name) fg/bg")
            let muted = ThemeContrast.legible(v["dark_foreground"]!, anchor: v["foreground"]!, on: backgrounds, minimum: 4.5)
            for b in backgrounds { XCTAssertGreaterThanOrEqual(ThemeContrast.ratio(muted, b), 4.5, "\(name) muted") }
            let accent = ThemeContrast.legible(v["accent"]!, anchor: v["foreground"]!, on: [v["background"]!], minimum: 3)
            XCTAssertGreaterThanOrEqual(ThemeContrast.ratio(accent, v["background"]!), 3, "\(name) accent")
            XCTAssertGreaterThanOrEqual(ThemeContrast.ratio(v["muted"]!, v["background"]!), 1.4, "\(name) border visible")
        }
    }

    /// The Omarchy Menu's submenu chevron reads on every bundled theme: 3:1 against the menu's background.
    func testOmarchyMenuChevronReadsOnEveryTheme() throws {
        for name in Self.all {
            let v = try palette(name).values.mapValues { Int($0) }
            let chevron = OmarchyMenuChevron.drawn(fg: v["foreground"]!, on: v["background"]!)
            XCTAssertGreaterThanOrEqual(ThemeContrast.ratio(chevron, v["background"]!), 3, name)
            XCTAssertLessThan(ThemeContrast.ratio(chevron, v["background"]!), ThemeContrast.ratio(v["foreground"]!, v["background"]!), name)
        }
    }

    func testLegibleLeavesGoodColorsAlone() {
        XCTAssertEqual(ThemeContrast.legible(0xFFFFFF, anchor: 0, on: [0], minimum: 4.5), 0xFFFFFF)
    }
}
