import XCTest
import SwiftUI
import UIKit
import WebKit
import Network
@testable import OPad

/// Minimal in-process HTTP server bound strictly to 127.0.0.1 for testing real WKWebView stream tiles.
private final class LoopbackMockStreamServer: @unchecked Sendable {
    private let listener: NWListener
    private let html: Data
    private let queue = DispatchQueue(label: "opad.test.loopback-stream")
    private(set) var port: Int = 0

    init(html: String) throws {
        self.html = Data(html.utf8)
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: .any)
        self.listener = try NWListener(using: params)
    }

    func start() async throws -> Int {
        try await withCheckedThrowingContinuation { continuation in
            var resumed = false
            listener.stateUpdateHandler = { [weak self] state in
                guard !resumed else { return }
                switch state {
                case .ready:
                    resumed = true
                    let assigned = Int(self?.listener.port?.rawValue ?? 0)
                    self?.port = assigned
                    continuation.resume(returning: assigned)
                case .failed(let error):
                    resumed = true
                    continuation.resume(throwing: error)
                default:
                    break
                }
            }
            listener.newConnectionHandler = { [weak self] connection in
                self?.serve(connection)
            }
            listener.start(queue: queue)
        }
    }

    private func serve(_ connection: NWConnection) {
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] _, _, _, _ in
            guard let self else { connection.cancel(); return }
            let header = "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(self.html.count)\r\nConnection: close\r\n\r\n"
            var response = Data(header.utf8)
            response.append(self.html)
            connection.send(content: response, completion: .contentProcessed { _ in
                connection.cancel()
            })
        }
    }

    func stop() {
        listener.cancel()
    }
}

@MainActor final class RemoteDisplayTileTests: XCTestCase {
    func testBundledHostHelperScriptIsPresentAndLoopbackGuarded() throws {
        let text = RemoteDisplayBridge.helperScriptText()
        XCTAssertTrue(text.contains("refusing non-loopback bind"))
        XCTAssertTrue(text.contains("127.0.0.1"))
        XCTAssertTrue(text.contains("selkies-gstreamer"))
        XCTAssertTrue(text.contains("kasmvncserver"))
        XCTAssertTrue(text.contains("xpra"))
        XCTAssertTrue(text.contains("websockify"))
    }

    func testOptionGActionOpensLauncherPanelAndNonLoopbackDirectURLIsRefused() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let wm = WindowManager(storage: dir)
        wm.run("gui-app", hardware: true)
        XCTAssertEqual(wm.panel, "Linux GUI app")
        wm.run("escape", hardware: true)
        XCTAssertNil(wm.panel)

