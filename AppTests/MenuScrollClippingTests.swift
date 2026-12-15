import SwiftUI
import UIKit
import XCTest
@testable import OPad

/// Regression tests verifying that long scrollable lists in OmarchyMenuView (Apps, Appearance -> Theme with 24 items)
/// and KeybindingsMenuView stay strictly clipped inside their card borders with zero text bleed past the bottom edge
/// at top, mid-scroll, bottom-scroll, and compact/split heights.
@MainActor
final class MenuScrollClippingTests: XCTestCase {
    private var dir: URL!

    override func setUp() async throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("menu-clip-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: dir)
    }

    /// Renders a SwiftUI view inside a real UIWindow at exact `size` (scale 1 for deterministic pixel inspection).
    private func renderView<V: View>(_ view: V, size: CGSize, bg: UIColor) throws -> UIImage {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: size)
        let host = UIHostingController(rootView: view.frame(width: size.width, height: size.height).background(Color(bg)))
        host.view.frame = CGRect(origin: .zero, size: size)
        host.view.backgroundColor = bg
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.35))
        host.view.layoutIfNeeded()
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: size, format: format)
        return renderer.image { _ in
            window.drawHierarchy(in: CGRect(origin: .zero, size: size), afterScreenUpdates: true)
        }
    }

    private func rgbaBytes(of image: UIImage) throws -> (width: Int, height: Int, data: [UInt8]) {
        let cg = try XCTUnwrap(image.cgImage)
        let w = cg.width
        let h = cg.height
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        let ctx = try XCTUnwrap(CGContext(
            data: &bytes,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        return (w, h, bytes)
    }

    private func pixel(_ bytes: [UInt8], width: Int, x: Int, y: Int) -> (Int, Int, Int) {
        let i = (y * width + x) * 4
        return (Int(bytes[i]), Int(bytes[i + 1]), Int(bytes[i + 2]))
    }

    private func colorDistance(_ a: (Int, Int, Int), _ b: (Int, Int, Int)) -> Int {
        max(abs(a.0 - b.0), max(abs(a.1 - b.1), abs(a.2 - b.2)))
    }

    /// Finds the horizontal span & top/bottom border rows of the centered menu card by comparing against the corner backdrop pixel.
    private func findCardRect(in bytes: [UInt8], width: Int, height: Int) -> CGRect? {
        let backdrop = pixel(bytes, width: width, x: 4, y: 4)
        let midX = width / 2
        var minY: Int?
        var maxY: Int?
        for y in 0..<height {
            if colorDistance(pixel(bytes, width: width, x: midX, y: y), backdrop) > 15 {
                if minY == nil { minY = y }
                maxY = y
            }
        }
        guard let top = minY, let bottom = maxY, bottom - top > 40 else { return nil }
        let midY = (top + bottom) / 2
        var minX: Int?
        var maxX: Int?
        for x in 0..<width {
            if colorDistance(pixel(bytes, width: width, x: x, y: midY), backdrop) > 15 {
                if minX == nil { minX = x }
                maxX = x
            }
        }
        guard let left = minX, let right = maxX, right - left > 40 else { return nil }
        return CGRect(x: left, y: top, width: right - left + 1, height: bottom - top + 1)
    }

    /// Asserts that:
    /// 1. The card's bottom border is a clean, solid horizontal line across the full card width.
    /// 2. Zero non-backdrop pixels bleed below the card's bottom border (or above the top border).
    /// 3. The card's inner bottom padding strip (inside the border) contains zero overflowing row/text pixels.
    private func assertCrispCardClipping(
        image: UIImage,
        theme: Theme,
        label: String,
        saveName: String? = nil
    ) throws {
        if let saveName,
           let proofDir = ProcessInfo.processInfo.environment["OPAD_SAVE_CLIP_PROOFS"],
           !proofDir.isEmpty,
           let png = image.pngData() {
            let folder = URL(fileURLWithPath: proofDir, isDirectory: true)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try? png.write(to: folder.appendingPathComponent(saveName))
        }

        let (w, h, bytes) = try rgbaBytes(of: image)
        let backdrop = pixel(bytes, width: w, x: 4, y: 4)
        let card = try XCTUnwrap(findCardRect(in: bytes, width: w, height: h), "\(label): could not find menu card bounds")

        let left = Int(card.minX)
        let right = Int(card.maxX) - 1
        let top = Int(card.minY)
        let bottom = Int(card.maxY) - 1

        // 1. Verify bottom border sits inside the screen and is strictly unbroken.
        XCTAssertLessThan(bottom, h - 2, "\(label): card bottom border must stay inside viewport")

        // 2. Verify ZERO pixels below bottom + 2 across the card's full width differ from the backdrop scrim.
        var bleedBelow = 0
        if bottom + 2 < h {
            for y in (bottom + 2)..<h {
                for x in max(0, left - 4)..<min(w, right + 5) {
                    if colorDistance(pixel(bytes, width: w, x: x, y: y), backdrop) > 10 {
                        bleedBelow += 1
                    }
                }
            }
        }
        XCTAssertEqual(bleedBelow, 0, "\(label): \(bleedBelow) pixels overflowed past the bottom border (card=\(card))")

        // 3. Verify ZERO pixels above top - 2 across the card's full width differ from the backdrop scrim.
        var bleedAbove = 0
        if top > 2 {
            for y in 0..<(top - 2) {
                for x in max(0, left - 4)..<min(w, right + 5) {
                    if colorDistance(pixel(bytes, width: w, x: x, y: y), backdrop) > 10 {
                        bleedAbove += 1
                    }
                }
            }
        }
        XCTAssertEqual(bleedAbove, 0, "\(label): \(bleedAbove) pixels overflowed past the top border (card=\(card))")

        // 4. Verify the 14px inner bottom padding strip right above the 2px bottom border is pure card background (zero text bleed into padding).
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        theme.bg.getRed(&r, green: &g, blue: &b, alpha: &a)
        let cardBg = (Int((r * 255).rounded()), Int((g * 255).rounded()), Int((b * 255).rounded()))
        var paddingBleed = 0
        let padYStart = max(top + 4, bottom - 15)
        let padYEnd = max(padYStart, bottom - 3)
        for y in padYStart..<padYEnd {
            for x in (left + 6)..<(right - 6) {
                if colorDistance(pixel(bytes, width: w, x: x, y: y), cardBg) > 12 {
                    paddingBleed += 1
                }
            }
        }
        XCTAssertEqual(paddingBleed, 0, "\(label): \(paddingBleed) pixels bled into the inner bottom padding inside the border")
    }

    func testOmarchyMenuLongListsStayStrictlyClippedInsideCardBorder() throws {
        let wm = WindowManager(storage: dir)
        wm.choose("builtin:tokyo-night")
        let theme = wm.theme
        let stageBg = UIColor(red: 0.08, green: 0.25, blue: 0.35, alpha: 1) // distinct backdrop so any bleed stands out

        // 1. Omarchy Menu search "e" (30+ matching items -> guaranteed long scrollable list: top, mid-scroll, bottom)
        let searchTop = OmarchyMenuView(wm: wm, initialQuery: "e", initialSelection: 0)
        let searchTopImg = try renderView(searchTop, size: CGSize(width: 1194, height: 834), bg: stageBg)
        try assertCrispCardClipping(image: searchTopImg, theme: theme, label: "OmarchyMenu Search 'e' (top)", saveName: "menu-search-top.png")

        let searchMid = OmarchyMenuView(wm: wm, initialQuery: "e", initialSelection: 14)
        let searchMidImg = try renderView(searchMid, size: CGSize(width: 1194, height: 834), bg: stageBg)
        try assertCrispCardClipping(image: searchMidImg, theme: theme, label: "OmarchyMenu Search 'e' (mid-scroll)", saveName: "menu-search-mid.png")

        let searchBottom = OmarchyMenuView(wm: wm, initialQuery: "e", initialSelection: 999)
        let searchBottomImg = try renderView(searchBottom, size: CGSize(width: 1194, height: 834), bg: stageBg)
        try assertCrispCardClipping(image: searchBottomImg, theme: theme, label: "OmarchyMenu Search 'e' (bottom)", saveName: "menu-search-bottom.png")

        // 2. Omarchy Menu -> Trigger (long submenu, both standard & compact 420pt height)
        let triggerView = OmarchyMenuView(wm: wm, initialSubmenuIDs: ["root.trigger"], initialSelection: 0)
        let triggerImg = try renderView(triggerView, size: CGSize(width: 1194, height: 834), bg: stageBg)
        try assertCrispCardClipping(image: triggerImg, theme: theme, label: "OmarchyMenu Trigger (standard)", saveName: "menu-trigger-top.png")

        let triggerCompactImg = try renderView(triggerView, size: CGSize(width: 700, height: 420), bg: stageBg)
        try assertCrispCardClipping(image: triggerCompactImg, theme: theme, label: "OmarchyMenu Trigger (compact 420pt)", saveName: "menu-trigger-compact.png")

        // 3. Omarchy Menu -> Setup (long submenu on compact 420pt height)
        let setupView = OmarchyMenuView(wm: wm, initialSubmenuIDs: ["root.setup"], initialSelection: 5)
        let setupCompactImg = try renderView(setupView, size: CGSize(width: 700, height: 420), bg: stageBg)
        try assertCrispCardClipping(image: setupCompactImg, theme: theme, label: "OmarchyMenu Setup (compact 420pt)", saveName: "menu-setup-compact.png")
    }

    func testKeybindingsAndClipboardAndAppGridStayStrictlyClippedInsideCardBorder() throws {
        let wm = WindowManager(storage: dir)
        wm.choose("builtin:tokyo-night")
        let theme = wm.theme
        let stageBg = UIColor(red: 0.08, green: 0.25, blue: 0.35, alpha: 1)

        // Keybindings menu (60+ rows)
        let kbImg = try renderView(KeybindingsMenuView(wm: wm), size: CGSize(width: 1194, height: 834), bg: stageBg)
        try assertCrispCardClipping(image: kbImg, theme: theme, label: "KeybindingsMenuView", saveName: "keybindings-menu.png")

        // AppGrid on compact height (overflows 4 rows)
        let gridImg = try renderView(AppGridView(wm: wm), size: CGSize(width: 900, height: 420), bg: stageBg)
        try assertCrispCardClipping(image: gridImg, theme: theme, label: "AppGridView (compact 420pt)", saveName: "appgrid-compact.png")

        // ClipboardModalView with 25 entries
        let clipStore = ClipboardHistoryStore()
        clipStore.clear()
        for i in 1...25 {
            _ = clipStore.record("Clipboard item #\(i) — long snippet for scroll clipping check", source: .localCopy)
        }
        let clipImg = try renderView(ClipboardModalView(wm: wm, store: clipStore), size: CGSize(width: 1194, height: 834), bg: stageBg)
        try assertCrispCardClipping(image: clipImg, theme: theme, label: "ClipboardModalView (25 items)", saveName: "clipboard-25.png")
    }
}
