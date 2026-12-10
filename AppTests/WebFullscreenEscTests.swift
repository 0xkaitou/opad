import AVFoundation
import UIKit
import WebKit
import XCTest
@testable import OPad

/// Esc closes a page's fullscreen video. WebKit shows a `<video>`'s fullscreen (`webkitEnterFullscreen`) in AVKit's player in a
/// window of its own, which never handed Esc to the shell and ignored it itself; `ShellApplication.sendEvent` now takes the key
/// (`WebFullscreenExit.takes`). These drive WebKit's real player, for a video in the page and one in a sandboxed frame (opaque
/// origin, no allow-same-origin: no script of the page can reach it).
@MainActor final class WebFullscreenEscTests: XCTestCase {
    private final class Events: NSObject, WKScriptMessageHandler {
        var names: [String] = []
        var frame: WKFrameInfo?
        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            let name = message.body as? String ?? ""
            names.append(name)
            if name == "frame-ready" { frame = message.frameInfo }
        }
        func count(_ name: String) -> Int { names.filter { $0 == name }.count }
    }

    private func until(_ what: String, timeout: TimeInterval = 8, _ condition: () -> Bool) async {
        let end = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > end { XCTFail("timed out waiting for \(what)"); return }
            try? await Task.sleep(for: .milliseconds(25))
        }
    }

    private var pressCount = 0
    /// One Esc press as `ShellApplication.sendEvent` hands it over: key-down, then key-up. Returns whether each was taken.
    private func pressEsc(flags: UIKeyModifierFlags = []) -> (down: Bool, up: Bool) {
        pressCount += 1
        let token = NSObject()
        let id = ObjectIdentifier(token)
        let down = WebFullscreenExit.shared.takes(key: .keyboardEscape, flags: flags, phase: .began, press: id)
        let up = WebFullscreenExit.shared.takes(key: .keyboardEscape, flags: flags, phase: .ended, press: id)
        withExtendedLifetime(token) {}
        return (down, up)
    }

    /// A one-second 64x64 H.264 clip, base64 for a blob: URL (a sandboxed frame can't load the app's files).
    private static func clip() throws -> String {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("esc-clip-" + UUID().uuidString + ".mp4")
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 64, AVVideoHeightKey: 64])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: 64,
            kCVPixelBufferHeightKey as String: 64])
        writer.add(input)
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)
        for frame in 0..<30 {
            while !input.isReadyForMoreMediaData { Thread.sleep(forTimeInterval: 0.005) }
            var buffer: CVPixelBuffer?
            CVPixelBufferCreate(nil, 64, 64, kCVPixelFormatType_32BGRA, nil, &buffer)
            guard let buffer else { continue }
            adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 30))
        }
        input.markAsFinished()
        let done = DispatchSemaphore(value: 0)
        writer.finishWriting { done.signal() }
        done.wait()
        return try Data(contentsOf: url).base64EncodedString()
    }

    private static func videoScript(id: String, prefix: String, clip: String) -> String {
        """
        const b = atob('\(clip)'); const a = new Uint8Array(b.length); for (let i = 0; i < b.length; i++) a[i] = b.charCodeAt(i);
        const v = document.getElementById('\(id)'); v.src = URL.createObjectURL(new Blob([a], { type: 'video/mp4' }));
        const post = (n) => window.webkit.messageHandlers.escEvents.postMessage(n);
        v.addEventListener('webkitbeginfullscreen', () => post('\(prefix)began'));
        v.addEventListener('webkitendfullscreen', () => post('\(prefix)ended'));
        v.addEventListener('loadeddata', () => post('\(prefix)ready'));
        """
    }

    private func mount() async throws -> (ShellWindow, TileWebView, Events) {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("fs-esc-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let hostShells = scene.windows.compactMap { $0 as? ShellWindow }.filter { !$0.isHidden }
        let hostKey = scene.windows.first(where: \.isKeyWindow)
        hostShells.forEach { $0.isHidden = true }
        let wm = WindowManager(storage: dir)
        let shell = ShellWindow(windowScene: scene)
        shell.manager = wm
        shell.rootViewController = UIViewController()
        shell.makeKeyAndVisible()
        wm.sceneWindow = shell
        ShellKeyRestore.shared.start()

        let events = Events()
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.preferences.isElementFullscreenEnabled = true
        config.userContentController.add(events, contentWorld: .page, name: "escEvents")
        let web = TileWebView(frame: CGRect(x: 0, y: 0, width: 600, height: 500), configuration: config)
        shell.rootViewController?.view.addSubview(web)
        WebFullscreenExit.shared.register(web)
        addTeardownBlock { @MainActor in
            web.closeAllMediaPresentations(completionHandler: nil)
            RunLoop.main.run(until: Date().addingTimeInterval(0.8))
            web.removeFromSuperview()
            shell.isHidden = true
            hostShells.forEach { $0.isHidden = false }
            hostKey?.makeKey()
            RunLoop.main.run(until: Date().addingTimeInterval(0.9))
        }

        let clip = try Self.clip()
        let frame = """
        <!doctype html><body><video id=fv playsinline muted preload=auto style='width:120px;height:90px'></video>
        <script>\(Self.videoScript(id: "fv", prefix: "frame-", clip: clip))</script></body>
        """
        let escapedFrame = frame.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "\"", with: "&quot;")
        let page = """
        <!doctype html><html><head><meta name=viewport content='width=device-width'></head><body>
        <video id=v playsinline muted preload=auto style='width:160px;height:120px'></video>
        <iframe sandbox="allow-scripts" srcdoc="\(escapedFrame)" style='width:320px;height:200px'></iframe>
        <script>\(Self.videoScript(id: "v", prefix: "", clip: clip))</script></body></html>
        """
        web.loadHTMLString(page, baseURL: URL(string: "https://video.example.com/"))
        await until("both videos loaded", timeout: 15) { events.count("ready") > 0 && events.count("frame-ready") > 0 }
        await until("the shell is key") { shell.isKeyWindow }
        return (shell, web, events)
    }

    func testEscClosesAFullscreenVideoInThePageAndHandsTheKeysBack() async throws {
        let (shell, web, events) = try await mount()
        XCTAssertFalse(WebFullscreenExit.shared.playerShowing)
        XCTAssertEqual(pressEsc().down, false, "Esc with nothing fullscreen goes on to the page")

        _ = try? await web.callAsyncJavaScript("document.getElementById('v').webkitEnterFullscreen()", contentWorld: .page)
        await until("the video went fullscreen") { events.count("began") == 1 && WebFullscreenExit.shared.playerShowing }
        guard events.count("began") == 1 else { throw XCTSkip("AVKit's fullscreen player did not open in this simulator") }
        XCTAssertEqual(web.fullscreenState, .notInFullscreen, "a <video>'s own fullscreen is not element fullscreen")
        try? await Task.sleep(for: .milliseconds(600))
        XCTAssertFalse(pressEsc(flags: .shift).down, "Shift+Esc is left alone")

        let esc = pressEsc()
        XCTAssertTrue(esc.down, "Esc in the player is taken")
        XCTAssertTrue(esc.up, "and so is its key-up")
        await until("Esc closed the player") { events.count("ended") == 1 && !WebFullscreenExit.shared.playerShowing }
        await until("the shell holds the keys again") { shell.isKeyWindow }
        XCTAssertTrue(shell.isKeyWindow, "Return reaches the page again")
    }

    func testEscClosesAFullscreenVideoInASandboxedFrameAndItCanGoFullscreenAgain() async throws {
        let (shell, web, events) = try await mount()
        let frame = try XCTUnwrap(events.frame)
        XCTAssertFalse(frame.isMainFrame)
        XCTAssertTrue(frame.securityOrigin.host.isEmpty, "the frame is sandboxed: an opaque origin")

        for round in 1...2 {
            _ = try? await web.callAsyncJavaScript("document.getElementById('fv').webkitEnterFullscreen()", in: frame,
                                                   contentWorld: .page)
            await until("the frame's video went fullscreen (round \(round))") {
                events.count("frame-began") == round && WebFullscreenExit.shared.playerShowing
            }
            guard events.count("frame-began") == round else { throw XCTSkip("AVKit's player did not open in this simulator") }
            try? await Task.sleep(for: .milliseconds(600))
            XCTAssertTrue(pressEsc().down, "Esc in the player is taken (round \(round))")
            await until("Esc closed the frame's player (round \(round))") {
                events.count("frame-ended") == round && !WebFullscreenExit.shared.playerShowing
            }
            await until("the shell holds the keys again (round \(round))") { shell.isKeyWindow }
            try? await Task.sleep(for: .milliseconds(700))
        }
        XCTAssertEqual(events.count("frame-began"), 2, "the video went fullscreen again after Esc closed it")
        XCTAssertEqual(events.count("began"), 0, "the page's own video was never touched")
    }
}
