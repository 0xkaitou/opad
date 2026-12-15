import XCTest

/// Pure Foundation tests for OPad Use (Control API v2):
/// capabilities, method-scoped settings/themes auth, strict settings validation,
/// allowlisted actions, extended tile ops, terminal key byte mapping, and web scroll/press.
final class ControlUseTests: XCTestCase {
    private func req(_ method: String, _ target: String, peer: String? = "127.0.0.1",
                     auth: String? = nil, headers: [String: String] = [:], body: String = "") -> HTTPRequest {
        var h = headers
        if let auth { h["authorization"] = auth }
        return HTTPRequest(method: method, target: target, headers: h, body: Data(body.utf8), peer: peer)
    }

    private func json(_ res: HTTPResponse) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: res.body)) as? [String: Any] ?? [:]
    }

    private let okCmd: @Sendable (ControlCommand) async -> [String: Any] = { _ in ["ok": true] }
    private let echoDrive: @Sendable (ControlAction) async -> ControlReply = { action in .ok(["parsed": "\(action)"]) }

    // MARK: - Capabilities (`GET /v1/capabilities`)

    func testCapabilitiesRouteSchemaAndReadAccess() async {
        let readRouter = ControlRouter(config: ControlConfig(enabled: true, allowMeshReadOnly: true))
        let res = await readRouter.handle(req("GET", "/v1/capabilities", peer: "100.64.1.9"), drive: echoDrive, execute: okCmd)
        XCTAssertEqual(res.status, 200)

        let body = json(res)
        XCTAssertEqual(body["ok"] as? Bool, true)
        XCTAssertEqual(body["version"] as? Int, 2)

        let routes = body["routes"] as? [[String: Any]] ?? []
        let paths = Set(routes.compactMap { $0["path"] as? String })
        for expected in ["/v1/capabilities", "/v1/settings", "/v1/themes", "/v1/action",
                         "/v1/tile/open", "/v1/tile/move", "/v1/tile/fullscreen", "/v1/tile/resize",
                         "/v1/terminal/input", "/v1/batch", "/v1/what", "/v1/web", "/v1/state"] {
            XCTAssertTrue(paths.contains(expected), "capabilities missing route \(expected)")
        }

        let settings = body["settings"] as? [String: Any] ?? [:]
        XCTAssertEqual(settings.count, ControlSettingKey.allCases.count)
        for forbidden in ["pin", "pinHash", "pinSalt", "password", "token", "privateKey", "cookies"] {
            XCTAssertNil(settings[forbidden], "secret key \(forbidden) must never appear in capabilities")
        }

        let actions = Set(body["actions"] as? [String] ?? [])
        XCTAssertEqual(actions.count, ControlShellAction.allCases.count)
        XCTAssertTrue(actions.contains("fullscreen"))
        XCTAssertTrue(actions.contains("panel:Omarchy Menu"))
        XCTAssertTrue(actions.contains("sync-pull"))

        let tileKinds = Set(body["tileKinds"] as? [String] ?? [])
        for kind in ["gameStream", "localLinux", "sketch", "gameVibes", "settings", "browser", "terminal"] {
            XCTAssertTrue(tileKinds.contains(kind), "missing tile kind \(kind)")
        }

        let terminalKeys = Set(body["terminalKeys"] as? [String] ?? [])
        XCTAssertEqual(terminalKeys.count, ControlTerminalKey.allCases.count)

        // Browser origin refused even on read route; external peer refused; POST rejected
        let origin = await readRouter.handle(req("GET", "/v1/capabilities", headers: ["Origin": "https://evil.example"]), drive: echoDrive, execute: okCmd)
        XCTAssertEqual(origin.status, 403)
        let outside = await readRouter.handle(req("GET", "/v1/capabilities", peer: "192.168.1.5"), drive: echoDrive, execute: okCmd)
        XCTAssertEqual(outside.status, 403)
        let postUnderRead = await readRouter.handle(req("POST", "/v1/capabilities"), drive: echoDrive, execute: okCmd)
        XCTAssertEqual(postUnderRead.status, 401)
    }

    // MARK: - Access Split (`GET` read vs `POST` drive)

    func testSettingsAndThemesAccessPolicy() async {
        let readOnly = ControlRouter(config: ControlConfig(enabled: true, allowMeshReadOnly: true))
        let getSettings = await readOnly.handle(req("GET", "/v1/settings", peer: "100.64.2.2"), drive: echoDrive, execute: okCmd)
        XCTAssertEqual(getSettings.status, 200)
        let getThemes = await readOnly.handle(req("GET", "/v1/themes", peer: "100.64.2.2"), drive: echoDrive, execute: okCmd)
        XCTAssertEqual(getThemes.status, 200)

        // Mutations strictly require drive access
        for (method, path, body) in [
            ("POST", "/v1/settings", #"{"stayAwake":true}"#),
            ("POST", "/v1/action", #"{"action":"wake"}"#),
            ("POST", "/v1/tile/move", #"{"workspace":2}"#),
            ("POST", "/v1/tile/fullscreen", #"{"toggle":true}"#),
            ("POST", "/v1/tile/resize", #"{"delta":0.1}"#),
            ("POST", "/v1/terminal/input", #"{"key":"enter"}"#),
        ] {
            let res = await readOnly.handle(req(method, path, body: body), drive: echoDrive, execute: okCmd)
            XCTAssertEqual(res.status, 401, "\(method) \(path) must require drive access")
        }

        let driveRouter = ControlRouter(config: ControlConfig(enabled: true, allowMeshDrive: true))
        let postSettings = await driveRouter.handle(req("POST", "/v1/settings", peer: "100.64.2.2", body: #"{"stayAwake":true}"#), drive: echoDrive, execute: okCmd)
        XCTAssertEqual(postSettings.status, 200)
        let badMethod = await driveRouter.handle(req("DELETE", "/v1/settings", peer: "100.64.2.2"), drive: echoDrive, execute: okCmd)
        XCTAssertEqual(badMethod.status, 405)
    }

    // MARK: - Settings Patch Validation

    func testSettingsPatchAcceptsAllSupportedSettingsAndClampsFontSize() {
        let payload: [String: Any] = [
            "screensaverIdleSeconds": 0,
            "stayAwake": true,
            "theme": "Kanagawa",
            "wallpaperIndex": 2,
            "animations": false,
            "showTileHeaders": true,
            "hostStats": false,
            "agentsPill": true,
            "doNotDisturb": true,
            "mogCapStyle": "mognet",
            "mogCapPalette": "ivalice",
            "superKey": "rightOption",
            "graveAsEscape": true,
            "dictationHotkey": "controlTap",
            "instantDictation": false,
            "focusFollowsPointer": true,
            "passOptionArrows": true,
            "allowRemoteClipboardWrite": false,
            "persistClipboard": true,
            "gpuTerminal": false,
            "predictiveEcho": true,
            "bellNotifications": true,
            "cleanupUploads": true,
            "terminalFontSize": 99,
            "adBlock": false,
            "popupAllowlist": ["https://Instagram.com/reel/1", "reddit.com"],
            "searchEngine": "kagi",
            "lockIdleSeconds": 300,
            "lockBiometric": false,
            "lockOnScreensaverWake": true,
            "lockOnReopen": "immediate",
            "dockBottomClearance": "lifted",
            "gameStreamBitrateMbps": 80,
            "gameStreamResolution": "1600p",
            "onDeviceLinuxKeepAlive": true,
            "onDeviceLinuxRamMB": 512,
            "defaultTerminalLocalLinux": true
        ]
        guard case let .success(patch) = ControlSettingsPatch.parse(payload) else {
            return XCTFail("Expected valid full settings patch")
        }
        XCTAssertEqual(patch.values.count, ControlSettingKey.allCases.count)
        XCTAssertEqual(patch.values[.terminalFontSize], .int(TerminalZoom.maxSize))
        XCTAssertEqual(patch.values[.gameStreamBitrateMbps], .int(80))
        XCTAssertEqual(patch.values[.gameStreamResolution], .string("1600p"))
        XCTAssertEqual(patch.values[.mogCapStyle], .string("mognet"))
        XCTAssertEqual(patch.values[.mogCapPalette], .string("ivalice"))
        XCTAssertEqual(patch.values[.popupAllowlist], .stringArray(["instagram.com", "reddit.com"]))

        // Lower font clamp
        guard case let .success(lowPatch) = ControlSettingsPatch.parse(["terminalFontSize": 3]) else {
            return XCTFail("Expected clamped lower font size")
        }
        XCTAssertEqual(lowPatch.values[.terminalFontSize], .int(TerminalZoom.minSize))
    }

    func testSettingsPatchRejectsUnknownSecretAndBadTypeKeysAtomically() async {
        let router = ControlRouter(config: ControlConfig(enabled: true, allowMeshDrive: true))
        let invalidBodies: [(String, String)] = [
            (#"{"stayAwake":true,"pin":"1234"}"#, "pin"),
            (#"{"pinHash":"deadbeef"}"#, "pinHash"),
            (#"{"unknownKey":true}"#, "unknownKey"),
            (#"{"stayAwake":1}"#, "stayAwake"),
            (#"{"screensaverIdleSeconds":true}"#, "screensaverIdleSeconds"),
            (#"{"screensaverIdleSeconds":-10}"#, "screensaverIdleSeconds"),
            (#"{"wallpaperIndex":-1}"#, "wallpaperIndex"),
            (#"{"lockIdleSeconds":-5}"#, "lockIdleSeconds"),
            (#"{"lockOnReopen":"bogus"}"#, "lockOnReopen"),
            (#"{"dockBottomClearance":"bogus"}"#, "dockBottomClearance"),
            (#"{"terminalFontSize":13.5}"#, "terminalFontSize"),
            (#"{"theme":"   "}"#, "theme"),
            (#"{"superKey":"meta"}"#, "superKey"),
            (#"{"dictationHotkey":"cmdSpace"}"#, "dictationHotkey"),
            (#"{"popupAllowlist":"tiktok.com"}"#, "popupAllowlist"),
            (#"{"popupAllowlist":["not a domain"]}"#, "popupAllowlist"),
            (#"{"searchEngine":"bing"}"#, "searchEngine"),
            (#"{"gameStreamBitrateMbps":40}"#, "gameStreamBitrateMbps"),
            (#"{"gameStreamResolution":"4k"}"#, "gameStreamResolution"),
            (#"{"mogCapStyle":"neon"}"#, "mogCapStyle"),
            (#"{"mogCapPalette":"rainbow"}"#, "mogCapPalette"),
        ]
        for (raw, badKey) in invalidBodies {
            let res = await router.handle(req("POST", "/v1/settings", body: raw), drive: echoDrive, execute: okCmd)
            XCTAssertEqual(res.status, 400, "Expected 400 for \(raw)")
            let err = json(res)["error"] as? String ?? ""
            XCTAssertTrue(err.contains(badKey), "Error '\(err)' should mention bad key '\(badKey)'")
        }
    }

    // MARK: - Actions (`POST /v1/action`)

    func testAllowlistedShellActionsParseAndRejectUnknown() {
        for action in ControlShellAction.allCases {
            let body = Data(#"{"action":"\#(action.rawValue)"}"#.utf8)
            XCTAssertEqual(ControlAction.parse(.action, query: "", body: body), .success(.shellAction(action)))
        }
        XCTAssertFalse(ControlShellAction.startScreensaver.countsAsActivity)
        XCTAssertFalse(ControlShellAction.lock.countsAsActivity)
        XCTAssertTrue(ControlShellAction.setupLock.countsAsActivity)
        XCTAssertTrue(ControlShellAction.wake.countsAsActivity)

        for bad in ["", "lock", "unlock", "panel:Secret", "rm -rf /"] {
            let body = Data(#"{"action":"\#(bad)"}"#.utf8)
            if case .success = ControlAction.parse(.action, query: "", body: body) {
                XCTFail("Action '\(bad)' must be rejected")
            }
        }
    }

    // MARK: - Extended Tile Control

    func testExtendedTileOpenMoveFullscreenResizeParsing() {
        // tile/open extended kinds
        if case let .success(.open(o)) = ControlAction.parse(.tileOpen, query: "", body: Data(#"{"kind":"gameStream","app":"steam","host":"rig","workspace":3}"#.utf8)) {
            XCTAssertEqual(o.kind, .gameStream)
            XCTAssertEqual(o.app, "steam")
            XCTAssertEqual(o.host, "rig")
            XCTAssertEqual(o.workspace, 3)
        } else { XCTFail("gameStream open failed") }

        if case .success = ControlAction.parse(.tileOpen, query: "", body: Data(#"{"kind":"gameStream","app":"invalid"}"#.utf8)) {
            XCTFail("invalid gameStream app should fail")
        }

        if case let .success(.open(o)) = ControlAction.parse(.tileOpen, query: "", body: Data(#"{"kind":"gameVibes","name":"snake"}"#.utf8)) {
            XCTAssertEqual(o.kind, .gameVibes)
            XCTAssertEqual(o.slug, "snake")
        } else { XCTFail("gameVibes open failed") }

        for kind in ["localLinux", "sketch", "settings"] {
            if case .failure(let e) = ControlAction.parse(.tileOpen, query: "", body: Data(#"{"kind":"\#(kind)"}"#.utf8)) {
                XCTFail("kind \(kind) failed: \(e.message)")
            }
        }

        // tile/move
        XCTAssertEqual(
            ControlAction.parse(.tileMove, query: "", body: Data(#"{"id":"abc","workspace":4}"#.utf8)),
            .success(.tileMove(id: "abc", workspace: 4))
        )
        if case .success = ControlAction.parse(.tileMove, query: "", body: Data(#"{"workspace":10}"#.utf8)) {
            XCTFail("workspace 10 must fail")
        }

        // tile/fullscreen
        XCTAssertEqual(
            ControlAction.parse(.tileFullscreen, query: "", body: Data(#"{}"#.utf8)),
            .success(.tileFullscreen(id: nil, fullscreen: nil, toggle: true))
        )
        XCTAssertEqual(
            ControlAction.parse(.tileFullscreen, query: "", body: Data(#"{"fullscreen":true}"#.utf8)),
            .success(.tileFullscreen(id: nil, fullscreen: true, toggle: false))
        )
        if case .success = ControlAction.parse(.tileFullscreen, query: "", body: Data(#"{"fullscreen":"yes"}"#.utf8)) {
            XCTFail("non-bool fullscreen must fail")
        }

        // tile/resize clamping [-0.4, 0.4]
        XCTAssertEqual(
            ControlAction.parse(.tileResize, query: "", body: Data(#"{"delta":0.9}"#.utf8)),
            .success(.tileResize(id: nil, delta: 0.4))
        )
        XCTAssertEqual(
            ControlAction.parse(.tileResize, query: "", body: Data(#"{"delta":-0.85}"#.utf8)),
            .success(.tileResize(id: nil, delta: -0.4))
        )
        if case .success = ControlAction.parse(.tileResize, query: "", body: Data(#"{"delta":0}"#.utf8)) {
            XCTFail("zero delta must fail")
        }
        if case .success = ControlAction.parse(.tileResize, query: "", body: Data(#"{"delta":true}"#.utf8)) {
            XCTFail("bool delta must fail")
        }
    }

    // MARK: - Terminal Input & Key Byte Mapping

    func testTerminalKeyByteMappingAndInputParsing() {
        let expectedBytes: [ControlTerminalKey: [UInt8]] = [
            .enter: [0x0d],
            .esc: [0x1b],
            .tab: [0x09],
            .backspace: [0x7f],
            .space: [0x20],
            .up: [0x1b, 0x5b, 0x41],
            .down: [0x1b, 0x5b, 0x42],
            .right: [0x1b, 0x5b, 0x43],
            .left: [0x1b, 0x5b, 0x44],
            .ctrlC: [0x03],
            .ctrlD: [0x04],
            .ctrlL: [0x0c],
            .ctrlZ: [0x1a],
            .ctrlA: [0x01],
            .ctrlE: [0x05],
            .ctrlU: [0x15],
            .ctrlW: [0x17],
        ]
        XCTAssertEqual(expectedBytes.count, ControlTerminalKey.allCases.count)
        for (key, bytes) in expectedBytes {
            XCTAssertEqual(key.bytes, Data(bytes), "wrong bytes for \(key.rawValue)")
        }

        guard case let .success(.terminalInput(cmd)) = ControlAction.parse(
            .terminalInput, query: "", body: Data(#"{"text":"ls -la","newline":true}"#.utf8)
        ) else { return XCTFail("expected terminalInput") }
        XCTAssertEqual(cmd.payloadBytes, Data("ls -la\r".utf8))
        XCTAssertFalse(cmd.reconnect)

        guard case let .success(.terminalInput(ctrlC)) = ControlAction.parse(
            .terminalInput, query: "", body: Data(#"{"key":"ctrl-c"}"#.utf8)
        ) else { return XCTFail("expected ctrl-c input") }
        XCTAssertEqual(ctrlC.payloadBytes, Data([0x03]))

        guard case let .success(.terminalInput(reconn)) = ControlAction.parse(
            .terminalInput, query: "", body: Data(#"{"reconnect":true}"#.utf8)
        ) else { return XCTFail("expected reconnect input") }
        XCTAssertTrue(reconn.reconnect)
        XCTAssertTrue(reconn.payloadBytes.isEmpty)

        if case .success = ControlAction.parse(.terminalInput, query: "", body: Data("{}".utf8)) {
            XCTFail("empty terminal input must fail")
        }
        if case .success = ControlAction.parse(.terminalInput, query: "", body: Data(#"{"key":"ctrl-alt-del"}"#.utf8)) {
            XCTFail("unknown key must fail")
        }
    }

    // MARK: - Web Scroll & Press

    func testWebScrollAndPressParsingAndScripts() {
        // Default scroll pixels = 500
        guard case let .success(.web(scroll)) = ControlAction.parse(
            .web, query: "", body: Data(#"{"action":"scroll","direction":"down"}"#.utf8)
        ) else { return XCTFail("expected scroll") }
        XCTAssertEqual(scroll.verb, .scroll)
        XCTAssertEqual(scroll.direction, .down)
        XCTAssertEqual(scroll.pixels, 500)

        let downScript = ControlWebScript.scroll(direction: .down, pixels: 500)
        XCTAssertTrue(downScript.contains("window.scrollBy(0, 500)"))
        let topScript = ControlWebScript.scroll(direction: .top, pixels: 500)
        XCTAssertTrue(topScript.contains("window.scrollTo(0, 0)"))
        let bottomScript = ControlWebScript.scroll(direction: .bottom, pixels: 500)
        XCTAssertTrue(bottomScript.contains("scrollHeight"))

        if case .success = ControlAction.parse(.web, query: "", body: Data(#"{"action":"scroll","direction":"sideways"}"#.utf8)) {
            XCTFail("bad scroll direction must fail")
        }
        if case .success = ControlAction.parse(.web, query: "", body: Data(#"{"action":"scroll","direction":"up","pixels":0}"#.utf8)) {
            XCTFail("0 pixels must fail")
        }

        // Press keys
        for raw in ["Enter", "Escape", "Tab", "Space", "ArrowUp", "ArrowDown"] {
            guard case let .success(.web(press)) = ControlAction.parse(
                .web, query: "", body: Data(#"{"action":"press","key":"\#(raw)"}"#.utf8)
            ) else { return XCTFail("expected press \(raw)") }
            XCTAssertEqual(press.verb, .press)
            XCTAssertEqual(press.key?.rawValue, raw)
            let script = ControlWebScript.press(key: press.key!)
            XCTAssertTrue(script.contains("KeyboardEvent('keydown'"))
            XCTAssertTrue(script.contains("KeyboardEvent('keyup'"))
            XCTAssertFalse(script.contains("document.cookie"))
        }

        if case .success = ControlAction.parse(.web, query: "", body: Data(#"{"action":"press","key":"F12"}"#.utf8)) {
            XCTFail("unsupported press key must fail")
        }
    }

    // MARK: - Fast Stack: Batch, What, and Compact Web Elements

    func testWhatRouteAccessPolicyAndCapabilities() async {
        let readOnly = ControlRouter(config: ControlConfig(enabled: true, allowMeshReadOnly: true))
        let res = await readOnly.handle(req("GET", "/v1/what", peer: "100.64.5.5"), drive: echoDrive, execute: okCmd)
        XCTAssertEqual(res.status, 200)

        let outside = await readOnly.handle(req("GET", "/v1/what", peer: "192.168.1.9"), drive: echoDrive, execute: okCmd)
        XCTAssertEqual(outside.status, 403)
        let origin = await readOnly.handle(req("GET", "/v1/what", headers: ["Origin": "https://evil.example"]), drive: echoDrive, execute: okCmd)
        XCTAssertEqual(origin.status, 403)
        let postUnderRead = await readOnly.handle(req("POST", "/v1/what"), drive: echoDrive, execute: okCmd)
        XCTAssertEqual(postUnderRead.status, 401)

        let driveRouter = ControlRouter(config: ControlConfig(enabled: true, allowMeshDrive: true))
        let postUnderDrive = await driveRouter.handle(req("POST", "/v1/what"), drive: echoDrive, execute: okCmd)
        XCTAssertEqual(postUnderDrive.status, 405)

        let cap = json(await readOnly.handle(req("GET", "/v1/capabilities"), drive: echoDrive, execute: okCmd))
        XCTAssertEqual(cap["batchMaxSteps"] as? Int, 20)
        XCTAssertEqual(cap["batchMaxDelayMs"] as? Int, 2000)
        let verbs = Set(cap["webVerbs"] as? [String] ?? [])
        XCTAssertTrue(verbs.contains("elements"))
    }

    func testBatchParsingValidationClampingAndGuards() async {
        let validBody = #"""
        {
          "steps": [
            {"route": "/v1/workspace", "body": {"workspace": 3}},
            {"route": "/v1/settings", "body": {"screensaverIdleSeconds": 0, "stayAwake": true}},
            {"route": "/v1/action", "body": {"action": "panel:Themes"}},
            {"route": "/v1/web", "body": {"action": "elements"}}
          ],
          "stopOnError": false,
          "delayMs": 9999
        }
        """#
        guard case let .success(.batch(batch)) = ControlAction.parse(.batch, query: "", body: Data(validBody.utf8)) else {
            return XCTFail("Expected valid batch parse")
        }
        XCTAssertEqual(batch.steps.count, 4)
        XCTAssertFalse(batch.stopOnError)
        XCTAssertEqual(batch.delayMs, 2000, "delayMs must clamp to 2000")

        // Negative delayMs clamps to 0; stopOnError defaults to true
        let clampLow = #"{"steps":[{"route":"/v1/workspace","body":{"workspace":1}}],"delayMs":-50}"#
        guard case let .success(.batch(low)) = ControlAction.parse(.batch, query: "", body: Data(clampLow.utf8)) else {
            return XCTFail("Expected clamped low delayMs")
        }
        XCTAssertTrue(low.stopOnError)
        XCTAssertEqual(low.delayMs, 0)

        // Reject recursive /v1/batch
        let nested = #"{"steps":[{"route":"/v1/batch","body":{"steps":[{"route":"/v1/what"}]}}]}"#
        if case .success = ControlAction.parse(.batch, query: "", body: Data(nested.utf8)) {
            XCTFail("Recursive /v1/batch must be rejected")
        }

        // Reject empty steps and >20 steps
        if case .success = ControlAction.parse(.batch, query: "", body: Data(#"{"steps":[]}"#.utf8)) {
            XCTFail("Empty batch must be rejected")
        }
        let twentyOneSteps = (0..<21).map { _ in #"{"route":"/v1/workspace","body":{"workspace":1}}"# }.joined(separator: ",")
        if case .success = ControlAction.parse(.batch, query: "", body: Data("{\"steps\":[\(twentyOneSteps)]}".utf8)) {
            XCTFail("Batch with >20 steps must be rejected")
        }
        let twentySteps = (0..<20).map { _ in #"{"route":"/v1/workspace","body":{"workspace":1}}"# }.joined(separator: ",")
        if case .failure(let err) = ControlAction.parse(.batch, query: "", body: Data("{\"steps\":[\(twentySteps)]}".utf8)) {
            XCTFail("Batch with exactly 20 steps should pass, got: \(err.message)")
        }

        // Reject invalid step body upfront
        let badStep = #"{"steps":[{"route":"/v1/workspace","body":{"workspace":1}},{"route":"/v1/settings","body":{"pin":"1234"}}]}"#
        if case let .failure(err) = ControlAction.parse(.batch, query: "", body: Data(badStep.utf8)) {
            XCTAssertTrue(err.message.contains("step 1"), "Error should name failing step index: \(err.message)")
        } else {
            XCTFail("Batch with bad step must fail upfront")
        }

        // Access policy: /v1/batch requires drive
        let readOnly = ControlRouter(config: ControlConfig(enabled: true, allowMeshReadOnly: true))
        let denied = await readOnly.handle(req("POST", "/v1/batch", body: clampLow), drive: echoDrive, execute: okCmd)
        XCTAssertEqual(denied.status, 401)
        let driveRouter = ControlRouter(config: ControlConfig(enabled: true, allowMeshDrive: true))
        let allowed = await driveRouter.handle(req("POST", "/v1/batch", body: clampLow), drive: echoDrive, execute: okCmd)
        XCTAssertEqual(allowed.status, 200)
    }

    func testWebElementsParsingAndPasswordSafeScript() {
        guard case let .success(.web(w)) = ControlAction.parse(.web, query: "", body: Data(#"{"action":"elements","id":"tile-1"}"#.utf8)) else {
            return XCTFail("Expected web elements parse")
        }
        XCTAssertEqual(w.verb, .elements)
        XCTAssertEqual(w.id, "tile-1")

        let js = ControlWebScript.elements
        XCTAssertTrue(js.contains("out.length < 60"), "elements must cap at 60 items")
        XCTAssertTrue(js.contains("[role=\"button\"]"))
        XCTAssertTrue(js.contains("[role=\"link\"]"))
        XCTAssertTrue(js.contains("[contenteditable=\"true\"]"))
        XCTAssertTrue(js.contains("type === 'password'"), "password inputs must be explicitly handled")
        XCTAssertFalse(js.contains("el.value"), "elements script must never read live input .value properties")
        XCTAssertFalse(js.contains("document.cookie"), "elements script must never read cookies")
        XCTAssertFalse(js.contains("localStorage"), "elements script must never read localStorage")
    }
}
