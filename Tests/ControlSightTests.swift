import XCTest

final class ControlSightTests: XCTestCase {
    private func req(_ method: String, _ target: String, peer: String?, auth: String? = nil, headers: [String: String] = [:]) -> HTTPRequest {
        var h = headers
        if let auth { h["authorization"] = auth }
        return HTTPRequest(method: method, target: target, headers: h, body: Data(), peer: peer)
    }
    private let ok: @Sendable (ControlCommand) async -> [String: Any] = { _ in ["ok": true] }
    private let state: @Sendable () async -> ControlSightState? = {
        ControlSightState(host: "tablet", locked: false, active: 2,
                          monitors: [.init(name: "ipad", width: 2752, height: 2064, scale: 2, focused: true, workspace: 2)],
                          spaces: [.init(id: 1, monitor: "ipad", windows: [.init(kind: "web", title: "Docs", id: "A", isPrivate: false),
                                                                          .init(kind: "notes", title: "Diary - secret", id: "B", isPrivate: true)]),
                                   .init(id: 2, monitor: "ipad", windows: []),
                                   .init(id: 3, monitor: "ipad", windows: [])])
    }
    private let screen: @Sendable (ControlScreenQuery) async -> ControlSightResult = { q in
        .image(data: Data([1, 2]), mime: "image/png", workspace: q.tab ?? 2, mode: q.window == nil ? .monitor : .window, width: 100, height: 50)
    }

    func testPeerGuardUsesOnlyTheSocketAddress() {
        for good in ["127.0.0.1", "127.8.9.1", "::1", "::ffff:127.0.0.1", "100.64.0.1", "100.127.255.254", "::ffff:100.100.1.2",
                     "fd7a:115c:a1e0::1", "fd7a:115c:a1e0:ab12::42", "[::1]"] {
            XCTAssertTrue(ControlPeer.isLoopbackOrMesh(good), good)
        }
        for bad in [nil, "", "192.168.1.20", "10.0.0.5", "8.8.8.8", "100.63.255.255", "100.128.0.1", "::ffff:192.168.1.2",
                    "fd7a:115c:a1e1::1", "fe80::1", "2001:db8::1", "localhost", "127.0.0.1, 8.8.8.8"] {
            XCTAssertFalse(ControlPeer.isLoopbackOrMesh(bad), String(describing: bad))
        }
        XCTAssertTrue(ControlPeer.isBrowserOrRelayed(["origin": "http://x"]))
        XCTAssertTrue(ControlPeer.isBrowserOrRelayed(["Referer": "http://x"]))
        XCTAssertTrue(ControlPeer.isBrowserOrRelayed(["sec-fetch-mode": "cors"]))
        XCTAssertTrue(ControlPeer.isBrowserOrRelayed(["tailscale-funnel-request": "?1"]))
        XCTAssertFalse(ControlPeer.isBrowserOrRelayed(["accept": "*/*", "x-forwarded-for": "127.0.0.1"]))
    }

    func testMeshReadsAreOffByDefault() async {
        let router = ControlRouter(config: ControlConfig(enabled: true, token: "tok"))
        let r = await router.handle(req("GET", "/v1/state", peer: "127.0.0.1"), state: state, screen: screen, execute: ok)
        XCTAssertEqual(r.status, 401)
        let withToken = await router.handle(req("GET", "/v1/state", peer: "8.8.8.8", auth: "Bearer tok"), state: state, screen: screen, execute: ok)
        XCTAssertEqual(withToken.status, 200, "the token still opens the reads from anywhere")
        XCTAssertFalse(ControlConfig(enabled: true, token: nil).isEnabled)
        XCTAssertTrue(ControlConfig(enabled: true, token: nil, allowMeshReadOnly: true).isEnabled)
        XCTAssertFalse(ControlConfig(enabled: nil, token: "t", allowMeshReadOnly: true).isEnabled)
    }

