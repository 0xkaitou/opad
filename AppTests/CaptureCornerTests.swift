import XCTest
import UIKit
import SwiftUI
import Network
@testable import OPad


@MainActor
final class CaptureCornerTests: XCTestCase {
    private var dir: URL!

    override func setUp() async throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        AppPasteboard.board.items = []
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: dir)
        AppPasteboard.board.items = []
    }

    private func png(width: Int = 4, height: Int = 3) -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format).pngData { ctx in
            UIColor.red.setFill(); ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        }
    }

    private func wait(_ what: String, timeout: TimeInterval = 8, _ condition: () -> Bool) async {
        let end = Date().addingTimeInterval(timeout)
        while !condition() && Date() < end { try? await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertTrue(condition(), "timed out waiting for \(what)")
    }

    private func put(_ body: String, into wm: WindowManager) -> Int {
        let router = FileServerController.router(roots: [("Documents", dir)], token: "t") { [weak wm] in wm?.reloadConfigFromDisk() }
        let raw = "PUT /Documents/\(Config.fileName) HTTP/1.1\r\nAuthorization: Bearer t\r\nContent-Length: \(body.utf8.count)\r\n\r\n\(body)"
        guard case .request(let req, _) = HTTPRequest.parse(Data(raw.utf8)) else { XCTFail("parse"); return 0 }
        return router.handle(req).status
    }







    func testTheCardDismissesItselfButWaitsForAnActionInFlight() async {
        let preview = CapturePreviewController(lifetime: 0.2)
        preview.show(CapturedMedia(kind: .image, data: png(), width: 4, height: 3, name: "a.png"))
        XCTAssertNotNil(preview.thumbnail)
        await wait("auto-dismiss", timeout: 3) { preview.current == nil }

        preview.show(CapturedMedia(kind: .image, data: png(), name: "b.png"))
        preview.begin("Uploading…")
        try? await Task.sleep(nanoseconds: 500_000_000)
        XCTAssertNotNil(preview.current, "held while an upload runs")
        preview.finish()
        await wait("dismiss after the action", timeout: 3) { preview.current == nil }
    }

    func testTheNativeCaptureCardCopiesWithoutMovingFocus() throws {
        let wm = WindowManager(storage: dir)
        wm.open(.notes)
        let focus = wm.desk.current.focus
        let shot = png()
        wm.showCapture(CapturedMedia(kind: .image, data: shot, width: 4, height: 3, name: "capture.png"))
        XCTAssertEqual(wm.desk.current.focus, focus)
        XCTAssertNil(AppPasteboard.board.data(forPasteboardType: "public.png"), "an iPad capture only copies on Copy")
        wm.performCaptureAction(.copy)
        XCTAssertEqual(AppPasteboard.board.data(forPasteboardType: "public.png"), shot)
        XCTAssertEqual(wm.desk.current.focus, focus)
        XCTAssertNotNil(wm.capturePreview.current, "Copy keeps the card")
        wm.performCaptureAction(.close)
        XCTAssertNil(wm.capturePreview.current)
    }

    func testAnnotateOpensTheSketchWithTheCaptureUnderIt() throws {
        let wm = WindowManager(storage: dir)
        wm.showCapture(CapturedMedia(kind: .image, data: png(), width: 4, height: 3, name: "capture.png"))
        wm.performCaptureAction(.annotate)
        XCTAssertNil(wm.capturePreview.current)
        let tile = try XCTUnwrap(wm.currentTile)
        XCTAssertEqual(tile.kind, .pencil)
        XCTAssertNotNil(CaptureAnnotate.loadUnderlay(for: tile, in: wm.documents))
    }

    private func mount(_ wm: WindowManager) throws -> ShellWindow {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = ShellWindow(windowScene: scene)
        window.manager = wm
        window.rootViewController = DesktopHostingController(rootView: ShellView(wm: wm))
        window.makeKeyAndVisible()
        wm.sceneWindow = window
        RunLoop.main.run(until: Date().addingTimeInterval(1.0))
        return window
    }

    private func pixels(_ png: Data) throws -> [UInt8] {
        let image = try XCTUnwrap(UIImage(data: png)?.cgImage)
        var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let ctx = try XCTUnwrap(CGContext(data: &bytes, width: image.width, height: image.height, bitsPerComponent: 8,
                                          bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return bytes
    }

    func testASecondCaptureNeverHoldsTheFirstCardOrAToast() async throws {
        let wm = WindowManager(storage: dir)
        wm.desk = Desktop(config: Config(workspaces: [[]]))
        let window = try mount(wm)
        defer { window.isHidden = true; wm.sceneWindow = nil }
        // Wait until the screen is still: the wallpaper loads off main and fades in some time after the window appears.
        // (Awaits, not RunLoop spins: the wallpaper's main-actor task only resumes while this test is suspended.)
        var last = Data()
        let start = Date()
        // The loaded wallpaper makes a shot of several MB; the logo placeholder alone is well under one.
        while Date().timeIntervalSince(start) < 25 {
            wm.run("capture-workspace")
            let shot = try XCTUnwrap(wm.capturePreview.current).data
            wm.performCaptureAction(.close)
            if shot == last, shot.count > 1_000_000 { break }
            last = shot
            try await Task.sleep(for: .seconds(1.0))
        }
        wm.run("capture-workspace")
        let clean = try XCTUnwrap(wm.capturePreview.current)
        XCTAssertEqual(clean.data, last, "the screen settled")
        wm.notifications.post(title: "A toast over the picture", kind: .error)
        try await Task.sleep(for: .seconds(0.6))

        wm.run("capture-workspace")
        XCTAssertEqual(wm.hiddenForShot, [.card, .toasts], "the card and toast over the shot are hidden first")
        XCTAssertNil(wm.capturePreview.current)
        await wait("second capture") { wm.capturePreview.current != nil }
        let second = try XCTUnwrap(wm.capturePreview.current)
        XCTAssertNotEqual(second.id, clean.id)
        XCTAssertTrue(wm.hiddenForShot.isEmpty)
        XCTAssertFalse(wm.notifications.state.visible.isEmpty, "the toast is only hidden for the shot, not dismissed")
        // The same screen with nothing over it, right after (the wallpaper may have finished loading since `clean`).
        wm.performCaptureAction(.close)
        for toast in wm.notifications.state.visible { wm.notifications.dismiss(id: toast.id) }
        try await Task.sleep(for: .seconds(0.8))
        wm.run("capture-workspace")
        let bare = try XCTUnwrap(wm.capturePreview.current)
        XCTAssertNotEqual(bare.id, second.id)
        let a = try pixels(bare.data), b = try pixels(second.data)
        XCTAssertEqual(a.count, b.count)
        let image = try XCTUnwrap(UIImage(data: bare.data)?.cgImage)
        let (w, h) = (image.width, image.height)
        // Only the corners where the card (bottom right) and toasts (top right) sit; the empty-workspace logo in the
        // middle fades by itself.
        func differing(x: Range<Int>, y: Range<Int>) -> Int {
            var count = 0
            for row in y { for col in x {
                let i = (row * w + col) * 4
                if abs(Int(a[i]) - Int(b[i])) > 8 || abs(Int(a[i + 1]) - Int(b[i + 1])) > 8 || abs(Int(a[i + 2]) - Int(b[i + 2])) > 8 { count += 1 }
            } }
            return count
        }
        XCTAssertEqual(differing(x: (w * 68 / 100)..<w, y: (h * 70 / 100)..<(h * 94 / 100)), 0, "the first card is baked into the second capture")
        XCTAssertEqual(differing(x: (w * 55 / 100)..<w, y: 0..<(h * 25 / 100)), 0, "a toast is baked into the capture")
    }

    func testTheCardKeepsItsSizeWhenAnActionGoesBusyAndShowsTheWholeSize() throws {
        let wm = WindowManager(storage: dir)
        wm.showCapture(CapturedMedia(kind: .image, data: png(), width: 2732, height: 2048, name: "capture.png"))
        let host = UIHostingController(rootView: CapturePreviewCard(wm: wm, preview: wm.capturePreview, theme: Theme.current("builtin:tokyo-night")))
        let idle = host.sizeThatFits(in: CGSize(width: 1000, height: 1000))
        wm.capturePreview.begin("Adding to board…")
        let busy = host.sizeThatFits(in: CGSize(width: 1000, height: 1000))
        XCTAssertEqual(idle, busy, "no jump when an action starts")
        let detail = try XCTUnwrap(wm.capturePreview.current?.detail)
        let label = UIHostingController(rootView: Text(detail).font(StockAppearance.font(size: 12, weight: .regular)).fixedSize())
        // The meta line: card 264 - padding 16 - two 8 pt gaps - ✕ - the shortest file name; scaled down no more than 0.7.
        XCTAssertLessThanOrEqual(label.sizeThatFits(in: CGSize(width: 1000, height: 100)).width * 0.7, 200, "\(detail) fits")
        wm.capturePreview.finish()
    }

    // MARK: Unified card (preview, modes, recording)

    func testTheCardHasOneShapeAtATime() {
        let wm = WindowManager(storage: dir)
        XCTAssertEqual(wm.capturePreview.shape, .hidden)
        wm.hostRecording = true
        XCTAssertEqual(wm.capturePreview.shape, .recording, "a running recording is the pill")
        XCTAssertNotNil(wm.capturePreview.recordingSince)
        wm.showCapture(CapturedMedia(kind: .image, data: png(), width: 4, height: 3, name: "capture.png"))
        XCTAssertEqual(wm.capturePreview.shape, .preview, "a capture's preview shows over the pill")
        wm.run("capture-modes")
        XCTAssertEqual(wm.capturePreview.shape, .modes)
        wm.captureModeKey(.escape)
        XCTAssertEqual(wm.capturePreview.shape, .preview, "Esc puts the preview back")
        wm.performCaptureAction(.close)
        XCTAssertEqual(wm.capturePreview.shape, .recording)
        wm.hostRecording = false
        XCTAssertEqual(wm.capturePreview.shape, .hidden)
        XCTAssertNil(wm.capturePreview.recordingSince)
    }

    func testTheModeListListsHostModesOnlyWithAHostCommand() {
        let wm = WindowManager(storage: dir)
        wm.run("capture-modes")
        XCTAssertEqual(wm.capturePreview.picker?.modes, [.window, .full, .long, .screenRecord])
        wm.captureModeKey(.down)
        XCTAssertEqual(wm.capturePreview.picker?.current, .full)
        wm.captureModeKey(.letter("R"))
        XCTAssertNotNil(wm.capturePreview.picker, "R does nothing without a host")
        wm.captureModeKey(.escape)
    }

    func testPickingAModeFromTheListCapturesWithoutTheList() async throws {
        let wm = WindowManager(storage: dir)
        wm.desk = Desktop(config: Config(workspaces: [[]]))
        let window = try mount(wm)
        defer { window.isHidden = true; wm.sceneWindow = nil }
        wm.run("capture-modes")
        wm.captureModeKey(.letter("F"))
        XCTAssertNil(wm.capturePreview.picker, "the list closes for the shot")
        XCTAssertTrue(wm.hiddenForShot.contains(.card), "and is hidden before the picture is taken")
        await wait("the capture") { wm.capturePreview.current != nil }
        XCTAssertEqual(wm.capturePreview.shape, .preview)
    }

    func testATapOfTheCaptureKeyCapturesAndAHoldOpensTheList() async throws {
        let wm = WindowManager(storage: dir)
        wm.desk = Desktop(config: Config(workspaces: [[]]))
        let window = try mount(wm)
        defer { window.isHidden = true; wm.sceneWindow = nil }
        window.startCaptureHold(.keyboardC, manager: wm)
        window.endCaptureHold(.keyboardC, cancelled: false)
        XCTAssertNil(wm.capturePreview.picker)
        await wait("a tap's capture") { wm.capturePreview.current != nil }
        wm.performCaptureAction(.close)

        window.startCaptureHold(.keyboardC, manager: wm)
        try await Task.sleep(for: .seconds(ShellWindow.CaptureHold.threshold + 0.2))
        XCTAssertNotNil(wm.capturePreview.picker, "held past the threshold: the list")
        window.endCaptureHold(.keyboardC, cancelled: false)
        try await Task.sleep(for: .seconds(0.3))
        XCTAssertNotNil(wm.capturePreview.picker, "letting go after the list opened takes no picture")
        XCTAssertNil(wm.capturePreview.current)
        // The list's keys, as the window maps them.
        XCTAssertEqual(ShellWindow.captureModeKey(.keyboardW), .letter("W"))
        XCTAssertEqual(ShellWindow.captureModeKey(.keyboardEscape), .escape)
        XCTAssertEqual(ShellWindow.captureModeKey(.keyboardReturnOrEnter), .enter)
        XCTAssertEqual(ShellWindow.captureModeKey(.keyboardDownArrow), .down)
        XCTAssertEqual(ShellWindow.captureModeKey(.keyboardQ), .other)

        // A cancelled press (focus left mid-press) neither captures nor opens the list.
        wm.captureModeKey(.escape)
        window.startCaptureHold(.keyboardC, manager: wm)
        window.endCaptureHold(.keyboardC, cancelled: true)
        try await Task.sleep(for: .seconds(ShellWindow.CaptureHold.threshold + 0.2))
        XCTAssertNil(wm.capturePreview.picker)
        XCTAssertNil(wm.capturePreview.current)
    }

    func testTheConfiguredActionsPickAndOrderTheMiddleRow() {
        let wm = WindowManager(storage: dir)
        let media = CapturedMedia(kind: .image, data: png(), width: 4, height: 3, name: "capture.png")
        wm.config.capture = CaptureConfig(actions: ["copy", "board", "annotate", "copy"])
        XCTAssertEqual(wm.captureActions(for: media), [.copy, .annotate, .close], "board is not set up, so it is skipped")
        wm.config.capture = CaptureConfig(actions: ["nonsense"])
        XCTAssertEqual(wm.captureActions(for: media), [.annotate, .copy, .terminal, .close], "nothing usable: the built-in row")
    }

    func testAUserSkinFromDocumentsColorsTheCardAndBadValuesKeepTheDefault() throws {
        let wm = WindowManager(storage: dir)
        try Data(##"{"background":"#102030","borderWidth":40,"cornerRadius":8,"accent":"nope"}"##.utf8)
            .write(to: wm.documents.appendingPathComponent(CaptureSkin.fileName))
        wm.showCapture(CapturedMedia(kind: .image, data: png(), width: 4, height: 3, name: "capture.png"))
        let skin = try XCTUnwrap(wm.capturePreview.skin)
        XCTAssertEqual(skin.background, "#102030")
        XCTAssertEqual(skin.width, 6, "border clamped")
        XCTAssertEqual(skin.radius, 8)
        XCTAssertNil(CaptureSkin.rgba(skin.accent), "a bad color keeps the theme's")
        try FileManager.default.removeItem(at: wm.documents.appendingPathComponent(CaptureSkin.fileName))
        wm.showCapture(CapturedMedia(kind: .image, data: png(), width: 4, height: 3, name: "capture.png"))
        XCTAssertNil(wm.capturePreview.skin, "no file: the Omarchy default")
    }

    func testOptionShiftAAnnotatesTheCardOrAFreshCapture() async throws {
        let wm = WindowManager(storage: dir)
        wm.showCapture(CapturedMedia(kind: .image, data: png(), width: 4, height: 3, name: "capture.png"))
        wm.run("capture-pencil", hardware: true)
        XCTAssertNil(wm.capturePreview.current)
        XCTAssertEqual(wm.currentTile?.kind, .pencil, "the card's capture opens in Pencil from the keyboard")

        let fresh = WindowManager(storage: dir)
        fresh.desk = Desktop(config: Config(workspaces: [[]]))
        let window = try mount(fresh)
        defer { window.isHidden = true; fresh.sceneWindow = nil }
        fresh.run("capture-pencil", hardware: true)
        await wait("pencil") { fresh.currentTile?.kind == .pencil }
        let tile = try XCTUnwrap(fresh.currentTile)
        XCTAssertNotNil(CaptureAnnotate.loadUnderlay(for: tile, in: fresh.documents), "a fresh capture under the sketch")
    }


}
