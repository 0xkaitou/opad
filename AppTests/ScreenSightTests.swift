import SwiftUI
import XCTest
@testable import OPad

/// Screen Sight through the real shell: a config PUT turns on the tokenless mesh reads, `GET /v1/state` and
/// `GET /v1/screen` answer over loopback HTTP with the right headers, private tiles stay black and nameless,
/// a lock gives no pixels, and a tile made private while a picture is being encoded never goes out unmasked
/// (neither over HTTP nor any other reader).
@MainActor final class ScreenSightTests: XCTestCase {
    private var dir: URL!
    private var sight: ShellSight { ShellSight.shared }

    override func setUp() {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    override func tearDown() {
        ShellSight.afterEncodeForTests = nil
        ShellSight.shared.managerForTests = nil
        try? FileManager.default.removeItem(at: dir)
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

    private func put(_ body: String, into wm: WindowManager) -> Int {
        let router = FileServerController.router(roots: [("Documents", dir)], token: "t") { [weak wm] in wm?.reloadConfigFromDisk() }
        let raw = "PUT /Documents/\(Config.fileName) HTTP/1.1\r\nAuthorization: Bearer t\r\nContent-Length: \(body.utf8.count)\r\n\r\n\(body)"
        guard case .request(let req, _) = HTTPRequest.parse(Data(raw.utf8)) else { XCTFail("parse"); return 0 }
        return router.handle(req).status
    }

    private func wait(_ what: String, timeout: TimeInterval = 8, _ condition: () -> Bool) async {
        let end = Date().addingTimeInterval(timeout)
        while !condition() && Date() < end { try? await Task.sleep(nanoseconds: 50_000_000) }
        XCTAssertTrue(condition(), "timed out waiting for \(what)")
    }

    private func get(_ port: UInt16, _ path: String, method: String = "GET", headers: [String: String] = [:]) async throws -> (Int, [String: String], Data) {
        var req = URLRequest(url: URL(string: "http://127.0.0.1:\(port)\(path)")!, timeoutInterval: 20)
        req.httpMethod = method
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        if method == "POST" { req.httpBody = Data(#"{"cmd":"wake"}"#.utf8) }
        let (data, response) = try await URLSession(configuration: .ephemeral).data(for: req)
        let http = try XCTUnwrap(response as? HTTPURLResponse)
        var out: [String: String] = [:]
        for (k, v) in http.allHeaderFields { out[String(describing: k)] = String(describing: v) }
        return (http.statusCode, out, data)
    }

    /// RGBA, one pixel per point of `size`.
    private func brightness(_ image: UIImage, size: CGSize, in rect: CGRect) -> Double {
        let w = Int(size.width), h = Int(size.height)
        var px = [UInt8](repeating: 0, count: w * h * 4)
        let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.translateBy(x: 0, y: CGFloat(h)); ctx.scaleBy(x: 1, y: -1)
        UIGraphicsPushContext(ctx); image.draw(in: CGRect(x: 0, y: 0, width: w, height: h)); UIGraphicsPopContext()
        var sum = 0.0, n = 0.0
        for y in max(0, Int(rect.minY))..<min(h, Int(rect.maxY)) { for x in max(0, Int(rect.minX))..<min(w, Int(rect.maxX)) {
            let i = (y * w + x) * 4
            sum += Double(px[i]) + Double(px[i + 1]) + Double(px[i + 2]); n += 3
        } }
        return n > 0 ? sum / n : 0
    }

    func testMeshReadsOverLoopbackHTTP() async throws {
        let wm = WindowManager(storage: dir)
        sight.attach(wm); sight.managerForTests = wm
        wm.desk.current = Workspace()
        let open = try XCTUnwrap(wm.open(.terminal))
        let hidden = try XCTUnwrap(wm.open(.notes))
        wm.run("tile-private")
        XCTAssertTrue(wm.desk.current.root?.tiles.first { $0.id == hidden }?.isPrivate == true)
        let window = try mount(wm)
        defer { window.isHidden = true }
        let port = UInt16.random(in: 30000...40000)
        XCTAssertEqual(put(#"{"control":{"enabled":true,"port":\#(port),"allowMeshReadOnly":true}}"#, into: wm), 201)
        await wait("control server up") { wm.config.control?.allowMeshReadOnly == true && wm.control.isReady }

        // State: the tree, the private tile nameless.
        let (status, _, body) = try await get(port, "/v1/state")
        XCTAssertEqual(status, 200)
        let state = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
        XCTAssertEqual(state["compositor"] as? String, "opad")
        XCTAssertEqual(state["active_workspace"] as? Int, wm.desk.active + 1)
        let front = try XCTUnwrap((state["workspaces"] as? [[String: Any]])?.first { $0["visible"] as? Bool == true })
        let windows = try XCTUnwrap(front["windows"] as? [[String: Any]])
            .map { w in ["class", "title", "address"].reduce(into: [String: String]()) { $0[$1] = w[$1] as? String } }
        XCTAssertEqual(Set(windows.compactMap { $0["address"] }), [open.uuidString, hidden.uuidString])
        XCTAssertEqual(windows.first { $0["address"] == hidden.uuidString }?["title"], "")
        XCTAssertEqual(windows.first { $0["address"] == hidden.uuidString }?["class"], "notes")
        XCTAssertEqual((state["monitors"] as? [[String: Any]])?.first?["name"] as? String, "ipad")

        // Screen: the front workspace, as PNG, with its headers.
        let (s1, h1, png) = try await get(port, "/v1/screen?max_width=0&format=png")
        XCTAssertEqual(s1, 200)
        XCTAssertEqual(Array(png.prefix(4)), [0x89, 0x50, 0x4E, 0x47])
        XCTAssertEqual(h1["X-OPad-Mode"], "monitor")
        XCTAssertEqual(h1["X-OPad-Workspace"], String(wm.desk.active + 1))
        XCTAssertEqual(h1["X-OPad-Host"], ControlSightResult.headerSafe(UIDevice.current.name))
        let image = try XCTUnwrap(UIImage(data: png))
        XCTAssertEqual(h1["X-OPad-Size"], "\(Int(image.size.width))x\(Int(image.size.height))")
        let masks = ShellSight.privateRects(wm: wm, index: wm.desk.active, in: window).map { $0.intersection(window.bounds) }
        XCTAssertFalse(masks.isEmpty)
        XCTAssertLessThan(brightness(image, size: window.bounds.size, in: masks[0].insetBy(dx: 40, dy: 60)), 1, "the private tile is black")
        XCTAssertGreaterThan(brightness(image, size: window.bounds.size, in: window.bounds), 10, "the rest shows")

        // Width cap and JPEG; X-OPad-Size stays the full size.
        let (s2, h2, small) = try await get(port, "/v1/screen?max_width=300&format=jpeg")
        XCTAssertEqual(s2, 200)
        XCTAssertEqual(h2["Content-Type"], "image/jpeg")
        XCTAssertEqual(Array(small.prefix(2)), [0xFF, 0xD8])
        XCTAssertEqual(UIImage(data: small)?.cgImage?.width, 300)
        XCTAssertEqual(h2["X-OPad-Size"], h1["X-OPad-Size"])

        // A window: the public one is cut out; the private one is refused.
        let (s3, h3, cut) = try await get(port, "/v1/screen?window=\(open.uuidString)&max_width=0")
        XCTAssertEqual(s3, 200)
        XCTAssertEqual(h3["X-OPad-Mode"], "window")
        XCTAssertLessThan(UIImage(data: cut)?.cgImage?.width ?? .max, image.cgImage?.width ?? 0)
        let (s4, _, _) = try await get(port, "/v1/screen?window=\(hidden.uuidString)")
        XCTAssertEqual(s4, 403)
        let (s4b, _, _) = try await get(port, "/v1/screen?window=Diary")
        XCTAssertEqual(s4b, 404, "a private title is never matched")

        // Another workspace is composited; bad and unknown tabs.
        let (s5, h5, _) = try await get(port, "/v1/screen?tab=9")
        XCTAssertEqual(s5, 200)
        XCTAssertEqual(h5["X-OPad-Mode"], "workspace-composite")
        XCTAssertEqual(h5["X-OPad-Workspace"], "9")
        let (s6, _, missing) = try await get(port, "/v1/screen?workspace=99")
        XCTAssertEqual(s6, 404)
        let hint = (try? JSONSerialization.jsonObject(with: missing) as? [String: Any])?["hint"] as? [Int]
        XCTAssertEqual(hint, Array(1...wm.desk.spaces.count))
        let (s7, _, _) = try await get(port, "/v1/screen?tab=two")
        XCTAssertEqual(s7, 400)

        // Browsers and the command routes are refused without the token.
        let (s8, _, _) = try await get(port, "/v1/state", headers: ["Origin": "http://example.com"])
        XCTAssertEqual(s8, 403)
        let (s9, _, _) = try await get(port, "/v1/command", method: "POST")
        XCTAssertEqual(s9, 401)
        let (s10, _, _) = try await get(port, "/v1/state", headers: ["X-Forwarded-For": "8.8.8.8"])
        XCTAssertEqual(s10, 200, "the socket peer decides, not a header")

        // Locked: no pixels.
        wm.lock.lock()
        let (s11, _, lockedBody) = try await get(port, "/v1/screen")
        XCTAssertEqual(s11, 423)
        XCTAssertEqual((try? JSONSerialization.jsonObject(with: lockedBody) as? [String: AnyHashable]), ["ok": false, "error": "locked"])

        XCTAssertTrue([201, 204].contains(put(#"{"dock":{"position":"left"}}"#, into: wm)))
        await wait("control server down") { !wm.control.isReady }
    }

    /// r24o P0-1: a tile made private while the picture is being masked and encoded off the main thread.
    func testATileMadePrivateDuringTheEncodeNeverGoesOutUnmasked() async throws {
        let wm = WindowManager(storage: dir)
        sight.attach(wm); sight.managerForTests = wm
        wm.desk.current = Workspace()
        _ = try XCTUnwrap(wm.open(.terminal))
        let secret = try XCTUnwrap(wm.open(.notes))
        let window = try mount(wm)
        defer { window.isHidden = true }
        var flips = 0
        ShellSight.afterEncodeForTests = {
            flips += 1
            if flips == 1 { wm.run("tile-private") }   // the focused notes tile goes private mid-encode
        }
        // HTTP: the picture is retaken with the new mask.
        let result = await sight.sight(ControlScreenQuery(maxWidth: 0, format: .png))
        XCTAssertEqual(flips, 2, "the first picture was thrown away")
        guard case let .image(data, _, _, mode, _, _, _) = result else { return XCTFail("\(result)") }
        XCTAssertEqual(mode, .monitor)
        XCTAssertTrue(wm.desk.current.root?.tiles.first { $0.id == secret }?.isPrivate == true)
        let masks = ShellSight.privateRects(wm: wm, index: wm.desk.active, in: window).map { $0.intersection(window.bounds) }
        let image = try XCTUnwrap(UIImage(data: data))
        XCTAssertLessThan(brightness(image, size: window.bounds.size, in: masks[0].insetBy(dx: 40, dy: 60)), 1)

    }

    func testAutoTurnsLargePicturesIntoJPEG() throws {
        var rng = SystemRandomNumberGenerator()
        let noise = UIGraphicsImageRenderer(size: CGSize(width: 1400, height: 1400), format: {
            let f = UIGraphicsImageRendererFormat(); f.scale = 1; return f
        }()).image { ctx in
            for y in stride(from: 0, to: 1400, by: 2) { for x in stride(from: 0, to: 1400, by: 2) {
                UIColor(red: .random(in: 0...1, using: &rng), green: .random(in: 0...1, using: &rng), blue: .random(in: 0...1, using: &rng), alpha: 1).setFill()
                ctx.fill(CGRect(x: x, y: y, width: 2, height: 2))
            } }
        }
        let auto = try XCTUnwrap(ShellSight.encodeSight(noise, crop: nil, query: ControlScreenQuery(maxWidth: 0)))
        XCTAssertEqual(auto.mime, "image/jpeg", "a PNG over 700 KB goes as JPEG")
        let png = try XCTUnwrap(ShellSight.encodeSight(noise, crop: nil, query: ControlScreenQuery(maxWidth: 0, format: .png)))
        XCTAssertEqual(png.mime, "image/png")
        XCTAssertGreaterThan(png.data.count, ControlScreenQuery.autoJPEGThreshold)
        let flat = UIGraphicsImageRenderer(size: CGSize(width: 1400, height: 1400)).image { ctx in UIColor.gray.setFill(); ctx.fill(CGRect(x: 0, y: 0, width: 1400, height: 1400)) }
        XCTAssertEqual(ShellSight.encodeSight(flat, crop: nil, query: ControlScreenQuery())?.mime, "image/png", "small stays PNG")
        let cut = try XCTUnwrap(ShellSight.encodeSight(noise, crop: CGRect(x: 0, y: 0, width: 450, height: 300), query: ControlScreenQuery(maxWidth: 100, format: .png)))
        XCTAssertEqual(cut.width, 450); XCTAssertEqual(cut.height, 300)
        XCTAssertEqual(UIImage(data: cut.data)?.cgImage?.width, 100)
        XCTAssertEqual(UIImage(data: cut.data)?.cgImage?.height, 67)
    }
}