    func testMeshReadOnlyGuard() async {
        let router = ControlRouter(config: ControlConfig(enabled: true, token: "tok", allowMeshReadOnly: true), host: "tablet")
        func status(_ r: HTTPRequest) async -> Int { await router.handle(r, state: state, screen: screen, execute: ok).status }
        for peer in ["127.0.0.1", "::1", "100.64.3.4", "fd7a:115c:a1e0::1"] {
            let s1 = await status(req("GET", "/v1/state", peer: peer)); XCTAssertEqual(s1, 200, peer)
            let s2 = await status(req("GET", "/v1/screen", peer: peer)); XCTAssertEqual(s2, 200, peer)
        }
        for peer in ["192.168.4.9", "203.0.113.7", nil] as [String?] {
            let s = await status(req("GET", "/v1/state", peer: peer)); XCTAssertEqual(s, 403, String(describing: peer))
        }
        let forwarded = await status(req("GET", "/v1/state", peer: "192.168.4.9", headers: ["x-forwarded-for": "127.0.0.1"]))
        XCTAssertEqual(forwarded, 403, "X-Forwarded-For is never read")
        for header in ["origin", "referer", "sec-fetch-site", "tailscale-funnel-request"] {
            let r = await router.handle(req("GET", "/v1/screen", peer: "127.0.0.1", headers: [header: "1"]), state: state, screen: screen, execute: ok)
            XCTAssertEqual(r.status, 403, header)
            XCTAssertEqual((try? JSONSerialization.jsonObject(with: r.body)) as? [String: AnyHashable], ["ok": false, "error": "forbidden"])
        }
        // Everything else still needs the token, even from loopback.
        let cmd = await router.handle(HTTPRequest(method: "POST", target: "/v1/command", headers: [:], body: Data(#"{"cmd":"wake"}"#.utf8), peer: "127.0.0.1"),
                                      execute: ok)
        XCTAssertEqual(cmd.status, 401)
        let s3 = await status(req("GET", "/v1/status", peer: "127.0.0.1")); XCTAssertEqual(s3, 401)
        let s4 = await status(req("GET", "/v1/screenshot", peer: "::1")); XCTAssertEqual(s4, 200, "the screenshot alias is a keyless read too")
        let s5 = await status(req("POST", "/v1/state", peer: "::1")); XCTAssertEqual(s5, 401)
    }

    func testMeshWithoutTokenServesOnlyTheReads() async {
        let router = ControlRouter(config: ControlConfig(enabled: true, token: "", allowMeshReadOnly: true))
        let read = await router.handle(req("GET", "/v1/state", peer: "127.0.0.1"), state: state, screen: screen, execute: ok)
        XCTAssertEqual(read.status, 200)
        let cmd = await router.handle(req("GET", "/v1/status", peer: "127.0.0.1", auth: "Bearer "), execute: ok)
        XCTAssertEqual(cmd.status, 401, "an empty token never authenticates")
    }

    func testStateSchemaHidesPrivateTitles() async throws {
        let router = ControlRouter(config: ControlConfig(enabled: true, token: "tok", allowMeshReadOnly: true))
        let r = await router.handle(req("GET", "/v1/state", peer: "127.0.0.1"), state: state, screen: screen, execute: ok)
        let o = try XCTUnwrap(JSONSerialization.jsonObject(with: r.body) as? [String: Any])
        XCTAssertEqual(o["ok"] as? Bool, true)
        XCTAssertEqual(o["compositor"] as? String, "opad")
        XCTAssertEqual(o["host"] as? String, "tablet")
        XCTAssertEqual(o["active_workspace"] as? Int, 2)
        XCTAssertEqual(o["locked"] as? Bool, false)
        let monitor = try XCTUnwrap((o["monitors"] as? [[String: Any]])?.first)
        XCTAssertEqual(monitor["name"] as? String, "ipad")
        XCTAssertEqual(monitor["workspace"] as? Int, 2)
        let spaces = try XCTUnwrap(o["workspaces"] as? [[String: Any]])
        XCTAssertEqual(spaces.map { $0["id"] as? Int }, [1, 2], "workspaces with windows plus the active one, by id")
        XCTAssertEqual(spaces.map { $0["visible"] as? Bool }, [false, true])
        let windows = try XCTUnwrap(spaces[0]["windows"] as? [[String: Any]])
        let legacy = windows.map { w in ["class", "title", "address"].reduce(into: [String: String]()) { $0[$1] = w[$1] as? String } }
        XCTAssertEqual(legacy[0], ["class": "web", "title": "Docs", "address": "A"], "the original keys stay as they were")
        XCTAssertEqual(legacy[1], ["class": "notes", "title": "", "address": "B"])
        XCTAssertFalse(String(decoding: r.body, as: UTF8.self).contains("secret"))
    }

    func testScreenQueryParsing() {
        XCTAssertEqual(try ControlScreenQuery.parse("").get(), ControlScreenQuery())
        let q = try? ControlScreenQuery.parse("workspace=3&window=Docs%20tab&max_width=0&format=JPG").get()
        XCTAssertEqual(q?.tab, 3); XCTAssertEqual(q?.window, "Docs tab"); XCTAssertEqual(q?.maxWidth, 0); XCTAssertEqual(q?.format, .jpeg)
        XCTAssertEqual(try? ControlScreenQuery.parse("tab=2").get().tab, 2)
        for bad in ["tab=x", "tab=1.5", "workspace=", "max_width=-1", "max_width=wide", "format=gif"] {
            if case .success = ControlScreenQuery.parse(bad) { XCTFail(bad) }
        }
        var w = ControlScreenQuery()
        XCTAssertEqual(w.fitted(width: 2752, height: 2064).width, 1920)
        XCTAssertEqual(w.fitted(width: 2752, height: 2064).height, 1440)
        XCTAssertEqual(w.fitted(width: 800, height: 600).width, 800, "never upscaled")
        w.maxWidth = 0
        XCTAssertEqual(w.fitted(width: 2752, height: 2064).width, 2752)
        XCTAssertEqual(ControlScreenQuery().resolved(pngBytes: 700 * 1024), .png)
        XCTAssertEqual(ControlScreenQuery().resolved(pngBytes: 700 * 1024 + 1), .jpeg)
        XCTAssertEqual(ControlScreenQuery(format: .png).resolved(pngBytes: 9_000_000), .png)
    }

    func testScreenRoutesAndHeaders() async throws {
        let router = ControlRouter(config: ControlConfig(enabled: true, token: "tok", allowMeshReadOnly: true), host: "tablet\nX-Evil: 1")
        let bad = await router.handle(req("GET", "/v1/screen?max_width=-5", peer: "::1"), state: state, screen: screen, execute: ok)
        XCTAssertEqual(bad.status, 400)
        let r = await router.handle(req("GET", "/v1/screen?tab=3", peer: "::1"), state: state, screen: screen, execute: ok)
        XCTAssertEqual(r.status, 200)
        XCTAssertEqual(r.headers["Content-Type"], "image/png")
        XCTAssertEqual(r.headers["X-OPad-Workspace"], "3")
        XCTAssertEqual(r.headers["X-OPad-Mode"], "monitor")
        XCTAssertEqual(r.headers["X-OPad-Size"], "100x50")
        XCTAssertEqual(r.headers["X-OPad-Host"], "tabletX-Evil: 1", "no line breaks in a header")
        let missing = ControlSightResult.notFound("no workspace 9", hint: [1, 2, 3]).response(host: "t")
        XCTAssertEqual(missing.status, 404)
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: missing.body) as? [String: Any])
        XCTAssertEqual(body["hint"] as? [Int], [1, 2, 3])
        XCTAssertEqual(ControlSightResult.locked.response(host: "t").status, 423)
        XCTAssertTrue(ControlSightResult.locked.response(host: "t").body.count < 64, "no pixels when locked")
        XCTAssertEqual(ControlSightResult.privateWindow.response(host: "t").status, 403)
    }