        let badRequest = RemoteDisplayRequest(
            name: "Bad",
            command: "gimp",
            directURL: "http://192.168.1.99:8080/"
        )
        let tileID = try XCTUnwrap(wm.open(.remoteDisplay, badRequest.encode()))
        let tile = try XCTUnwrap(wm.desk.current.root?.tiles.first { $0.id == tileID })
        let session = wm.guiStream.session(for: tile)
        session.start(using: wm, initialSize: CGSize(width: 800, height: 600))
        if case .error(let message) = session.phase {
            XCTAssertTrue(message.localizedCaseInsensitiveContains("non-loopback"))
        } else {
            XCTFail("Expected error phase for non-loopback URL, got \(session.phase)")
        }
    }

    func testLoopbackMockStreamRendersInTileForwardsHIDKeysAndReconcilesOnClose() async throws {
        let html = """
        <!doctype html>
        <html>
        <body>
        <canvas id="stream" tabindex="0" width="800" height="600"></canvas>
        <script>
          window.__seenKeys = [];
          window.__seenResizes = [];
          window.addEventListener('keydown', (e) => {
            window.__seenKeys.push({ type: 'keydown', code: e.code, key: e.key, metaKey: e.metaKey, ctrlKey: e.ctrlKey });
          });
          window.addEventListener('keyup', (e) => {
            window.__seenKeys.push({ type: 'keyup', code: e.code, key: e.key, metaKey: e.metaKey, ctrlKey: e.ctrlKey });
          });
          window.addEventListener('opad-resize', (e) => {
            window.__seenResizes.push(e.detail);
          });
          document.getElementById('stream').focus();
          window.__streamReady = true;
        </script>
        </body>
        </html>
        """
        let server = try LoopbackMockStreamServer(html: html)
        let port = try await server.start()
        defer { server.stop() }
        XCTAssertGreaterThan(port, 0)

        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { window.isHidden = true; previous?.makeKey(); try? FileManager.default.removeItem(at: dir) }

        let wm = WindowManager(storage: dir)
        let req = RemoteDisplayRequest(
            name: "Mock GIMP",
            command: "gimp",
            backend: .xpra,
            syncClipboard: false,
            directURL: "http://127.0.0.1:\(port)/?token=0123456789abcdef"
        )
        wm.desk = Desktop(config: Config(workspaces: [[]]))
        let tileID = try XCTUnwrap(wm.open(.remoteDisplay, req.encode()))
        let tile = try XCTUnwrap(wm.desk.current.root?.tiles.first { $0.id == tileID })
        wm.dismiss()

        window.rootViewController = ShellController(wm)
        window.makeKeyAndVisible()
        window.layoutIfNeeded()

        let session = wm.guiStream.session(for: tile)

        // Wait for the real WKWebView to finish loading from 127.0.0.1:<port>.
        var ready = false
        for _ in 0..<80 {
            if let web = session.webView,
               let flag = try? await web.evaluateJavaScript("Boolean(window.__streamReady)") as? Bool,
               flag {
                ready = true
                break
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertTrue(ready, "Loopback mock stream did not finish rendering inside RemoteDisplayWebView")

        let web = try XCTUnwrap(session.webView)
        XCTAssertEqual(web.url?.host, "127.0.0.1")
        XCTAssertEqual(web.url?.port, port)

        // Verify HID key forwarding: Escape and Cmd+C reach the remote Linux GUI app.
        XCTAssertTrue(wm.guiStream.deliverKey(
            tileID: tileID,
            type: "keydown",
            hidUsage: UIKeyboardHIDUsage.keyboardEscape.rawValue,
            characters: "",
            flags: [],
            isRepeat: false
        ))
        XCTAssertTrue(wm.guiStream.deliverKey(
            tileID: tileID,
            type: "keydown",
            hidUsage: UIKeyboardHIDUsage.keyboardC.rawValue,
            characters: "c",
            flags: .command,
            isRepeat: false
        ))
        XCTAssertTrue(wm.guiStream.deliverKey(
            tileID: tileID,
            type: "keyup",
            hidUsage: UIKeyboardHIDUsage.keyboardC.rawValue,
            characters: "c",
            flags: .command,
            isRepeat: false
        ))

        try await Task.sleep(for: .milliseconds(100))
        let seenJSON = try await web.evaluateJavaScript("JSON.stringify(window.__seenKeys)") as? String
        let seenText = try XCTUnwrap(seenJSON)
        XCTAssertTrue(seenText.contains("\"code\":\"Escape\""), "Expected Escape key in \(seenText)")
        XCTAssertTrue(seenText.contains("\"code\":\"KeyC\""), "Expected KeyC in \(seenText)")
        XCTAssertTrue(seenText.contains("\"metaKey\":true"), "Expected Cmd modifier in \(seenText)")

        // Verify debounced 150 ms resize delivery.
        session.scheduleResize(CGSize(width: 912, height: 640))
        try await Task.sleep(for: .milliseconds(250))
        let resizeJSON = try await web.evaluateJavaScript("JSON.stringify(window.__seenResizes)") as? String
        XCTAssertTrue((resizeJSON ?? "").contains("912"), "Expected 912 resize in \(resizeJSON ?? "")")

        // Verify clipboard sync is disabled by default.
        let clipSync = try await web.evaluateJavaScript("Boolean(window.__opadConfig && window.__opadConfig.syncClipboard)") as? Bool
        XCTAssertEqual(clipSync, false)

        // Verify closing the tile reconciles and removes the session cleanly.
        wm.run("close", hardware: true)
        XCTAssertNil(wm.guiStream.sessions[tileID])
    }

    // MARK: Cmd+V image paste into a streamed Linux app

    private func streamingTile(_ wm: WindowManager, port: Int = 9) throws -> (UUID, RemoteDisplaySession) {
        let req = RemoteDisplayRequest(name: "Paint", command: "gimp", backend: .xpra, syncClipboard: false,
                                       directURL: "http://127.0.0.1:\(port)/")
        wm.desk = Desktop(config: Config(workspaces: [[]]))
        let id = try XCTUnwrap(wm.open(.remoteDisplay, req.encode()))
        let tile = try XCTUnwrap(wm.desk.current.root?.tiles.first { $0.id == id })
        let session = wm.guiStream.session(for: tile)
        session.start(using: wm, initialSize: CGSize(width: 800, height: 600))
        return (id, session)
    }

    private func image(_ color: UIColor) -> UIImage {
        UIGraphicsImageRenderer(size: CGSize(width: 8, height: 6)).image { ctx in
            color.setFill(); ctx.fill(CGRect(x: 0, y: 0, width: 8, height: 6))
        }
    }

    private func waitFor(_ what: String, _ condition: () -> Bool) async {
        for _ in 0..<100 where !condition() { try? await Task.sleep(for: .milliseconds(30)) }
        XCTAssertTrue(condition(), "timed out waiting for \(what)")
    }

    func testAnImagePasteUploadsSetsTheClipboardThenSendsControlV() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let wm = WindowManager(storage: dir)
        let (_, session) = try streamingTile(wm)
        let mock = MockClipTransport()
        var keys: [RemoteHIDKeyPayload] = []
        session.clipTransport = mock
        session.keySink = { keys.append($0) }
        let board = AppPasteboard.board
        board.items = []
        board.setData(try XCTUnwrap(image(.red).jpegData(compressionQuality: 0.9)), forPasteboardType: "public.jpeg")

        wm.run("remote-paste-image", hardware: true)
        await waitFor("ctrl+v") { keys.count == 2 }

        let upload = try XCTUnwrap(mock.uploads.first)
        XCTAssertTrue(upload.path.hasPrefix(".cache/opad-gui/paint/clip-") && upload.path.hasSuffix(".png"), upload.path)
        XCTAssertEqual(upload.directories, [".cache", ".cache/opad-gui", ".cache/opad-gui/paint"])
        XCTAssertTrue(upload.data.starts(with: [0x89, 0x50, 0x4E, 0x47]), "a JPEG goes up as PNG")
        let pasted = try XCTUnwrap(UIImage(data: upload.data)?.cgImage)
        XCTAssertEqual(pasted.width * 6, pasted.height * 8, "the same picture, decoded")
        XCTAssertEqual(mock.commands, ["$HOME/.local/bin/opad-gui-stream clip-image --name 'paint' --file '\(upload.path)'"])
        XCTAssertEqual(keys.map(\.type), ["keydown", "keyup"])
        XCTAssertTrue(keys.allSatisfy { $0.code == "KeyV" && $0.ctrlKey && !$0.metaKey && !$0.shiftKey && !$0.altKey })
        XCTAssertTrue(wm.notifications.state.visible.isEmpty, "no toast on success")
    }

    func testAFailedClipImageRemovesTheUploadAndSendsNoKeys() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let wm = WindowManager(storage: dir)
        let (_, session) = try streamingTile(wm)
        let mock = MockClipTransport()
        mock.answer = RemoteExecResult(stdout: "", stderr: "unknown subcommand: clip-image\n", exitCode: 1)
        var keys: [RemoteHIDKeyPayload] = []
        session.clipTransport = mock
        session.keySink = { keys.append($0) }
        let outcome = await session.pasteImage(try XCTUnwrap(image(.blue).pngData()))
        XCTAssertEqual(outcome, .helperOutdated)
        let path = try XCTUnwrap(mock.uploads.first?.path)
        XCTAssertEqual(mock.commands.last, "rm -f -- '\(path)'", "the upload is removed when the helper fails")
        XCTAssertTrue(keys.isEmpty)
        XCTAssertEqual(RemoteClipImage.message(outcome), "Reinstall the host helper to paste images")

        mock.uploads = []
        let tooBig = await session.pasteImage(Data(count: RemoteClipImage.maxBytes + 1))
        XCTAssertEqual(tooBig, .tooLarge)
        XCTAssertTrue(mock.uploads.isEmpty, "an oversized image is never uploaded")
    }

    func testATextOnlyClipboardNeverUploads() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let wm = WindowManager(storage: dir)
        let (id, session) = try streamingTile(wm)
        let mock = MockClipTransport()
        var keys: [RemoteHIDKeyPayload] = []
        session.clipTransport = mock
        session.keySink = { keys.append($0) }
        let board = AppPasteboard.board
        board.items = []
        board.string = "just text"
        XCTAssertNil(RemoteClipboardImage.png(from: board))
        wm.guiStream.pasteImage(tileID: id, from: board)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertTrue(mock.uploads.isEmpty && mock.commands.isEmpty && keys.isEmpty)
        XCTAssertEqual(wm.notifications.state.visible.last?.title, "No image on the clipboard")
    }

    func testTwoPastesRunOneAfterTheOther() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let wm = WindowManager(storage: dir)
        let (_, session) = try streamingTile(wm)
        let mock = MockClipTransport()
        mock.delay = .milliseconds(150)
        var keys: [String] = []
        session.clipTransport = mock
        session.keySink = { keys.append($0.type) }
        let png = try XCTUnwrap(image(.green).pngData())
        async let first = session.pasteImage(png)
        async let second = session.pasteImage(png)
        let outcomes = await [first, second]
        XCTAssertEqual(outcomes, [.pasted, .pasted])
        XCTAssertEqual(mock.maxInFlight, 1, "never two uploads at once")
        XCTAssertEqual(keys, ["keydown", "keyup", "keydown", "keyup"])
    }

    func testAHungHostTimesOutAndOnlyTheNewestQueuedPasteRuns() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let wm = WindowManager(storage: dir)
        let (_, session) = try streamingTile(wm)
        let mock = MockClipTransport()
        mock.hang = true
        defer { mock.hang = false }
        var keys: [String] = []
        session.clipTransport = mock
        session.clipTimeout = 0.4
        session.keySink = { keys.append($0.type) }
        let png = try XCTUnwrap(image(.orange).pngData())
        let start = Date()
        let first = Task { await session.pasteImage(png) }
        await waitFor("the first upload") { mock.uploads.count == 1 }
        // Ten more Cmd+V while the host hangs.
        let queued = (0..<10).map { _ in Task { await session.pasteImage(png) } }
        let firstOutcome = await first.value
        var outcomes: [RemoteClipImage.Outcome] = []
        for task in queued { outcomes.append(await task.value) }
        XCTAssertEqual(firstOutcome, .timedOut)
        XCTAssertEqual(outcomes.filter { $0 == .superseded }.count, 9, "stale queued pastes are dropped")
        XCTAssertEqual(outcomes.filter { $0 == .timedOut }.count, 1, "only the newest one tries")
        XCTAssertEqual(mock.uploads.count, 2)
        XCTAssertLessThan(Date().timeIntervalSince(start), 3, "the queue is never held by a hung host")
        XCTAssertTrue(keys.isEmpty, "nothing pasted 11 times")
        XCTAssertEqual(RemoteClipImage.message(.timedOut), "Image paste timed out: the host did not answer in 15 s")
        XCTAssertNil(RemoteClipImage.message(.superseded), "a dropped paste shows no toast")

        mock.hang = false
        let after = await session.pasteImage(png)
        XCTAssertEqual(after, .pasted, "the next paste works once the host answers")
        XCTAssertEqual(keys, ["keydown", "keyup"])
    }

    func testAPastedImageReachesTheStreamedPageAsControlV() async throws {
        let html = """
        <!doctype html><html><body><canvas id="s" tabindex="0"></canvas><script>
          window.__keys = [];
          window.addEventListener('keydown', (e) => window.__keys.push(e.code + (e.ctrlKey ? '+ctrl' : '') + (e.metaKey ? '+meta' : '')));
          document.getElementById('s').focus();
          window.__ready = true;
        </script></body></html>
        """
        let server = try LoopbackMockStreamServer(html: html)
        let port = try await server.start()
        defer { server.stop() }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { window.isHidden = true; previous?.makeKey(); try? FileManager.default.removeItem(at: dir) }
        let wm = WindowManager(storage: dir)
        let (_, session) = try streamingTile(wm, port: port)
        wm.dismiss()
        window.rootViewController = ShellController(wm)
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        var ready = false
        for _ in 0..<80 {
            if let web = session.webView, (try? await web.evaluateJavaScript("Boolean(window.__ready)") as? Bool) == true { ready = true; break }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertTrue(ready)
        let mock = MockClipTransport()
        session.clipTransport = mock
        let board = AppPasteboard.board
        board.items = []
        board.image = image(.orange)
        wm.run("remote-paste-image", hardware: true)
        let web = try XCTUnwrap(session.webView)
        var seen = ""
        for _ in 0..<60 {
            seen = (try? await web.evaluateJavaScript("JSON.stringify(window.__keys)") as? String) ?? ""
            if seen.contains("KeyV") { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(seen, "[\"KeyV+ctrl\"]")
        XCTAssertEqual(mock.uploads.count, 1)
    }
}

/// A recorded SFTP upload and SSH exec, answering `ok` like a helper that took the clipboard.
private final class MockClipTransport: RemoteClipTransport, @unchecked Sendable {
    struct Upload { var data: Data; var path: String; var directories: [String] }
    private let lock = NSLock()
    private var _uploads: [Upload] = []
    private var _commands: [String] = []
    private var inFlight = 0
    private(set) var maxInFlight = 0
    var answer = RemoteExecResult(stdout: "ok\n", stderr: "", exitCode: 0)
    var delay: Duration = .zero
    private var _hang = false
    /// A host that never answers `clip-image` and ignores cancellation, like a stalled SSH channel.
    var hang: Bool {
        get { lock.withLock { _hang } }
        set { lock.withLock { _hang = newValue } }
    }

    var uploads: [Upload] {
        get { lock.withLock { _uploads } }
        set { lock.withLock { _uploads = newValue } }
    }
    var commands: [String] { lock.withLock { _commands } }

    func upload(_ data: Data, to path: String, directories: [String]) async throws {
        lock.withLock { inFlight += 1; maxInFlight = max(maxInFlight, inFlight); _uploads.append(Upload(data: data, path: path, directories: directories)) }
        if delay > .zero { try await Task.sleep(for: delay) }
        lock.withLock { inFlight -= 1 }
    }

    func exec(_ command: String) async throws -> RemoteExecResult {
        lock.withLock { _commands.append(command) }
        if !command.hasPrefix("rm ") { while hang { try? await Task.sleep(for: .milliseconds(20)) } }
        return command.hasPrefix("rm ") ? RemoteExecResult(stdout: "", stderr: "", exitCode: 0) : answer
    }
}
