import XCTest

final class ControlAPITests: XCTestCase {
    private func req(_ method: String, _ path: String, body: String = "", auth: String? = "Bearer tok") -> HTTPRequest {
        HTTPRequest(method: method, target: path, headers: auth.map { ["authorization": $0] } ?? [:], body: Data(body.utf8))
    }
    private let router = ControlRouter(config: ControlConfig(enabled: true, token: "tok"))

    func testHotReloadSwapsRouterInsteadOfRebinding() {
        let on = ControlConfig(enabled: true, port: 8491, token: "t", allowMeshReadOnly: false)
        var mesh = on; mesh.allowMeshReadOnly = true
        var token = on; token.token = "u"
        var moved = on; moved.port = 8492
        var off = on; off.enabled = false
        XCTAssertEqual(ControlConfig.listenerChange(from: on, to: mesh, listening: true), .swapRouter)
        XCTAssertEqual(ControlConfig.listenerChange(from: on, to: token, listening: true), .swapRouter)
        XCTAssertEqual(ControlConfig.listenerChange(from: on, to: on, listening: true), .none)
        XCTAssertEqual(ControlConfig.listenerChange(from: on, to: moved, listening: true), .start)
        XCTAssertEqual(ControlConfig.listenerChange(from: on, to: off, listening: true), .stop)
        XCTAssertEqual(ControlConfig.listenerChange(from: off, to: off, listening: false), .none)
        XCTAssertEqual(ControlConfig.listenerChange(from: off, to: on, listening: false), .start)
        XCTAssertEqual(ControlConfig.listenerChange(from: on, to: mesh, listening: false), .start)
    }

    func testParseAllCommands() {
        func p(_ s: String) -> ControlCommand? { try? ControlCommand.parse(Data(s.utf8)).get() }
        XCTAssertEqual(p(#"{"cmd":"status"}"#), .status)
        XCTAssertEqual(p(#"{"cmd":"switchWorkspace","index":4}"#), .switchWorkspace(4))
        XCTAssertEqual(p(#"{"cmd":"openURL","url":"https://example.com"}"#), .openURL("https://example.com"))
        XCTAssertEqual(p(#"{"cmd":"openWebApp","name":"HEY"}"#), .openWebApp("HEY"))
        XCTAssertEqual(p(#"{"cmd":"openTerminal"}"#), .openTerminal(host: nil))
        XCTAssertEqual(p(#"{"cmd":"openTerminal","host":"box"}"#), .openTerminal(host: "box"))
        XCTAssertEqual(p(#"{"cmd":"sendText","text":"ls\n"}"#), .sendText("ls\n"))
        XCTAssertEqual(p(#"{"cmd":"toast","text":"hi"}"#), .toast("hi"))
        XCTAssertEqual(p(#"{"cmd":"runPaletteAction","action":"cycle-wallpaper"}"#), .runPaletteAction("cycle-wallpaper"))
        XCTAssertEqual(p(#"{"cmd":"wake"}"#), .wake)
    }
    func testParseRejectsBadInput() {
        func e(_ s: String) -> ControlParseError? { if case .failure(let x) = ControlCommand.parse(Data(s.utf8)) { return x }; return nil }
        XCTAssertEqual(e("nope"), .notJSON)
        XCTAssertEqual(e(#"{"cmd":"reboot"}"#), .unknownCommand("reboot"))
        XCTAssertEqual(e(#"{"cmd":"switchWorkspace","index":10}"#), .badValue("index"))
        XCTAssertEqual(e(#"{"cmd":"switchWorkspace"}"#), .missing("index"))
        XCTAssertEqual(e(#"{"cmd":"openURL","url":"file:///etc/passwd"}"#), .badValue("url"))
        XCTAssertEqual(e(#"{"cmd":"openURL","url":"javascript:alert(1)"}"#), .badValue("url"))
        XCTAssertEqual(e(#"{"cmd":"sendText","text":""}"#), .missing("text"))
    }
    func testAuthRequiredAndRouting() async {
        let ok: @Sendable (ControlCommand) async -> [String: Any] = { _ in ["ok": true] }
        var r = await router.handle(req("GET", "/v1/status", auth: nil), execute: ok); XCTAssertEqual(r.status, 401)
        r = await router.handle(req("GET", "/v1/status", auth: "Bearer wrong"), execute: ok); XCTAssertEqual(r.status, 401)
        r = await router.handle(req("GET", "/v1/status"), execute: ok); XCTAssertEqual(r.status, 200)
        r = await router.handle(req("POST", "/v1/command", body: #"{"cmd":"toast","text":"x"}"#), execute: ok); XCTAssertEqual(r.status, 200)
        r = await router.handle(req("POST", "/v1/command", body: "{"), execute: ok); XCTAssertEqual(r.status, 400)
        r = await router.handle(req("GET", "/v1/command"), execute: ok); XCTAssertEqual(r.status, 405)
        r = await router.handle(req("GET", "/x"), execute: ok); XCTAssertEqual(r.status, 404)
        let none = ControlRouter(config: ControlConfig(enabled: true, token: nil))
        r = await none.handle(req("GET", "/v1/status", auth: "Bearer "), execute: ok); XCTAssertEqual(r.status, 401)
    }
    func testScreenshotNeedsTokenAndReturnsPNG() async {
        let png = Data([0x89, 0x50, 0x4E, 0x47])
        let ok: @Sendable (ControlCommand) async -> [String: Any] = { _ in ["ok": true] }
        var r = await router.handle(req("GET", "/v1/screenshot", auth: nil), screenshot: { png }, execute: ok)
        XCTAssertEqual(r.status, 401)
        r = await router.handle(req("GET", "/v1/screenshot"), screenshot: { png }, execute: ok)
        XCTAssertEqual(r.status, 200); XCTAssertEqual(r.headers["Content-Type"], "image/png"); XCTAssertEqual(r.body, png)
        r = await router.handle(req("GET", "/v1/screenshot"), screenshot: { nil }, execute: ok)
        XCTAssertEqual(r.status, 503)
        r = await router.handle(req("POST", "/v1/screenshot"), screenshot: { png }, execute: ok)
        XCTAssertEqual(r.status, 405)
    }
    func testExecutorFailureIs422() async {
        let r = await router.handle(req("POST", "/v1/command", body: #"{"cmd":"sendText","text":"x"}"#)) { _ in ["ok": false, "error": "focused tile is not a terminal"] }
        XCTAssertEqual(r.status, 422)
    }
    func testNeedsTokenToEnable() { XCTAssertFalse(ControlConfig(enabled: true).isEnabled); XCTAssertTrue(ControlConfig(enabled: true, token: "t").isEnabled) }
}
