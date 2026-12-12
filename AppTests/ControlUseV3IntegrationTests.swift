import Darwin
import SwiftUI
import UIKit
import WebKit
import XCTest
@testable import OPad

/// Live iOS Simulator integration tests for OPad Use v3 (Slices P0 + P1):
/// - P0.1: TCP_NODELAY + HTTP/1.1 Keep-Alive (multiple requests over ONE raw POSIX TCP socket)
/// - P0.2: 1-frame atomic /v1/batch + restoreFocus
/// - P0.3: GET /v1/what?tiles=1 (with private tile title masking) & ETag / 304 Not Modified
/// - P1.1/P1.2: Live WKWebView semantic refs (data-opad-ref), click --ref, fill --name --clear --enter,
///              MutationObserver web wait + inline returnRead/returnElements, incognito 403
/// - P1.3: Native CoreGraphics --som & --grid screenshots (strictly excluding private tiles)
@MainActor final class ControlUseV3IntegrationTests: XCTestCase {
    private var dir: URL!
    private var pageServer: HTTPListener?

    override func setUp() {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("opad-v3-" + UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDown() {
        pageServer?.stop(); pageServer = nil
        ShellSight.shared.managerForTests = nil
        try? FileManager.default.removeItem(at: dir)
    }

    private func spin(_ seconds: TimeInterval) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    private func shell() throws -> (WindowManager, ShellWindow) {
        let wm = WindowManager(storage: dir)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = ShellWindow(windowScene: scene)
        window.manager = wm
        window.rootViewController = DesktopHostingController(rootView: ShellView(wm: wm))
        window.makeKeyAndVisible()
        window.frame = CGRect(x: 0, y: 0, width: 1210, height: 834)
        wm.sceneWindow = window
        for i in wm.desk.spaces.indices {
            wm.desk.spaces[i].root = nil
            wm.desk.spaces[i].focus = nil
        }
        wm.desk.active = 0
        ShellSight.shared.attach(wm)
        ShellSight.shared.managerForTests = wm
        spin(0.8)
        return (wm, window)
    }

    private func putConfig(_ body: String, into wm: WindowManager) -> Int {
        let router = FileServerController.router(roots: [("Documents", dir)], token: "t") { [weak wm] in wm?.reloadConfigFromDisk() }
        let raw = "PUT /Documents/\(Config.fileName) HTTP/1.1\r\nAuthorization: Bearer t\r\nContent-Length: \(body.utf8.count)\r\n\r\n\(body)"
        guard case .request(let req, _) = HTTPRequest.parse(Data(raw.utf8)) else { XCTFail("parse"); return 0 }
        return router.handle(req).status
    }

    private func waitUntil(_ label: String, timeout: TimeInterval = 8, _ cond: () -> Bool) async {
        let end = Date().addingTimeInterval(timeout)
        while !cond() && Date() < end {
            try? await Task.sleep(for: .milliseconds(40))
        }
        XCTAssertTrue(cond(), "timed out waiting for \(label)")
    }

    /// Blocking raw POSIX HTTP/1.1 helper executed off MainActor to prove true single-socket Keep-Alive reuse.
    private nonisolated static func sendRawHTTP11Sequence(port: UInt16, requests: [String]) throws -> [(status: Int, headers: [String: String], body: Data)] {
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw NSError(domain: "socket", code: Int(errno)) }
        defer { Darwin.close(fd) }

        var one: Int32 = 1
        Darwin.setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &one, socklen_t(MemoryLayout<Int32>.size))
        var tv = timeval(tv_sec: 10, tv_usec: 0)
        Darwin.setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        inet_pton(AF_INET, "127.0.0.1", &addr.sin_addr)

        let connected = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard connected == 0 else { throw NSError(domain: "connect", code: Int(errno)) }

        var results: [(Int, [String: String], Data)] = []
        var buf = Data()
        let sep = Data("\r\n\r\n".utf8)

        for rawReq in requests {
            let bytes = Array(rawReq.utf8)
            var sent = 0
            while sent < bytes.count {
                let n = bytes.withUnsafeBytes { ptr in
                    Darwin.send(fd, ptr.baseAddress!.advanced(by: sent), bytes.count - sent, 0)
                }
                guard n > 0 else { throw NSError(domain: "send", code: Int(errno)) }
                sent += n
            }

            // Read header terminator
            var headerRange: Range<Data.Index>?
            while true {
                if let r = buf.range(of: sep) { headerRange = r; break }
                var chunk = [UInt8](repeating: 0, count: 4096)
                let n = Darwin.recv(fd, &chunk, chunk.count, 0)
                guard n > 0 else { throw NSError(domain: "recv-hdr", code: Int(errno)) }
                buf.append(contentsOf: chunk[0..<n])
            }
            let hRange = headerRange!
            let headStr = String(decoding: buf[..<hRange.lowerBound], as: UTF8.self)
            buf.removeSubrange(..<hRange.upperBound)

            let lines = headStr.components(separatedBy: "\r\n")
            let status = Int(lines.first?.split(separator: " ").dropFirst().first ?? "") ?? 0
            var headers: [String: String] = [:]
            for line in lines.dropFirst() {
                if let colon = line.firstIndex(of: ":") {
                    let k = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                    let v = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                    headers[k] = v
                }
            }
            let contentLength = (status == 304 || status == 204) ? 0 : (Int(headers["content-length"] ?? "0") ?? 0)
            while buf.count < contentLength {
                var chunk = [UInt8](repeating: 0, count: 4096)
                let n = Darwin.recv(fd, &chunk, chunk.count, 0)
                guard n > 0 else { throw NSError(domain: "recv-body", code: Int(errno)) }
                buf.append(contentsOf: chunk[0..<n])
            }
            let body = Data(buf.prefix(contentLength))
            buf.removeFirst(contentLength)
            results.append((status, headers, body))
        }
        return results
    }