    func testSOMMappingScalesViewportOffsetsURLBarAndOccludesBehindFloatingTiles() throws {
        // 1. Zoomed / non-1:1 viewport scaling (e.g. 1.28x zoom: viewportW=1000 rendered into 1280x800 bg stage)
        let bgWebFrame = CGRect(x: 0, y: 0, width: 1280, height: 800)
        let loginCSS = CGRect(x: 890, y: 10, width: 40, height: 18)
        let mappedBg = try XCTUnwrap(ControlSightSOM.mapWebBox(
            box: loginCSS, viewportWidth: 1000, viewportHeight: 625, webFrame: bgWebFrame
        ))
        XCTAssertEqual(mappedBg.minX, 890 * 1.28, accuracy: 0.5)
        XCTAssertEqual(mappedBg.minY, 10 * 1.28, accuracy: 0.5)
        XCTAssertEqual(mappedBg.width, 40 * 1.28, accuracy: 0.5)
        XCTAssertEqual(mappedBg.height, 18 * 1.28, accuracy: 0.5)

        // 2. Live half-screen web tile below URL bar (minY=84) with 980px mobile viewport scaled to 680pt
        let liveWebFrame = CGRect(x: 10, y: 84, width: 680, height: 820)
        let linkCSS = CGRect(x: 490, y: 100, width: 98, height: 24)
        let mappedLive = try XCTUnwrap(ControlSightSOM.mapWebBox(
            box: linkCSS, viewportWidth: 980, viewportHeight: 1180, webFrame: liveWebFrame
        ))
        let scaleX = 680.0 / 980.0
        let scaleY = 820.0 / 1180.0
        XCTAssertEqual(mappedLive.minX, 10 + 490 * scaleX, accuracy: 0.5)
        XCTAssertEqual(mappedLive.minY, 84 + 100 * scaleY, accuracy: 0.5)
        XCTAssertEqual(mappedLive.width, 98 * scaleX, accuracy: 0.5)

        // 3. Visual viewport offset + offscreen rejection
        let offscreen = ControlSightSOM.mapWebBox(
            box: CGRect(x: 10, y: -200, width: 80, height: 20),
            viewportWidth: 1000, viewportHeight: 625, webFrame: bgWebFrame
        )
        XCTAssertNil(offscreen)

        // 4. Floating window occlusion (floating Calculator z=20 over tiled Browser z=0)
        let floatingCalc = CGRect(x: 400, y: 200, width: 320, height: 420)
        let layers: [(id: String, frame: CGRect, z: Int)] = [
            (id: "browser", frame: CGRect(x: 0, y: 0, width: 700, height: 900), z: 0),
            (id: "calc", frame: floatingCalc, z: 20)
        ]
        let visibleMark = ControlSightMark(ref: 1, rect: CGRect(x: 40, y: 220, width: 120, height: 24), role: "link", label: "Visible", tileId: "browser")
        let coveredMark = ControlSightMark(ref: 2, rect: CGRect(x: 450, y: 300, width: 120, height: 24), role: "link", label: "Under Calc", tileId: "browser")
        let kept = ControlSightSOM.filterOccluded([visibleMark, coveredMark], atZ: 0, tileLayers: layers, excludingTileID: "browser")
        XCTAssertEqual(kept.map(\.ref), [1])

        // 5. X-OPad-Refs header includes both box AND cx/cy center coords
        let header = try XCTUnwrap(ControlSightMark.encodeRefsHeader([visibleMark]))
        let decoded = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(header.utf8)) as? [[String: Any]])
        XCTAssertEqual(decoded.count, 1)
        XCTAssertEqual(decoded[0]["cx"] as? Int, 100)
        XCTAssertEqual(decoded[0]["cy"] as? Int, 232)
        XCTAssertEqual(decoded[0]["box"] as? [Int], [40, 220, 120, 24])
    }
}
