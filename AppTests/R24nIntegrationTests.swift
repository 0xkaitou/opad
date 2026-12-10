import AVFoundation
import SwiftUI
import WebKit
import XCTest
@testable import OPad

/// R24n, through the real shell: the agent's front shot shows the screen (it was all black) with private tiles
/// blacked out, a private pop-out pinned from another workspace is masked, a failed capture start gives the pages
/// back, a capturing page is not reloaded at the breakpoint, and the lock hides the tile views from accessibility.
@MainActor final class R24nIntegrationTests: XCTestCase {
    private var dir: URL!
    override func setUp() {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    override func tearDown() {
        try? FileManager.default.removeItem(at: dir)
        TileWebView.capturing = { $0.microphoneCaptureState != .none || $0.cameraCaptureState != .none }
        WebMicTracker.shared.reset()
    }

    private func spin(_ seconds: TimeInterval) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }

    private func mount(_ wm: WindowManager) throws -> ShellWindow {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = ShellWindow(windowScene: scene)
        window.manager = wm
        window.rootViewController = DesktopHostingController(rootView: ShellView(wm: wm))
        window.makeKeyAndVisible()
        wm.sceneWindow = window
        spin(1.0)
        return window
    }

    /// RGBA of the image, scaled to `size` points (one pixel per point).
    private func pixels(_ image: UIImage, size: CGSize) -> (Int, Int, [UInt8]) {
        let w = Int(size.width), h = Int(size.height)
        var px = [UInt8](repeating: 0, count: w * h * 4)
        let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.translateBy(x: 0, y: CGFloat(h)); ctx.scaleBy(x: 1, y: -1)
        UIGraphicsPushContext(ctx); image.draw(in: CGRect(x: 0, y: 0, width: w, height: h)); UIGraphicsPopContext()
        return (w, h, px)
    }

    private func brightness(_ px: [UInt8], _ w: Int, in rect: CGRect) -> Double {
        var sum = 0.0, n = 0.0
        for y in Int(rect.minY)..<Int(rect.maxY) { for x in Int(rect.minX)..<Int(rect.maxX) {
            let i = (y * w + x) * 4
            sum += Double(px[i]) + Double(px[i + 1]) + Double(px[i + 2]); n += 3
        } }
        return n > 0 ? sum / n : 0
    }