    func testHTTP11KeepAliveSocketReuseAndETag304() async throws {
        let (wm, window) = try shell()
        defer { window.isHidden = true }

        _ = wm.open(.calculator)
        _ = wm.open(.notes)
        wm.run("tile-private") // mask second tile as private
        spin(0.8)

        let port = UInt16.random(in: 32000...42000)
        XCTAssertEqual(putConfig(#"{"control":{"enabled":true,"port":\#(port),"allowMeshReadOnly":true,"allowMeshDrive":true}}"#, into: wm), 201)
        await waitUntil("control listener ready") { wm.control.isReady }

        // 1) Send 3 requests on ONE single TCP socket: /v1/what, /v1/what?tiles=1, /v1/screen
        let batch1 = try await Task.detached(priority: .userInitiated) {
            try Self.sendRawHTTP11Sequence(port: port, requests: [
                "GET /v1/what HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: keep-alive\r\n\r\n",
                "GET /v1/what?tiles=1 HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: keep-alive\r\n\r\n",
                "GET /v1/screen?format=png HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: keep-alive\r\n\r\n",
            ])
        }.value

        XCTAssertEqual(batch1.count, 3)
        XCTAssertEqual(batch1[0].status, 200)
        XCTAssertEqual(batch1[0].headers["connection"]?.lowercased(), "keep-alive")

        XCTAssertEqual(batch1[1].status, 200)
        let whatObj = try XCTUnwrap(try JSONSerialization.jsonObject(with: batch1[1].body) as? [String: Any])
        let tiles = try XCTUnwrap(whatObj["tiles"] as? [[String: Any]])
        XCTAssertEqual(tiles.count, 2)
        // Private tile title must be masked to ""
        XCTAssertTrue(tiles.contains { ($0["private"] as? Bool) == true && ($0["title"] as? String) == "" })
        let counts = try XCTUnwrap(whatObj["workspaceCounts"] as? [String: Int])
        XCTAssertEqual(counts["1"], 2)

        XCTAssertEqual(batch1[2].status, 200)
        let etag = try XCTUnwrap(batch1[2].headers["etag"])
        XCTAssertFalse(batch1[2].body.isEmpty)

        // 2) Send If-None-Match on keep-alive socket -> 304 Not Modified with 0 bytes!
        // Allow 1 retry in case the live Waybar minute clock ticked between the two captures.
        var currentTag = etag
        var got304 = false
        for _ in 0..<2 {
            let batch2 = try await Task.detached(priority: .userInitiated) { [currentTag] in
                try Self.sendRawHTTP11Sequence(port: port, requests: [
                    "GET /v1/screen?format=png HTTP/1.1\r\nHost: 127.0.0.1\r\nIf-None-Match: \(currentTag)\r\nConnection: keep-alive\r\n\r\n",
                    "GET /v1/what HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\n\r\n",
                ])
            }.value
            XCTAssertEqual(batch2[1].status, 200)
            XCTAssertEqual(batch2[1].headers["connection"]?.lowercased(), "close")
            if batch2[0].status == 304 {
                XCTAssertEqual(batch2[0].headers["etag"], currentTag)
                XCTAssertTrue(batch2[0].body.isEmpty)
                got304 = true
                break
            } else if let nextTag = batch2[0].headers["etag"] {
                currentTag = nextTag
            }
        }
        XCTAssertTrue(got304, "expected 304 Not Modified on unchanged screen ETag")
    }

    func testAtomicBatchAndRestoreFocus() async throws {
        let (wm, window) = try shell()
        defer { window.isHidden = true }

        let calcID = try XCTUnwrap(wm.open(.calculator))
        XCTAssertEqual(wm.desk.active, 0)
        XCTAssertEqual(wm.currentTile?.id, calcID)

        let spec: [String: Any] = [
            "steps": [
                ["route": "/v1/workspace", "body": ["workspace": 4]],
                ["route": "/v1/tile/open", "body": ["kind": "notes"]],
                ["route": "/v1/tile/open", "body": ["kind": "files"]],
                ["route": "/v1/tile/resize", "body": ["delta": 0.12]],
                ["route": "/v1/workspace", "body": ["workspace": 5]],
            ]
        ]
        let req = try ControlBatchRequest.parse(spec).get()
        let t0 = CFAbsoluteTimeGetCurrent()
        let reply = await wm.control.drive(.batch(req))
        let elapsedMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0

        XCTAssertEqual(reply.status, 200)
        XCTAssertEqual(reply.body["completed"] as? Int, 5)
        XCTAssertEqual(reply.body["atomic"] as? Bool, true)
        XCTAssertEqual(reply.body["restoredFocus"] as? Bool, true)
        XCTAssertEqual(wm.desk.active, 0, "restoreFocus must return user to original workspace 1")
        XCTAssertEqual(wm.currentTile?.id, calcID, "restoreFocus must return focus to original tile")
        XCTAssertEqual(wm.desk.spaces[3].root?.tiles.count, 2, "workspace 4 received both opened tiles")
        XCTAssertLessThan(elapsedMs, 500, "atomic 5-step WM batch should complete well under 500ms (measured \(elapsedMs)ms)")
    }

    func testLiveWebSemanticRefsClickFillWaitAndSOMGrid() async throws {
        let (wm, window) = try shell()
        defer { window.isHidden = true }

        let html = """
        <!doctype html><html><body style="font-family:sans-serif;padding:24px;">
        <form id="f">
          <input id="q" type="text" aria-label="Search Query" value="old-junk" />
          <input id="secret" type="password" aria-label="Secret Pin" value="super-secret-123" />
          <button id="go" type="button">Trigger Async</button>
        </form>
        <div id="status">IDLE</div>
        <script>
        document.getElementById("f").addEventListener("submit", function(e) {
          e.preventDefault();
          document.getElementById("status").textContent = "SUBMITTED:" + document.getElementById("q").value;
        });
        document.getElementById("go").addEventListener("click", function() {
          setTimeout(function() {
            var d = document.createElement("div");
            d.id = "async-done";
            d.textContent = "ASYNC_READY";
            document.body.appendChild(d);
          }, 120);
        });
        </script>
        </body></html>
        """
        let listener = HTTPListener(label: "test-page")
        let pagePort = UInt16.random(in: 42100...48000)
        listener.start(port: pagePort) { _ in
            HTTPResponse(status: 200, headers: ["Content-Type": "text/html; charset=utf-8"], body: Data(html.utf8))
        }
        pageServer = listener

        // Open real browser tile with waitReadyMs
        let openReply = await wm.control.drive(.open(.init(kind: .browser, url: "http://127.0.0.1:\(pagePort)/", waitReadyMs: 5000)))
        XCTAssertEqual(openReply.status, 200)
        let tileID = try XCTUnwrap(openReply.body["id"] as? String)
        spin(0.5)

        // Wait for DOM load to ensure elements are laid out
        let waitLoad = await wm.control.drive(.web(.init(id: tileID, verb: .wait, returnElements: true, waitLoad: true, timeoutMs: 5000)))
        XCTAssertEqual(waitLoad.status, 200)
        let elements = try XCTUnwrap(waitLoad.body["elements"] as? [[String: Any]])
        XCTAssertGreaterThanOrEqual(elements.count, 3)

        // Verify password value is NEVER leaked in elements output
        let elementsJSON = String(decoding: try JSONSerialization.data(withJSONObject: elements), as: UTF8.self)
        XCTAssertFalse(elementsJSON.contains("super-secret-123"))

        // Find Trigger Async button ref
        let asyncBtn = try XCTUnwrap(elements.first { ($0["label"] as? String)?.contains("Trigger Async") == true })
        let btnRef = try XCTUnwrap(asyncBtn["ref"] as? Int)
        XCTAssertNotNil(asyncBtn["cx"] as? Int)
        XCTAssertNotNil(asyncBtn["cy"] as? Int)

        // Semantic fill by --name + --clear + --enter + inline returnRead
        let fillReply = await wm.control.drive(.web(.init(
            id: tileID, verb: .fill, value: "opad-v3",
            name: "Search Query", role: "textbox", clear: true, enter: true,
            waitMs: 50, returnRead: true
        )))
        XCTAssertEqual(fillReply.status, 200)
        XCTAssertEqual(fillReply.body["tag"] as? String, "input")
        let afterFillText = (fillReply.body["text"] as? String) ?? ""
        XCTAssertTrue(afterFillText.contains("SUBMITTED:opad-v3"), "fill --clear --enter should submit form; got: \(afterFillText)")

        // Semantic click by --ref -> triggers delayed DOM insertion
        let clickReply = await wm.control.drive(.web(.init(id: tileID, verb: .click, ref: btnRef)))
        XCTAssertEqual(clickReply.status, 200)
        XCTAssertEqual(clickReply.body["tag"] as? String, "button")

        // Deterministic MutationObserver web wait for selector + inline returnRead
        let waitSel = await wm.control.drive(.web(.init(
            id: tileID, verb: .wait, selector: "#async-done", returnRead: true, timeoutMs: 4000
        )))
        XCTAssertEqual(waitSel.status, 200)
        XCTAssertEqual(waitSel.body["matched"] as? Bool, true)
        XCTAssertEqual(waitSel.body["reason"] as? String, "matched")
        XCTAssertTrue(((waitSel.body["text"] as? String) ?? "").contains("ASYNC_READY"))

        // Deterministic DOM idle wait
        let waitIdle = await wm.control.drive(.web(.init(
            id: tileID, verb: .wait, waitIdle: true, settleMs: 120, timeoutMs: 3000
        )))
        XCTAssertEqual(waitIdle.status, 200)
        XCTAssertEqual(waitIdle.body["matched"] as? Bool, true)
        XCTAssertEqual(waitIdle.body["reason"] as? String, "idle")

        // Add a private notes tile and verify SOM + Grid screenshots render cleanly & NEVER leak private tile in refs
        _ = wm.open(.notes)
        wm.run("tile-private")
        spin(0.4)

        let plain = await ShellSight.shared.sight(ControlScreenQuery(format: .png))
        let somGrid = await ShellSight.shared.sight(ControlScreenQuery(format: .png, som: true, gridStep: 200))
        guard case let .image(plainData, _, _, _, _, _, _) = plain,
              case let .image(somData, _, _, _, _, _, refsHeader) = somGrid else {
            return XCTFail("expected screenshot images")
        }
        XCTAssertFalse(plainData.isEmpty)
        XCTAssertFalse(somData.isEmpty)
        XCTAssertNotEqual(plainData, somData, "SOM + grid overlay must modify rendered image bytes")
        let refsStr = try XCTUnwrap(refsHeader)
        XCTAssertTrue(refsStr.contains("Trigger Async"), "SOM refs should include public browser elements: \(refsStr)")
        XCTAssertFalse(refsStr.lowercased().contains("notes"), "SOM refs must never include private tile")

        // Privacy check: incognito browser tab refuses web elements & returnElements with 403
        let privOpen = await wm.control.drive(.open(.init(kind: .browser, url: "http://127.0.0.1:\(pagePort)/", isPrivate: true)))
        XCTAssertEqual(privOpen.status, 200)
        let privID = try XCTUnwrap(privOpen.body["id"] as? String)
        let privEl = await wm.control.drive(.web(.init(id: privID, verb: .elements)))
        XCTAssertEqual(privEl.status, 403)
    }

    func testBgSessionZeroInterferenceFingerprintE2E() async throws {
        let (wm, window) = try shell()
        defer { window.isHidden = true }

        // Set up live user seat on Workspace 2 with a focused calculator tile
        _ = await wm.control.drive(.workspace(2))
        let liveTileReply = await wm.control.drive(.open(.init(kind: .calculator)))
        XCTAssertEqual(liveTileReply.status, 200)
        let liveTileID = try XCTUnwrap(liveTileReply.body["id"] as? String)
        spin(0.4)

        // Start local HTML test page server
        let html = """
        <!doctype html><html><body style="font-family:sans-serif;padding:24px;">
        <form id="f">
          <input id="q" type="text" aria-label="Search Box" value="stale" />
          <button id="go" type="button">Run BG Action</button>
        </form>
        <div id="status">IDLE</div>
        <script>
        document.getElementById("f").addEventListener("submit", function(e) {
          e.preventDefault();
          document.getElementById("status").textContent = "SUBMITTED:" + document.getElementById("q").value;
        });
        document.getElementById("go").addEventListener("click", function() {
          setTimeout(function() {
            var d = document.createElement("div");
            d.id = "bg-done";
            d.textContent = "BG_ASYNC_READY";
            document.body.appendChild(d);
          }, 80);
        });
        </script>
        </body></html>
        """
        let listener = HTTPListener(label: "test-bg-page")
        let pagePort = UInt16.random(in: 48100...52000)
        listener.start(port: pagePort) { _ in
            HTTPResponse(status: 200, headers: ["Content-Type": "text/html; charset=utf-8"], body: Data(html.utf8))
        }
        pageServer = listener

        // Start real Control API listener on loopback
        let controlPort = UInt16.random(in: 52100...56000)
        XCTAssertEqual(putConfig(#"{"control":{"enabled":true,"port":\#(controlPort),"allowMeshReadOnly":true,"allowMeshDrive":true}}"#, into: wm), 201)
        await waitUntil("control listener ready") { wm.control.isReady }

        func httpJSON(_ method: String, _ path: String, body: [String: Any]? = nil) async throws -> (Int, [String: Any], [String: String]) {
            let bodyData = try body.map { try JSONSerialization.data(withJSONObject: $0) }
            let raw: String
            if let bodyData, let text = String(data: bodyData, encoding: .utf8) {
                raw = "\(method) \(path) HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Type: application/json\r\nContent-Length: \(bodyData.count)\r\nConnection: close\r\n\r\n\(text)"
            } else {
                raw = "\(method) \(path) HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\n\r\n"
            }
            let seq = try await Task.detached(priority: .userInitiated) {
                try Self.sendRawHTTP11Sequence(port: controlPort, requests: [raw])
            }.value
            let res = seq[0]
            let obj = (try? JSONSerialization.jsonObject(with: res.body) as? [String: Any]) ?? [:]
            return (res.status, obj, res.headers)
        }

        // 1) Snapshot live-seat fingerprint BEFORE bg workflow
        let (fpBeforeStatus, fpBefore, _) = try await httpJSON("GET", "/v1/fingerprint")
        XCTAssertEqual(fpBeforeStatus, 200)
        XCTAssertEqual(fpBefore["activeWorkspace"] as? Int, 2)
        XCTAssertEqual(fpBefore["focusedTileID"] as? String, liveTileID)
        XCTAssertEqual(fpBefore["bgSessionCount"] as? Int, 0)

        // 2) Open hidden bg browser in --session qa1
        let (openStatus, openObj, _) = try await httpJSON("POST", "/v1/bg/open", body: [
            "session": "qa1", "kind": "browser", "url": "http://127.0.0.1:\(pagePort)/", "waitReadyMs": 5000
        ])
        XCTAssertEqual(openStatus, 200)
        let bgTileID = try XCTUnwrap(openObj["id"] as? String)
        spin(0.4)

        // 3) web wait (load) + web elements (stamps data-opad-ref)
        let (waitStatus, waitObj, _) = try await httpJSON("POST", "/v1/bg/web", body: [
            "session": "qa1", "id": bgTileID, "action": "wait", "load": true, "returnElements": true, "timeoutMs": 5000
        ])
        XCTAssertEqual(waitStatus, 200)
        let elements = try XCTUnwrap(waitObj["elements"] as? [[String: Any]])
        let inputEl = try XCTUnwrap(elements.first { ($0["label"] as? String)?.contains("Search Box") == true })
        let btnEl = try XCTUnwrap(elements.first { ($0["label"] as? String)?.contains("Run BG Action") == true })
        let inputRef = try XCTUnwrap(inputEl["ref"] as? Int)
        let btnRef = try XCTUnwrap(btnEl["ref"] as? Int)

        // 4) web fill --ref --clear --enter + returnRead
        let (fillStatus, fillObj, _) = try await httpJSON("POST", "/v1/bg/web", body: [
            "session": "qa1", "id": bgTileID, "action": "fill", "ref": inputRef,
            "value": "bg-zero-leak", "clear": true, "enter": true, "waitMs": 50, "returnRead": true
        ])
        XCTAssertEqual(fillStatus, 200)
        XCTAssertTrue(((fillObj["text"] as? String) ?? "").contains("SUBMITTED:bg-zero-leak"))

        // 5) web click --ref + MutationObserver web wait
        let (clickStatus, _, _) = try await httpJSON("POST", "/v1/bg/web", body: [
            "session": "qa1", "id": bgTileID, "action": "click", "ref": btnRef
        ])
        XCTAssertEqual(clickStatus, 200)

        let (doneStatus, doneObj, _) = try await httpJSON("POST", "/v1/bg/web", body: [
            "session": "qa1", "id": bgTileID, "action": "wait", "selector": "#bg-done", "returnRead": true, "timeoutMs": 4000
        ])
        XCTAssertEqual(doneStatus, 200)
        XCTAssertTrue(((doneObj["text"] as? String) ?? "").contains("BG_ASYNC_READY"))

        // 6) GET /v1/bg/screen?session=qa1&som=1 (ETag + X-OPad-Refs + 304)
        let screenSeq = try await Task.detached(priority: .userInitiated) {
            try Self.sendRawHTTP11Sequence(port: controlPort, requests: [
                "GET /v1/bg/screen?session=qa1&som=1&format=png HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\n\r\n"
            ])
        }.value
        XCTAssertEqual(screenSeq[0].status, 200)
        XCTAssertFalse(screenSeq[0].body.isEmpty)
        let bgEtag = try XCTUnwrap(screenSeq[0].headers["etag"])
        let bgRefs = try XCTUnwrap(screenSeq[0].headers["x-opad-refs"])
        XCTAssertTrue(bgRefs.contains("Run BG Action"))

        var currentBgTag = bgEtag
        var gotBg304 = false
        for _ in 0..<2 {
            let screen304 = try await Task.detached(priority: .userInitiated) { [currentBgTag] in
                try Self.sendRawHTTP11Sequence(port: controlPort, requests: [
                    "GET /v1/bg/screen?session=qa1&som=1&format=png HTTP/1.1\r\nHost: 127.0.0.1\r\nIf-None-Match: \(currentBgTag)\r\nConnection: close\r\n\r\n"
                ])
            }.value
            if screen304[0].status == 304 {
                XCTAssertTrue(screen304[0].body.isEmpty)
                gotBg304 = true
                break
            } else if let nextTag = screen304[0].headers["etag"] {
                currentBgTag = nextTag
            }
        }
        XCTAssertTrue(gotBg304, "expected 304 Not Modified for unchanged bg/screen ETag")

        // 7) Isolated in-memory bg clipboard (never touches UIPasteboard.general!)
        let (clipSetStatus, _, _) = try await httpJSON("POST", "/v1/bg/clip", body: ["session": "qa1", "text": "isolated-bg-clip"])
        XCTAssertEqual(clipSetStatus, 200)
        let (clipGetStatus, clipGetObj, _) = try await httpJSON("GET", "/v1/bg/clip?session=qa1")
        XCTAssertEqual(clipGetStatus, 200)
        XCTAssertEqual(clipGetObj["text"] as? String, "isolated-bg-clip")

        // 8) GET /v1/what?tiles=1 reports bgSessions summary
        let (whatStatus, whatObj, _) = try await httpJSON("GET", "/v1/what?tiles=1")
        XCTAssertEqual(whatStatus, 200)
        let bgSessions = try XCTUnwrap(whatObj["bgSessions"] as? [[String: Any]])
        XCTAssertTrue(bgSessions.contains { ($0["name"] as? String) == "qa1" && ($0["tileCount"] as? Int) == 1 })

        // 9) ZERO-INTERFERENCE PROOF: live-seat fingerprint AFTER must match BEFORE 100%!
        let (fpAfterStatus, fpAfter, _) = try await httpJSON("GET", "/v1/fingerprint")
        XCTAssertEqual(fpAfterStatus, 200)
        XCTAssertEqual(fpAfter["activeWorkspace"] as? Int, fpBefore["activeWorkspace"] as? Int)
        XCTAssertEqual(fpAfter["focusedTileID"] as? String, fpBefore["focusedTileID"] as? String)
        XCTAssertEqual(fpAfter["panel"] as? String, fpBefore["panel"] as? String)
        XCTAssertEqual(fpAfter["screensaverActive"] as? Bool, fpBefore["screensaverActive"] as? Bool)
        XCTAssertEqual(fpAfter["pasteboardChangeCount"] as? Int, fpBefore["pasteboardChangeCount"] as? Int)
        XCTAssertEqual(fpAfter["firstResponderClass"] as? String, fpBefore["firstResponderClass"] as? String)
        XCTAssertEqual(fpAfter["bgSessionCount"] as? Int, 1)

        // 10) Clean bg session -> bgSessionCount returns to 0
        let (cleanStatus, cleanObj, _) = try await httpJSON("POST", "/v1/bg/clean", body: ["session": "qa1"])
        XCTAssertEqual(cleanStatus, 200)
        XCTAssertEqual(cleanObj["bgSessionCount"] as? Int, 0)
        let (_, fpFinal, _) = try await httpJSON("GET", "/v1/fingerprint")
        XCTAssertEqual(fpFinal["bgSessionCount"] as? Int, 0)
    }

    func testWebElementsFiltersScrolledOffscreenAndReportsViewportInLiveBgSession() async throws {
        let (wm, window) = try shell()
        defer { window.isHidden = true }

        let html = """
        <!doctype html><html><head><meta name="viewport" content="width=device-width,initial-scale=1"></head>
        <body style="margin:0;padding:0">
          <a id="top-link" href="#top" style="display:block;height:40px">Top Link</a>
          <div style="height:900px"></div>
          <a id="mid-link" href="#mid" style="display:block;height:40px">Mid Link</a>
        </body></html>
        """
        let listener = HTTPListener(label: "test-scroll-page")
        let pagePort = UInt16.random(in: 48200...52000)
        listener.start(port: pagePort) { _ in
            HTTPResponse(status: 200, headers: ["Content-Type": "text/html; charset=utf-8"], body: Data(html.utf8))
        }
        pageServer = listener

        let openReply = await wm.control.drive(.bgOpen(
            session: "scrollqa",
            .init(kind: .browser, url: "http://127.0.0.1:\(pagePort)/", waitReadyMs: 4000)
        ))
        XCTAssertEqual(openReply.status, 200)
        let bgTileID = try XCTUnwrap(openReply.body["id"] as? String)
        defer { Task { _ = await wm.control.drive(.bgClean(session: "scrollqa", all: false)) } }
        spin(0.4)

        // 1. Before scroll: Top Link is visible, viewportW/H > 0, Mid Link (y=940 > 800) excluded!
        let r1 = await wm.control.drive(.bgWeb(session: "scrollqa", .init(id: bgTileID, verb: .elements)))
        XCTAssertEqual(r1.status, 200)
        XCTAssertGreaterThan((r1.body["viewportW"] as? NSNumber)?.doubleValue ?? 0, 0)
        XCTAssertGreaterThan((r1.body["viewportH"] as? NSNumber)?.doubleValue ?? 0, 0)
        let els1 = try XCTUnwrap(r1.body["elements"] as? [[String: Any]])
        XCTAssertTrue(els1.contains { ($0["label"] as? String) == "Top Link" })
        XCTAssertFalse(els1.contains { ($0["label"] as? String) == "Mid Link" })

        // 2. bgSight --som emits X-OPad-Refs with real cx & cy coords (never missing)
        let sight = await ShellSight.shared.bgSight(session: "scrollqa", query: ControlScreenQuery(som: true))
        if case let .image(_, _, _, _, _, _, refsHeader) = sight {
            let hdr = try XCTUnwrap(refsHeader)
            let parsed = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(hdr.utf8)) as? [[String: Any]])
            let topRef = try XCTUnwrap(parsed.first { ($0["label"] as? String) == "Top Link" })
            XCTAssertNotNil(topRef["cx"] as? Int)
            XCTAssertNotNil(topRef["cy"] as? Int)
        } else {
            XCTFail("Expected bgSight image with SoM refs")
        }

        // 3. Scroll down 600px -> Top Link scrolls off top (y < 0) and is excluded, Mid Link becomes visible!
        let scrollReply = await wm.control.drive(.bgWeb(
            session: "scrollqa",
            .init(id: bgTileID, verb: .scroll, direction: .down, pixels: 600)
        ))
        XCTAssertEqual(scrollReply.status, 200)
        spin(0.2)

        let r2 = await wm.control.drive(.bgWeb(session: "scrollqa", .init(id: bgTileID, verb: .elements)))
        XCTAssertEqual(r2.status, 200)
        let els2 = try XCTUnwrap(r2.body["elements"] as? [[String: Any]])
        XCTAssertFalse(els2.contains { ($0["label"] as? String) == "Top Link" }, "Scrolled-off top link must be excluded")
        XCTAssertTrue(els2.contains { ($0["label"] as? String) == "Mid Link" }, "Scrolled-into-view link must appear")
        for el in els2 {
            if let box = el["box"] as? [NSNumber], box.count == 4 {
                XCTAssertGreaterThan(box[1].doubleValue + box[3].doubleValue, 0)
            }
        }
    }

    func testTileMoveMinimizedFloatingTileDoesNotDuplicateOrCorruptDesktop() throws {
        let wm = WindowManager(storage: dir)
        wm.agentUsage.stop()
        wm.area = CGRect(x: 0, y: 0, width: 1194, height: 800)
        wm.desk.spaces = Array(repeating: Workspace(), count: 9)
        wm.desk.active = 0

        let tileID = try XCTUnwrap(wm.open(.terminal))
        wm.run("layout") // tiling -> floating
        wm.run("minimize")
        XCTAssertTrue(wm.desk.spaces[0].floating?.minimized.contains(tileID) == true)
        XCTAssertNil(wm.desk.spaces[0].focus)

        let reply = ControlController.tileMove(wm: wm, id: tileID.uuidString, workspace: 2)
        XCTAssertEqual(reply.status, 200)
        XCTAssertNil(wm.desk.spaces[0].root, "minimized tile must be removed from source workspace")
        XCTAssertNil(wm.desk.spaces[0].focus)
        XCTAssertEqual(wm.desk.spaces[1].root?.tiles.map(\.id), [tileID])

        let savedFile = dir.appendingPathComponent("move-minimized-roundtrip.json")
        try wm.desk.save(to: savedFile)
        let restored = Desktop.restore(from: savedFile, config: wm.config)
        XCTAssertEqual(restored.spaces[1].root?.tiles.map(\.id), [tileID], "workspace.json must remain valid on relaunch")
    }

    func testControlFocusUnminimizesMinimizedFloatingTile() throws {
        let wm = WindowManager(storage: dir)
        wm.agentUsage.stop()
        wm.area = CGRect(x: 0, y: 0, width: 1194, height: 800)
        wm.desk.spaces = Array(repeating: Workspace(), count: 9)
        wm.desk.active = 0
        let ctrl = ControlController()
        ctrl.wm = wm

        let tileID = try XCTUnwrap(wm.open(.terminal))
        wm.run("layout")
        wm.run("minimize")
        XCTAssertTrue(wm.desk.spaces[0].floating?.minimized.contains(tileID) == true)

        let reply = try XCTUnwrap(ctrl.driveSyncIfPossible(.focus(id: tileID.uuidString)))
        XCTAssertEqual(reply.status, 200)
        XCTAssertFalse(wm.desk.spaces[0].floating?.minimized.contains(tileID) == true, "POST /v1/focus must unminimize a minimized floating tile")
        XCTAssertEqual(wm.desk.spaces[0].focus, tileID)
    }

    func testBgCleanPurgesClipboardOnlySessionsAndPeekMotion() async throws {
        let wm = WindowManager(storage: dir)
        wm.agentUsage.stop()
        wm.area = CGRect(x: 0, y: 0, width: 1194, height: 800)

        let openReply = ControlController.bgOpenSync(
            wm: wm,
            session: "worker",
            spec: ControlAction.Open(kind: .browser, url: "about:blank", isPrivate: false)
        )
        XCTAssertEqual(openReply.status, 200)
        XCTAssertNotNil(wm.agentPeekMotion[.bgSession("worker")])

        _ = ControlController.bgClipSet(wm: wm, session: "ghost", text: "clipboard-only-secret")
        XCTAssertEqual(wm.agentClipboards["ghost"], "clipboard-only-secret")

        let cleanedSingle = await wm.cleanAgentSpace(session: "worker", all: false)
        XCTAssertEqual(cleanedSingle, ["worker"])
        XCTAssertNil(wm.agentPeekMotion[.bgSession("worker")], "single bg clean must remove agentPeekMotion entry")

        let cleanedAll = await wm.cleanAgentSpace(session: nil, all: true)
        XCTAssertEqual(cleanedAll, ["ghost"])
        XCTAssertTrue(wm.agentClipboards.isEmpty, "bg clean --all must purge clipboard-only sessions")
        XCTAssertTrue(wm.desk.agentSpaces.isEmpty)
    }
}
