import SwiftUI
import UIKit
import XCTest
@testable import OPad

/// A PNG PUT into Documents/icons/ through the file server's own router reaches a real WindowManager at once: the
/// configured app's menu row, AppGrid cell and running dock icon draw it through the same ink-crop and 84% fit as the
/// bundled icons, and a replaced file is redrawn without a restart.
@MainActor final class UserAppIconsIntegrationTests: XCTestCase {
    private var dir: URL!
    override func setUp() {
        super.setUp()
        dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        UserIconPicture.loadsInline = true  // ImageRenderer draws one pass; the app loads user PNGs off the main thread
    }
    override func tearDown() {
        try? FileManager.default.removeItem(at: dir)
        AppIconResolver.user = UserAppIcons()
        AppIconImages.forgetAll()
        UserIconPicture.loadsInline = false
        super.tearDown()
    }

    /// A 300×300 PNG with a `w`×`h` opaque block off-centre: a wide transparent margin the ink crop must remove.
    private func png(_ w: CGFloat, _ h: CGFloat) -> Data {
        let format = UIGraphicsImageRendererFormat(); format.scale = 1; format.opaque = false
        return UIGraphicsImageRenderer(size: CGSize(width: 300, height: 300), format: format).pngData { ctx in
            UIColor.systemRed.setFill(); ctx.fill(CGRect(x: 20, y: 150, width: w, height: h))
        }
    }

    private func put(_ body: Data, _ path: String, into wm: WindowManager) -> Int {
        let router = FileServerController.router(roots: [("Documents", dir)], token: "t",
                                                 iconPut: { [weak wm] in wm?.refreshUserIcons(reread: true) },
                                                 configPut: { [weak wm] in wm?.reloadConfigFromDisk() })
        var raw = Data("PUT \(path) HTTP/1.1\r\nAuthorization: Bearer t\r\nContent-Length: \(body.count)\r\n\r\n".utf8)
        raw.append(body)
        guard case .request(let req, _) = HTTPRequest.parse(raw) else { XCTFail("parse"); return 0 }
        return router.handle(req).status
    }
    private func drain() async { for _ in 0..<5 { await Task.yield() }; try? await Task.sleep(nanoseconds: 50_000_000) }

    /// Ink bounding box (points) of `view` drawn centred in a 2×`size` canvas.
    private func ink<V: View>(_ view: V, size: CGFloat) -> CGRect? {
        let renderer = ImageRenderer(content: ZStack { view.frame(width: size, height: size) }.frame(width: size * 2, height: size * 2))
        renderer.scale = 2
        guard let cg = renderer.cgImage else { return nil }
        let w = cg.width, h = cg.height
        var px = [UInt8](repeating: 0, count: w * h * 4)
        let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        var minX = w, minY = h, maxX = -1, maxY = -1
        for y in 0..<h { for x in 0..<w where px[(y * w + x) * 4 + 3] > 8 {
            minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
        } }
        guard maxX >= 0 else { return nil }
        return CGRect(x: CGFloat(minX) / 2, y: CGFloat(minY) / 2, width: CGFloat(maxX - minX + 1) / 2, height: CGFloat(maxY - minY + 1) / 2)
    }

    private func shell() -> WindowManager {
        let wm = WindowManager(storage: dir)
        wm.config.webApps = [WebPreset(name: "My Board", url: "https://example.test:5443/boards"),
                             WebPreset(name: "Root", url: "https://example.test:5443/")]
        return wm
    }
    private let row = OmarchyMenuItem(id: "apps.web.my board", icon: "󰖟", label: "My Board")

    func testADroppedIconIsUsedAtOnceAndFittedLikeABundledOne() async throws {
        let wm = shell()
        XCTAssertEqual(AppIconResolver.icon(for: row), .monogram("M"), "no file yet")
        XCTAssertEqual(put(png(200, 100), "/Documents/icons/my-board.png", into: wm), 201, "the icons folder is made on demand")
        await drain()
        let icon = try XCTUnwrap(AppIconResolver.icon(for: row))
        guard case .file(let path, let revision) = icon else { return XCTFail("\(icon)") }
        XCTAssertEqual(path, dir.appendingPathComponent("icons/my-board.png").path)
        XCTAssertEqual(revision, 1)
        XCTAssertEqual(wm.userIconRevision, 1)

        for size: CGFloat in [22, 56] {
            let box = try XCTUnwrap(ink(AppIconView(icon: icon, size: size), size: size))
            XCTAssertEqual(box.width, AppIconView.imageInk(size), accuracy: 1, "the margin is cropped: the ink is 84% wide")
            XCTAssertEqual(box.height, AppIconView.imageInk(size) / 2, accuracy: 1, "aspect kept")
            XCTAssertEqual(box.midX, size, accuracy: 0.75); XCTAssertEqual(box.midY, size, accuracy: 0.75)
        }
        // The running dock icon: matched by the most specific configured URL, its ink the badge's 32 pt.
        let running = try XCTUnwrap(AppIconResolver.running(webURL: "https://example.test:5443/boards/7"))
        XCTAssertEqual(running, icon)
        let dock = try XCTUnwrap(ink(DockAppImage(icon: running), size: DockModel.iconSize))
        XCTAssertEqual(dock.width, DockGlyph.badge, accuracy: 1)
        XCTAssertEqual(dock.midX, DockModel.iconSize, accuracy: 0.75)
        XCTAssertEqual(AppIconResolver.running(webURL: "https://example.test:5443/other"), .monogram("R"),
                       "Root has no file and no shell icon: its initial, never the Browser glyph (Product Law 3)")
    }

    func testAReplacedIconIsRedrawnWithoutARestart() async throws {
        let wm = shell()
        _ = put(png(200, 100), "/Documents/icons/my-board.png", into: wm)
        await drain()
        let first = try XCTUnwrap(AppIconResolver.icon(for: row))
        let wide = try XCTUnwrap(ink(AppIconView(icon: first, size: 56), size: 56))
        XCTAssertEqual(put(png(100, 100), "/Documents/icons/my-board.png", into: wm), 204)
        await drain()
        let second = try XCTUnwrap(AppIconResolver.icon(for: row))
        XCTAssertNotEqual(first, second, "a new revision, so views holding the old icon redraw")
        let square = try XCTUnwrap(ink(AppIconView(icon: second, size: 56), size: 56))
        XCTAssertLessThan(wide.height, square.height - 10, "the new file, not a cached copy of the old one")
        XCTAssertEqual(square.height, AppIconView.imageInk(56), accuracy: 1)
    }

    func testExplicitIconFieldAndAnUnreadableFile() async throws {
        let wm = shell()
        wm.config.webApps?[0].icon = "boards.png"
        _ = put(png(100, 100), "/Documents/icons/boards.png", into: wm)
        _ = put(Data("not a png".utf8), "/Documents/icons/root.png", into: wm)
        await drain()
        guard case .file(let path, _)? = AppIconResolver.icon(for: row) else { return XCTFail() }
        XCTAssertTrue(path.hasSuffix("/icons/boards.png"))
        // A file that is not an image draws the app's initial, never nothing.
        let root = try XCTUnwrap(AppIconResolver.icon(for: OmarchyMenuItem(id: "apps.web.root", icon: "󰖟", label: "Root")))
        XCTAssertNotNil(ink(AppIconView(icon: root, size: 56).foregroundStyle(.black), size: 56))
    }
}
