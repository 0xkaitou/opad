import AVFoundation
import Network
import XCTest

/// Serves a chat page that counts keydown Enter and a one-second H.264 clip (with byte ranges, which AVKit asks for).
final class FullscreenVideoPages {
    let listener: NWListener
    let ready = XCTestExpectation(description: "Loopback fixture ready")
    let began = XCTestExpectation(description: "Fullscreen video began")
    let ended = XCTestExpectation(description: "Fullscreen video ended")
    private let queue = DispatchQueue(label: "fullscreen-key-fixture")
    private let clip: Data

    init(clip: Data) throws {
        self.clip = clip
        let tcp = NWParameters.tcp
        tcp.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        listener = try NWListener(using: tcp)
        listener.stateUpdateHandler = { [ready] state in
            if case .ready = state { ready.fulfill() }
            if case .failed = state { ready.fulfill() }
        }
        listener.newConnectionHandler = { [weak self] peer in self?.serve(peer) }
        listener.start(queue: queue)
    }

    static let page = """
    <!doctype html><html><head><meta name=viewport content="width=device-width"><title>Chat</title></head><body>
    <p id=count>Enters 0</p>
    <textarea id=t aria-label="Composer" style="width:300px;height:60px"></textarea>
    <video id=v src="/clip.mp4" playsinline muted preload=auto style="width:160px;height:120px"></video>
    <button id=go onclick="document.getElementById('v').webkitEnterFullscreen()">Watch fullscreen</button>
    <script>
    let n = 0;
    addEventListener('keydown', e => { if (e.key === 'Enter') { e.preventDefault(); n++;
      document.getElementById('count').textContent = 'Enters ' + n; } }, true);
    const v = document.getElementById('v');
    v.addEventListener('webkitbeginfullscreen', () => fetch('/began'));
    v.addEventListener('webkitendfullscreen', () => { fetch('/ended'); document.getElementById('t').focus(); });
    </script></body></html>
    """

    private func serve(_ peer: NWConnection) {
        peer.start(queue: queue)
        peer.receive(minimumIncompleteLength: 1, maximumLength: 16384) { bytes, _, _, error in
            guard let bytes, error == nil else { peer.cancel(); return }
            let request = String(decoding: bytes, as: UTF8.self)
            if request.hasPrefix("GET /began ") { self.began.fulfill() }
            if request.hasPrefix("GET /ended ") { self.ended.fulfill() }
            var head: String, body: Data
            if request.hasPrefix("GET /clip.mp4 ") {
                var lower = 0, upper = self.clip.count - 1, partial = false
                if let line = request.components(separatedBy: "\r\n").first(where: { $0.lowercased().hasPrefix("range: bytes=") }) {
                    let spec = line.dropFirst("range: bytes=".count).split(separator: "-", omittingEmptySubsequences: false)
                    lower = Int(spec.first ?? "") ?? 0
                    if spec.count > 1, let end = Int(spec[1]) { upper = min(end, upper) }
                    partial = true
                }
                body = self.clip.subdata(in: lower..<(upper + 1))
                head = partial ? "HTTP/1.1 206 Partial Content\r\nContent-Range: bytes \(lower)-\(upper)/\(self.clip.count)\r\n"
                               : "HTTP/1.1 200 OK\r\n"
                head += "Content-Type: video/mp4\r\nAccept-Ranges: bytes\r\n"
            } else {
                body = Data((request.hasPrefix("GET / ") ? Self.page : "ok").utf8)
                head = "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\n"
            }
            var data = Data((head + "Content-Length: \(body.count)\r\nConnection: close\r\n\r\n").utf8)
            data.append(body)
            peer.send(content: data, completion: .contentProcessed { _ in peer.cancel() })
        }
    }

    /// A one-second 64x64 black H.264 clip, written with AVAssetWriter.
    static func makeClip() throws -> Data {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("clip-" + UUID().uuidString + ".mp4")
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
        return try Data(contentsOf: url)
    }
}

/// G-k4d2b39f5: with a hardware keyboard, Return keeps reaching a chat page after its video was watched fullscreen
/// (AVKit's player in WebKit's own window) and closed, with no tap back into the page.
final class FullscreenKeyUITests: XCTestCase {
    func testReturnStillReachesThePageAfterFullscreenVideoCloses() throws {
        continueAfterFailure = false
        let fixture = try FullscreenVideoPages(clip: FullscreenVideoPages.makeClip())
        defer { fixture.listener.cancel() }
        wait(for: [fixture.ready], timeout: 6)
        let port = try XCTUnwrap(fixture.listener.port?.rawValue)
        let app = XCUIApplication()
        app.launchArguments = ["-onboarding.completed", "YES", "-theme.id", "builtin:tokyo-night", "-chrome.headers", "YES"]
        app.launchEnvironment["OPAD_TEST_WORKSPACE"] = UUID().uuidString
        XCUIDevice.shared.orientation = .landscapeLeft
        app.launch()
        // A fresh browser on an empty workspace when the bar is drawn; otherwise the default layout's own browser.
        let workspace = app.buttons["Workspace 7"]
        if workspace.waitForExistence(timeout: 8) {
            workspace.tap()
            app.buttons["Command palette"].tap()
            app.otherElements["app-grid-cell-apps.browser"].tap()
        }
        let field = app.textFields["URL"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 4))
        field.tap()
        field.typeText("http://localhost:\(port)/\n")

        let composer = app.webViews.textViews["Composer"]
        XCTAssertTrue(composer.waitForExistence(timeout: 12))
        composer.tap()
        composer.typeText("\n")
        XCTAssertTrue(app.webViews.staticTexts["Enters 1"].waitForExistence(timeout: 4), "Return reaches the page before the video")

        app.webViews.buttons["Watch fullscreen"].tap()
        wait(for: [fixture.began], timeout: 10)
        // AVKit's player, never the browser tile's own Close (web-close) under it.
        let close = app.buttons.matching(NSPredicate(format: "(label IN %@ OR identifier IN %@) AND identifier != 'web-close'",
                                                     ["Done", "Close", "Exit Full Screen", "Exit full screen"],
                                                     ["Done", "Close"])).firstMatch
        // The player opens with its controls hidden; a tap on the video brings them up.
        let media = app.otherElements["Media"]
        if !close.waitForExistence(timeout: 3), media.waitForExistence(timeout: 5) { media.tap() }
        XCTAssertTrue(close.waitForExistence(timeout: 6), "AVKit's fullscreen player shows its close button")
        close.tap()
        wait(for: [fixture.ended], timeout: 8)
        XCTAssertTrue(app.webViews.staticTexts["Enters 1"].waitForExistence(timeout: 4))
        sleep(1)

        // No tap into the page: in Guided Access none recovers the keys, so Return must work as it is.
        composer.typeText("\n")
        XCTAssertTrue(app.webViews.staticTexts["Enters 2"].waitForExistence(timeout: 4),
                      "Return reaches the page after the fullscreen video closed")
    }
}