    /// alp2: the flatten, masks and encode are the front shot's off-main half; they run on a background thread.
    func testFrontShotFlattenRunsOffTheMainThread() async throws {
        let drawn = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 30)).image { ctx in
            UIColor.white.setFill(); ctx.fill(CGRect(x: 0, y: 0, width: 40, height: 30))
        }
        let (shot, onMain) = await Task.detached {
            (ShellSight.flatten(drawn, bounds: CGRect(x: 0, y: 0, width: 40, height: 30), scale: 1,
                                         masks: [CGRect(x: 0, y: 0, width: 20, height: 30)], format: .png), Thread.isMainThread)
        }.value
        XCTAssertFalse(onMain)
        let image = try XCTUnwrap(UIImage(data: try XCTUnwrap(shot).data))
        XCTAssertEqual(image.size, CGSize(width: 40, height: 30))
    }

    // MARK: P0-2: the front shot is the screen

    func testFrontShotShowsTheScreenAndBlacksOutAPrivateTile() async throws {
        let wm = WindowManager(storage: dir)
        wm.desk.current = Workspace()
        _ = try XCTUnwrap(wm.open(.terminal))
        _ = try XCTUnwrap(wm.open(.notes))
        let window = try mount(wm)
        for format in ["png", "jpeg"] {
            let request = try XCTUnwrap(SightScreenRequest.parse(["op": "screen", "format": format]))
            let made = await ShellSight.frontShot(wm: wm, request: request)
            let shot = try XCTUnwrap(made)
            let (w, _, px) = pixels(try XCTUnwrap(UIImage(data: shot.data)), size: window.bounds.size)
            XCTAssertGreaterThan(brightness(px, w, in: window.bounds), 10, "\(format): the shell is drawn, not black")
        }
        wm.run("tile-private")
        spin(0.3)
        let masks = ShellSight.privateRects(wm: wm, index: wm.desk.active, in: window)
        XCTAssertFalse(masks.isEmpty)
        let plain = try XCTUnwrap(SightScreenRequest.parse(["op": "screen"]))
        let made = await ShellSight.frontShot(wm: wm, request: plain)
        let shot = try XCTUnwrap(made)
        let (w, _, px) = pixels(try XCTUnwrap(UIImage(data: shot.data)), size: window.bounds.size)
        let inside = masks[0].intersection(window.bounds).insetBy(dx: 40, dy: 60)
        XCTAssertLessThan(brightness(px, w, in: inside), 1, "the private tile is black")
        XCTAssertGreaterThan(brightness(px, w, in: window.bounds), 10, "the rest still shows")
        window.isHidden = true
    }

    // MARK: Batch B P0-3: the front shot's main-thread draw leaves out UIKit's keyboard windows

    func testFrontDrawSkipsSystemWindowsAndReportsItsCost() throws {
        XCTAssertTrue(SightWindowFilter.isSystem(className: "UIRemoteKeyboardWindow"))
        XCTAssertTrue(SightWindowFilter.isSystem(className: "UITextEffectsWindow"))
        XCTAssertFalse(SightWindowFilter.isSystem(className: "OPad.ShellWindow"))
        let wm = WindowManager(storage: dir)
        wm.desk.current = Workspace()
        _ = try XCTUnwrap(wm.open(.terminal))
        _ = try XCTUnwrap(wm.open(.notes))
        let window = try mount(wm)
        // Bring UIKit's text windows up the way typing does.
        let field = UITextField(frame: CGRect(x: 0, y: 0, width: 10, height: 10))
        window.addSubview(field)
        _ = field.becomeFirstResponder()
        spin(0.5)
        func median(_ system: Bool) -> Double {
            var ms: [Double] = []
            for _ in 0..<7 {
                let start = CACurrentMediaTime()
                _ = ShellSight.frontDraw(wm: wm, relativeScale: 1, systemWindows: system)
                ms.append((CACurrentMediaTime() - start) * 1000)
            }
            return ms.sorted()[ms.count / 2]
        }
        _ = median(true)   // warm up
        let full = median(true), trimmed = median(false)
        let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
            .filter { !$0.isHidden && $0.alpha > 0 }.map { NSStringFromClass(type(of: $0)) }
        print(String(format: "FRONTDRAW all-windows %.1f ms, shell-only %.1f ms, windows %@", full, trimmed, windows.joined(separator: ",")))
        XCTAssertLessThanOrEqual(trimmed, full * 1.25 + 2, "leaving windows out never costs more")
        XCTAssertNotNil(ShellSight.frontDraw(wm: wm, relativeScale: 1), "the shell is still drawn")
        field.resignFirstResponder(); field.removeFromSuperview()
        window.isHidden = true
    }

    // MARK: P1-4: a private pinned pop-out from another workspace

    func testAPrivatePopoutPinnedFromAnotherWorkspaceIsMasked() throws {
        let wm = WindowManager(storage: dir)
        wm.desk.active = 1
        wm.desk.current = Workspace()
        let id = try XCTUnwrap(wm.open(.web))
        XCTAssertTrue(wm.desk.current.popOut(id, pin: true, in: wm.area))
        wm.run("tile-private")
        XCTAssertTrue(wm.desk.current.root?.tiles.first { $0.id == id }?.isPrivate == true)
        wm.desk.active = 3
        let placement = try XCTUnwrap(PopoutLayer.placements(spaces: wm.desk.spaces, active: 3, area: wm.area).first { $0.tile.id == id })
        let origin = ShellSight.areaOrigin(wm)
        let rects = ShellSight.privateRects(wm: wm, index: 3, in: nil)
        XCTAssertTrue(rects.contains { $0.contains(placement.frame.offsetBy(dx: origin.x, dy: origin.y)) }, "the foreign pop-out is masked")
        XCTAssertTrue(ShellSight.privateRects(wm: wm, index: 1, in: nil).count >= 1)
    }

    // MARK: P1-8: a failed capture start gives the pages back

    func testAFailedCaptureStartReleasesTheMicHold() throws {
        let tracker = WebMicTracker.shared
        tracker.reset()
        var asked: [WebMicState] = []
        tracker.setState = { _, state in asked.append(state) }
        tracker.readState = { _ in .active }
        let page = WKWebView(frame: .zero)
        tracker.register(page, tile: UUID())
        let apply = DictationAudioSession.apply, deactivate = DictationAudioSession.deactivate
        DictationAudioSession.apply = { _ in }
        DictationAudioSession.deactivate = {}
        defer { DictationAudioSession.apply = apply; DictationAudioSession.deactivate = deactivate; tracker.setState = { v, s in
            v.setMicrophoneCaptureState(s == .muted ? .muted : .active, completionHandler: nil) }; tracker.readState = { WebMicTracker.state(of: $0.microphoneCaptureState) } }
        let capture = DictationAudioCapture()
        var heldDuringRead: Bool?
        capture.inputFormat = { _ in heldDuringRead = tracker.dictationHolds; return AVAudioFormat() } // no channels: the input is gone
        XCTAssertThrowsError(try capture.start())
        XCTAssertFalse(capture.holdsMicrophone)
        XCTAssertFalse(tracker.dictationHolds, "the holder is gone")
        // R24o (alp2): the mute comes after the format read, so a read that stalls or fails never mutes the call.
        XCTAssertEqual(heldDuringRead, false, "no page muted while the input format is read")
        XCTAssertEqual(asked, [], "the page was never muted")
    }

    // MARK: P1-9: a capturing page is not reloaded at 768 pt

    private func reloadsAcrossTheBreakpoint(capturing: Bool) throws -> Bool {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        let web = TileWebView(frame: CGRect(x: 0, y: 0, width: 1000, height: 700), configuration: WKWebViewConfiguration())
        window.addSubview(web)
        web.loadHTMLString("<html><body><p>call</p></body></html>", baseURL: URL(string: "https://example.invalid/"))
        let loaded = Date().addingTimeInterval(5)
        while web.isLoading || web.url == nil, Date() < loaded { spin(0.05) }
        spin(0.3)
        web.layoutMode = WebLayoutPolicy.mode(forWidth: 1000, host: web.url?.host)
        var reloads = 0
        web.onLoadIssued = { reloads += 1 }
        TileWebView.capturing = { _ in capturing }
        web.frame.size.width = 600
        web.setNeedsLayout(); web.layoutIfNeeded()
        let end = Date().addingTimeInterval(2.5)
        while reloads == 0, Date() < end { spin(0.05) }
        return reloads > 0
    }

    func testACapturingPageSkipsTheBreakpointReload() throws {
        XCTAssertTrue(try reloadsAcrossTheBreakpoint(capturing: false), "control: a clean page reloads across 768 pt")
        XCTAssertFalse(try reloadsAcrossTheBreakpoint(capturing: true), "a page on a call is left alone")
    }

    // MARK: P1-10: the lock hides the desktop from accessibility

    /// SwiftUI's `.accessibilityHidden` is not visible from a test; the UIKit tile views, which hold the page text, are.
    func testTheLockHidesTheTileViewsFromAccessibility() throws {
        let wm = WindowManager(storage: dir)
        wm.desk.current = Workspace()
        let web = try XCTUnwrap(wm.open(.web))
        let term = try XCTUnwrap(wm.open(.terminal))
        _ = try mount(wm)
        let views = [web, term].compactMap { ShellSight.tileView(wm: wm, $0) }
        XCTAssertNotNil(ShellSight.tileView(wm: wm, web), "the page has a view")
        XCTAssertTrue(views.allSatisfy { !$0.accessibilityElementsHidden }, "readable while unlocked")
        wm.lock.lock()
        spin(0.3)
        XCTAssertTrue(views.allSatisfy { $0.accessibilityElementsHidden }, "hidden under the lock")
        wm.lock.hideTiles(false)
        XCTAssertTrue(views.allSatisfy { !$0.accessibilityElementsHidden }, "given back on unlock")
        wm.sceneWindow?.isHidden = true
    }

    /// alp2: a tile opened while the lock is up (Control openURL) is hidden too, not only those there at lock.
    func testATileOpenedUnderTheLockIsHiddenFromAccessibility() throws {
        let wm = WindowManager(storage: dir)
        wm.desk.current = Workspace()
        _ = try XCTUnwrap(wm.open(.terminal))
        _ = try mount(wm)
        wm.lock.lock()
        spin(0.3)
        let web = try XCTUnwrap(wm.open(.web))
        spin(0.8)
        let view = try XCTUnwrap(ShellSight.tileView(wm: wm, web), "the new page has a view")
        XCTAssertTrue(view.accessibilityElementsHidden, "hidden: it opened under the lock")
        wm.lock.hideTiles(false)
        XCTAssertFalse(view.accessibilityElementsHidden)
        wm.sceneWindow?.isHidden = true
    }
}
