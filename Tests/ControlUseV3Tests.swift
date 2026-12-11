import XCTest

final class ControlUseV3Tests: XCTestCase {

    // MARK: - P0.1 HTTP/1.1 Keep-Alive & 304

    func testHTTPRequestVersionAndKeepAlivePolicy() {
        let raw11 = Data("GET /v1/what HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n".utf8)
        guard case .request(let r11, let c11) = HTTPRequest.parse(raw11) else { return XCTFail("parse 1.1") }
        XCTAssertEqual(c11, raw11.count)
        XCTAssertEqual(r11.httpVersion, "HTTP/1.1")
        XCTAssertTrue(r11.wantsKeepAlive)

        let raw11Close = Data("GET /v1/what HTTP/1.1\r\nConnection: close\r\n\r\n".utf8)
        guard case .request(let r11c, _) = HTTPRequest.parse(raw11Close) else { return XCTFail("parse 1.1 close") }
        XCTAssertFalse(r11c.wantsKeepAlive)

        let raw10 = Data("GET /v1/what HTTP/1.0\r\n\r\n".utf8)
        guard case .request(let r10, _) = HTTPRequest.parse(raw10) else { return XCTFail("parse 1.0") }
        XCTAssertEqual(r10.httpVersion, "HTTP/1.0")
        XCTAssertFalse(r10.wantsKeepAlive)

        let raw10KA = Data("GET /v1/what HTTP/1.0\r\nConnection: Keep-Alive\r\n\r\n".utf8)
        guard case .request(let r10k, _) = HTTPRequest.parse(raw10KA) else { return XCTFail("parse 1.0 keep-alive") }
        XCTAssertTrue(r10k.wantsKeepAlive)

        // Two pipelined/sequential requests in one Data buffer (non-zero startIndex after removeFirst!)
        var two = Data("GET /v1/what HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\nGET /v1/state HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n".utf8)
        guard case .request(let first, let c1) = HTTPRequest.parse(two) else { return XCTFail("parse first") }
        XCTAssertEqual(first.target, "/v1/what")
        two.removeFirst(c1)
        guard case .request(let second, let c2) = HTTPRequest.parse(two) else { return XCTFail("parse second from sliced Data") }
        XCTAssertEqual(second.target, "/v1/state")
        XCTAssertEqual(c2, two.count)
    }

    func testHTTPResponseSerializedKeepAliveAnd304() {
        let resp = HTTPResponse.json(200, ["ok": true])
        let ka = String(decoding: resp.serialized(head: false, keepAlive: true), as: UTF8.self)
        XCTAssertTrue(ka.contains("Connection: keep-alive\r\n"))
        XCTAssertTrue(ka.contains("Keep-Alive: timeout=30\r\n"))
        XCTAssertTrue(ka.contains("Content-Length: "))

        let notMod = HTTPResponse(status: 304, headers: ["ETag": "\"deadbeef\""], body: Data("ignored".utf8))
        let raw304 = String(decoding: notMod.serialized(head: false, keepAlive: true), as: UTF8.self)
        XCTAssertTrue(raw304.hasPrefix("HTTP/1.1 304 Not Modified\r\n"))
        XCTAssertTrue(raw304.contains("ETag: \"deadbeef\"\r\n"))
        XCTAssertTrue(raw304.hasSuffix("\r\n\r\n"))
        XCTAssertFalse(raw304.contains("ignored"))
    }

    // MARK: - P0.2 Atomic Batch & restoreFocus

    func testAtomicBatchParsingAndEffectiveRestoreFocus() throws {
        let pureWM: [String: Any] = [
            "steps": [
                ["route": "/v1/workspace", "body": ["workspace": 2]],
                ["route": "/v1/tile/open", "body": ["kind": "calculator"]],
                ["route": "/v1/tile/resize", "body": ["delta": 0.1]],
            ]
        ]
        let req = try ControlBatchRequest.parse(pureWM).get()
        XCTAssertTrue(req.atomic)
        XCTAssertNil(req.restoreFocus)
        XCTAssertTrue(req.isPureWMBatch)
        XCTAssertTrue(req.effectiveRestoreFocus)

        var explicit = pureWM
        explicit["atomic"] = false
        explicit["restoreFocus"] = true
        let req2 = try ControlBatchRequest.parse(explicit).get()
        XCTAssertFalse(req2.atomic)
        XCTAssertEqual(req2.restoreFocus, true)
        XCTAssertTrue(req2.effectiveRestoreFocus)

        let withWeb: [String: Any] = [
            "steps": [
                ["route": "/v1/workspace", "body": ["workspace": 2]],
                ["route": "/v1/web", "body": ["action": "elements"]],
            ]
        ]
        let req3 = try ControlBatchRequest.parse(withWeb).get()
        XCTAssertFalse(req3.isPureWMBatch)
        XCTAssertFalse(req3.effectiveRestoreFocus)

        let withWaitReady: [String: Any] = [
            "steps": [
                ["route": "/v1/tile/open", "body": ["kind": "browser", "url": "https://example.com", "waitReadyMs": 1500]],
            ]
        ]
        let req4 = try ControlBatchRequest.parse(withWaitReady).get()
        XCTAssertFalse(req4.isPureWMBatch)

        if case .success = ControlBatchRequest.parse(["steps": [["route": "/v1/workspace", "body": ["workspace": 1]]], "atomic": "yes"]) {
            XCTFail("non-bool atomic must fail")
        }
        if case .success = ControlBatchRequest.parse(["steps": [["route": "/v1/workspace", "body": ["workspace": 1]]], "restoreFocus": 1]) {
            XCTFail("non-bool restoreFocus must fail")
        }
    }

    // MARK: - P0.3 What?tiles=1 & ETag / 304 Not Modified

    func testWhatTilesQueryParsing() throws {
        XCTAssertEqual(try ControlAction.parse(.what, method: "GET", query: "", body: Data()).get(), .what(includeTiles: false))
        XCTAssertEqual(try ControlAction.parse(.what, method: "GET", query: "tiles=1", body: Data()).get(), .what(includeTiles: true))
        XCTAssertEqual(try ControlAction.parse(.what, method: "GET", query: "tiles=true", body: Data()).get(), .what(includeTiles: true))
        XCTAssertEqual(try ControlAction.parse(.what, method: "GET", query: "tiles=0", body: Data()).get(), .what(includeTiles: false))
    }

    func testSightETagAnd304NotModified() async {
        let bytes = Data([0x89, 0x50, 0x4E, 0x47, 1, 2, 3, 4])
        let tag = ControlSightETag.etag(for: bytes)
        XCTAssertTrue(tag.hasPrefix("\"") && tag.hasSuffix("\""))
        XCTAssertTrue(ControlSightETag.matches(ifNoneMatch: tag, etag: tag))
        XCTAssertTrue(ControlSightETag.matches(ifNoneMatch: "W/\(tag)", etag: tag))
        XCTAssertTrue(ControlSightETag.matches(ifNoneMatch: "\"other\", \(tag)", etag: tag))
        XCTAssertTrue(ControlSightETag.matches(ifNoneMatch: "*", etag: tag))
        XCTAssertFalse(ControlSightETag.matches(ifNoneMatch: "\"nope\"", etag: tag))
        XCTAssertFalse(ControlSightETag.matches(ifNoneMatch: nil, etag: tag))

        let res = ControlSightResult.image(
            data: bytes, mime: "image/png", workspace: 1, mode: .monitor,
            width: 100, height: 50, refsHeader: "[{\"ref\":1}]"
        )
        let ok = res.response(host: "ipad", ifNoneMatch: nil)
        XCTAssertEqual(ok.status, 200)
        XCTAssertEqual(ok.headers["ETag"], tag)
        XCTAssertEqual(ok.headers["X-OPad-Refs"], "[{\"ref\":1}]")
        XCTAssertEqual(ok.body, bytes)

        let notMod = res.response(host: "ipad", ifNoneMatch: tag)
        XCTAssertEqual(notMod.status, 304)
        XCTAssertEqual(notMod.headers["ETag"], tag)
        XCTAssertEqual(notMod.headers["X-OPad-Refs"], "[{\"ref\":1}]")
        XCTAssertTrue(notMod.body.isEmpty)

        // End-to-end through ControlRouter
        let router = ControlRouter(
            config: ControlConfig(enabled: true, port: 8491, token: "tok", allowMeshReadOnly: true, allowMeshDrive: true),
            host: "ipad"
        )
        let req = HTTPRequest(
            method: "GET", target: "/v1/screen?som=1",
            headers: ["if-none-match": tag], body: Data(), peer: "127.0.0.1"
        )
        let routed = await router.handle(
            req,
            screen: { _ in res },
            execute: { _ in ["ok": true] }
        )
        XCTAssertEqual(routed.status, 304)
        XCTAssertEqual(routed.headers["ETag"], tag)
        XCTAssertTrue(routed.body.isEmpty)
    }

    // MARK: - P1.1 Semantic Web Refs & P1.2 Deterministic Waits

    func testWebSemanticClickFillAndWaitParsing() throws {
        let clickBody = try JSONSerialization.data(withJSONObject: [
            "action": "click", "ref": 4, "waitMs": 250, "returnElements": true
        ])
        guard case .web(let click) = try ControlAction.parse(.web, method: "POST", query: "", body: clickBody).get() else {
            return XCTFail("expected web click")
        }
        XCTAssertEqual(click.verb, .click)
        XCTAssertEqual(click.ref, 4)
        XCTAssertEqual(click.waitMs, 250)
        XCTAssertTrue(click.returnElements)

        let fillBody = try JSONSerialization.data(withJSONObject: [
            "action": "fill", "name": "Search", "role": "TEXTBOX",
            "value": "rust", "clear": true, "enter": true, "returnRead": true
        ])
        guard case .web(let fill) = try ControlAction.parse(.web, method: "POST", query: "", body: fillBody).get() else {
            return XCTFail("expected web fill")
        }
        XCTAssertEqual(fill.verb, .fill)
        XCTAssertEqual(fill.name, "Search")
        XCTAssertEqual(fill.role, "textbox")
        XCTAssertTrue(fill.clear)
        XCTAssertTrue(fill.enter)
        XCTAssertTrue(fill.returnRead)

        let waitBody = try JSONSerialization.data(withJSONObject: [
            "action": "wait", "selector": "#ready", "idle": true,
            "settleMs": 99_999, "timeoutMs": 99_999, "returnElements": true
        ])
        guard case .web(let wait) = try ControlAction.parse(.web, method: "POST", query: "", body: waitBody).get() else {
            return XCTFail("expected web wait")
        }
        XCTAssertEqual(wait.verb, .wait)
        XCTAssertEqual(wait.selector, "#ready")
        XCTAssertTrue(wait.waitIdle)
        XCTAssertEqual(wait.settleMs, 5_000)
        XCTAssertEqual(wait.timeoutMs, 15_000)
        XCTAssertTrue(wait.returnElements)

        // Wait with no condition fails cleanly
        let badWait = try JSONSerialization.data(withJSONObject: ["action": "wait"])
        if case .success = ControlAction.parse(.web, method: "POST", query: "", body: badWait) {
            XCTFail("empty wait must fail")
        }

        // Invalid ref fails cleanly
        let badRef = try JSONSerialization.data(withJSONObject: ["action": "click", "ref": 0])
        if case .success = ControlAction.parse(.web, method: "POST", query: "", body: badRef) {
            XCTFail("ref=0 must fail")
        }

        // Script invariants: stamps data-opad-ref and never reads password inputs
        XCTAssertTrue(ControlWebScript.elements.contains("data-opad-ref"))
        XCTAssertTrue(ControlWebScript.elements.contains("cx:"))
        XCTAssertTrue(ControlWebScript.elements.contains("password"))
        let clickJS = ControlWebScript.click(ref: 3, selector: nil, name: "Save", role: "button", text: nil)
        XCTAssertTrue(clickJS.contains("data-opad-ref"))
        let fillJS = ControlWebScript.fill(ref: nil, selector: nil, name: "Search", role: "textbox", value: "hi", clear: true, enter: true)
        XCTAssertTrue(fillJS.contains("KeyboardEvent"))
        let waitJS = ControlWebScript.waitAsyncBody(selector: "#ok", text: nil, idle: true, settleMs: 300, timeoutMs: 2000)
        XCTAssertTrue(waitJS.contains("MutationObserver"))
    }

    func testTerminalWaitIdleAndDiffAndOpenWaitReady() throws {
        let term = try ControlTerminalInput.parse([
            "text": "ls", "newline": true, "waitIdleMs": 200, "timeoutMs": 50_000
        ]).get()
        XCTAssertEqual(term.waitIdleMs, 200)
        XCTAssertEqual(term.timeoutMs, ControlTerminalInput.maxTimeoutMs)

        let before = "line1\nline2\n~ > "
        let after = "line1\nline2\n~ > ls\nREADME.md\nCore\n~ > "
        XCTAssertEqual(ControlTerminalDiff.newLines(before: before, after: after), ["~ > ls", "README.md", "Core", "~ > "])
        XCTAssertEqual(ControlTerminalDiff.newLines(before: before, after: before), [])

        // Scrolled terminal where prefix shifted off top
        let scrolledBefore = "a\nb\nc"
        let scrolledAfter = "b\nc\nd\ne"
        XCTAssertEqual(ControlTerminalDiff.newLines(before: scrolledBefore, after: scrolledAfter), ["d", "e"])

        let openData = try JSONSerialization.data(withJSONObject: [
            "kind": "browser", "url": "https://example.com", "waitReadyMs": 25_000
        ])
        guard case .open(let spec) = try ControlAction.parse(.tileOpen, method: "POST", query: "", body: openData).get() else {
            return XCTFail("expected open")
        }
        XCTAssertEqual(spec.waitReadyMs, 10_000)
    }

    // MARK: - P1.3 SOM & Grid Query + Refs Header

    func testScreenQuerySOMGridAndRefsHeader() throws {
        let q1 = try ControlScreenQuery.parse("som=1&grid=1").get()
        XCTAssertTrue(q1.som)
        XCTAssertEqual(q1.gridStep, ControlScreenQuery.defaultGridStep)

        let q2 = try ControlScreenQuery.parse("som=true&grid=150").get()
        XCTAssertTrue(q2.som)
        XCTAssertEqual(q2.gridStep, 150)

        let q3 = try ControlScreenQuery.parse("grid=0").get()
        XCTAssertNil(q3.gridStep)

        XCTAssertEqual(try ControlScreenQuery.parse("grid=10").get().gridStep, ControlScreenQuery.minGridStep)
        XCTAssertEqual(try ControlScreenQuery.parse("grid=999").get().gridStep, ControlScreenQuery.maxGridStep)
        for bad in ["grid=abc", "som=maybe"] {
            if case .success = ControlScreenQuery.parse(bad) {
                XCTFail("expected failure for \(bad)")
            }
        }

        // Refs header respects ASCII byte cap
        let marks = (1...200).map { i in
            ControlSightMark(ref: i, rect: CGRect(x: i, y: i, width: 80, height: 30), role: "button", label: "Button \(i) with a somewhat descriptive label")
        }
        let header = ControlSightMark.encodeRefsHeader(marks, maxBytes: 1024)
        XCTAssertNotNil(header)
        XCTAssertLessThanOrEqual(header!.utf8.count, 1024)
        let decoded = try JSONSerialization.jsonObject(with: Data(header!.utf8)) as? [[String: Any]]
        XCTAssertNotNil(decoded)
        XCTAssertGreaterThan(decoded!.count, 5)
        XCTAssertLessThan(decoded!.count, 200)
    }

    // MARK: - P2.1 Hidden Agent Spaces & P2.2 Fingerprint

    func testAgentSpacePolicyAndTransientDesktopPersistence() throws {
        XCTAssertEqual(AgentSpacePolicy.normalizeSession(nil), "default")
        XCTAssertEqual(AgentSpacePolicy.normalizeSession("   "), "default")
        XCTAssertEqual(AgentSpacePolicy.normalizeSession("QA_1-beta"), "qa_1-beta")
        XCTAssertNil(AgentSpacePolicy.normalizeSession("bad space"))
        XCTAssertNil(AgentSpacePolicy.normalizeSession("../escape"))
        XCTAssertNil(AgentSpacePolicy.normalizeSession(String(repeating: "a", count: 25)))

        let u1 = AgentSpacePolicy.storeUUID(for: "qa1")
        let u2 = AgentSpacePolicy.storeUUID(for: "QA1")
        let u3 = AgentSpacePolicy.storeUUID(for: "qa2")
        XCTAssertEqual(u1, u2)
        XCTAssertNotEqual(u1, u3)

        // Desktop.agentSpaces is strictly transient (excluded from Codable persistence)
        let baseline = Desktop(config: Config())
        var desk = baseline
        var bg = Workspace()
        _ = bg.add(Tile(kind: .web, address: "https://example.com"), in: CGRect(origin: .zero, size: AgentSpacePolicy.stageSize))
        desk.agentSpaces["qa1"] = bg
        XCTAssertEqual(desk.totalAgentTileCount, 1)
        XCTAssertEqual(desk.agentSessionNames, ["qa1"])
        XCTAssertEqual(desk.withoutAgentSpaces, baseline)

        let encoded = try JSONEncoder().encode(desk)
        let decoded = try JSONDecoder().decode(Desktop.self, from: encoded)
        XCTAssertTrue(decoded.agentSpaces.isEmpty, "agentSpaces must never persist across restarts")
    }

    func testP2RoutesParsingAndBgScreenRouter() async throws {
        XCTAssertEqual(try ControlAction.parse(.fingerprint, method: "GET", query: "", body: Data()).get(), .fingerprint)
        XCTAssertEqual(try ControlAction.parse(.bgSessions, method: "GET", query: "", body: Data()).get(), .bgSessions)
        XCTAssertEqual(try ControlAction.parse(.bgTiles, method: "GET", query: "session=qa1", body: Data()).get(), .bgTiles(session: "qa1"))
        XCTAssertEqual(try ControlAction.parse(.bgTiles, method: "GET", query: "", body: Data()).get(), .bgTiles(session: "default"))
        if case .success = ControlAction.parse(.bgTiles, method: "GET", query: "session=bad/name", body: Data()) {
            XCTFail("invalid session name must fail")
        }

        let openBody = try JSONSerialization.data(withJSONObject: ["session": "qa1", "kind": "browser", "url": "https://example.com", "waitReadyMs": 2000])
        guard case let .bgOpen(sess, openSpec) = try ControlAction.parse(.bgOpen, method: "POST", query: "", body: openBody).get() else {
            return XCTFail("expected bgOpen")
        }
        XCTAssertEqual(sess, "qa1")
        XCTAssertEqual(openSpec.kind, .browser)
        XCTAssertEqual(openSpec.waitReadyMs, 2000)

        // /v1/bg/batch remaps shorthand /v1/web & /v1/tile/open to bg-scoped actions for the session
        let batchBody = try JSONSerialization.data(withJSONObject: [
            "session": "qa2",
            "steps": [
                ["route": "/v1/tile/open", "body": ["kind": "browser", "url": "https://example.com"]],
                ["route": "/v1/web", "body": ["action": "elements"]],
            ]
        ])
        guard case let .bgBatch(bSess, bReq) = try ControlAction.parse(.bgBatch, method: "POST", query: "", body: batchBody).get() else {
            return XCTFail("expected bgBatch")
        }
        XCTAssertEqual(bSess, "qa2")
        XCTAssertEqual(bReq.steps.count, 2)
        if case .bgOpen(let s0, _) = bReq.steps[0].action { XCTAssertEqual(s0, "qa2") } else { XCTFail("step 0 should remap to bgOpen") }
        if case .bgWeb(let s1, _) = bReq.steps[1].action { XCTAssertEqual(s1, "qa2") } else { XCTFail("step 1 should remap to bgWeb") }

        let clipSet = try JSONSerialization.data(withJSONObject: ["session": "qa1", "text": "hello"])
        XCTAssertEqual(try ControlAction.parse(.bgClip, method: "POST", query: "", body: clipSet).get(), .bgClipSet(session: "qa1", text: "hello"))
        XCTAssertEqual(try ControlAction.parse(.bgClip, method: "GET", query: "session=qa1", body: Data()).get(), .bgClipGet(session: "qa1"))
        XCTAssertEqual(try ControlAction.parse(.bgClean, method: "POST", query: "", body: Data("{\"all\":true}".utf8)).get(), .bgClean(session: nil, all: true))

        // /v1/bg/screen through ControlRouter with ETag -> 304 Not Modified
        let png = Data([0x89, 0x50, 0x4E, 0x47, 9, 8, 7])
        let tag = ControlSightETag.etag(for: png)
        let router = ControlRouter(
            config: ControlConfig(enabled: true, port: 8491, token: "tok", allowMeshReadOnly: true, allowMeshDrive: true),
            host: "ipad"
        )
        let req304 = HTTPRequest(
            method: "GET", target: "/v1/bg/screen?session=qa1&som=1&grid=200",
            headers: ["if-none-match": tag], body: Data(), peer: "127.0.0.1"
        )
        let res304 = await router.handle(
            req304,
            bgScreen: { session, query in
                XCTAssertEqual(session, "qa1")
                XCTAssertTrue(query.som)
                XCTAssertEqual(query.gridStep, 200)
                return .image(data: png, mime: "image/png", workspace: 0, mode: .workspaceComposite, width: 1280, height: 800, refsHeader: "[{\"ref\":1}]")
            },
            execute: { _ in ["ok": true] }
        )
        XCTAssertEqual(res304.status, 304)
        XCTAssertEqual(res304.headers["ETag"], tag)
        XCTAssertTrue(res304.body.isEmpty)
    }

    func testBackgroundWorkspaceActivityStoreTrackingAutoClearAndIdleExpiry() {
        var store = BackgroundWorkspaceActivityStore()
        let t0 = Date(timeIntervalSince1970: 1_000)

        // Mutating active workspace (0) MUST NOT light up background activity!
        store.record(workspaceIndex: 0, activeWorkspace: 0, label: "Sketchpad", tileCount: 3, now: t0)
        XCTAssertTrue(store.isEmpty)

        // Mutating background Workspace 7 (index 6) records activity
        store.record(workspaceIndex: 6, activeWorkspace: 0, label: "Sketchpad", tileCount: 7, now: t0)
        XCTAssertEqual(store.sortedWorkspaceIndices, [6])
        XCTAssertEqual(store.entries[6]?.tileCount, 7)
        XCTAssertEqual(store.entries[6]?.label, "Sketchpad")

        // Mutating Workspace 2 (index 1) 10 s later keeps both sorted
        let t10 = t0.addingTimeInterval(10)
        store.record(workspaceIndex: 1, activeWorkspace: 0, label: "Agent", tileCount: 2, now: t10)
        XCTAssertEqual(store.sortedWorkspaceIndices, [1, 6])

        // Default TTL is 90 s: at t + 60 s BOTH workspaces remain active!
        XCTAssertEqual(BackgroundWorkspaceActivity.defaultIdleTTL, 90.0)
        XCTAssertFalse(store.pruneExpired(now: t0.addingTimeInterval(60)))
        XCTAssertEqual(store.sortedWorkspaceIndices, [1, 6])

        // At t + 91 s, Workspace 7 (idle 91s >= 90s TTL) expires while Workspace 2 (idle 81s) stays active!
        XCTAssertTrue(store.pruneExpired(now: t0.addingTimeInterval(91)))
        XCTAssertEqual(store.sortedWorkspaceIndices, [1])
        XCTAssertNil(store.entries[6])

        // Visiting Workspace 2 clears it immediately
        store.clear(workspaceIndex: 1)
        XCTAssertTrue(store.isEmpty)
    }

    func testAgentPeekMotionStateStrokeInterpolationBoundsAndExpiry() throws {
        var motion = AgentPeekMotionState()
        let t0 = Date(timeIntervalSince1970: 2_000)

        // Record oversized strokes (out-of-range coords + > 24 strokes) -> capped cleanly & clamped to [0, 1]
        var rawStrokes: [(points: [CGPoint], colorHex: String?)] = []
        for i in 0..<30 {
            let y = CGFloat(i) / 30.0
            rawStrokes.append((points: [CGPoint(x: -0.2, y: y), CGPoint(x: 0.5, y: y), CGPoint(x: 1.4, y: y)], colorHex: "#7aa2f7"))
        }
        motion.recordStrokes(rawStrokes, now: t0, duration: 2.6)
        XCTAssertLessThanOrEqual(motion.strokes.count, AgentPeekMotionState.maxStrokes)
        let totalPts = motion.strokes.reduce(0) { $0 + $1.points.count }
        XCTAssertLessThanOrEqual(totalPts, AgentPeekMotionState.maxTotalPoints)

        // Sample across t in [0, 1) -> always valid bounded coordinates [0, 1] + non-empty trail
        for frac in [0.0, 0.25, 0.5, 0.75, 0.99] {
            let sample = try XCTUnwrap(motion.sampleStrokeCursor(at: t0.addingTimeInterval(2.6 * frac)))
            XCTAssertGreaterThanOrEqual(sample.point.x, 0.0)
            XCTAssertLessThanOrEqual(sample.point.x, 1.0)
            XCTAssertGreaterThanOrEqual(sample.point.y, 0.0)
            XCTAssertLessThanOrEqual(sample.point.y, 1.0)
            XCTAssertGreaterThanOrEqual(sample.trail.count, 2)
            XCTAssertEqual(sample.colorHex, "#7aa2f7")
        }

        // Expires cleanly at elapsed >= duration
        XCTAssertNil(motion.sampleStrokeCursor(at: t0.addingTimeInterval(2.61)))

        // Tile-open highlight fades out and expires cleanly
        motion.recordTileOpen(normalizedRect: CGRect(x: 0.25, y: 0.1, width: 0.5, height: 0.8), now: t0, duration: 1.2)
        let hlMid = try XCTUnwrap(motion.activeTileHighlight(at: t0.addingTimeInterval(0.6)))
        XCTAssertEqual(hlMid.opacity, 0.5, accuracy: 0.01)
        XCTAssertNil(motion.activeTileHighlight(at: t0.addingTimeInterval(1.25)))
    }

    func testScreenQueryParsesWorkspaceParameter() throws {
        let q = try ControlScreenQuery.parse("workspace=7&format=png&max_width=800").get()
        XCTAssertEqual(q.tab, 7)
        XCTAssertEqual(q.format, .png)
        XCTAssertEqual(q.maxWidth, 800)

        if case .success = ControlScreenQuery.parse("workspace=abc") {
            XCTFail("Expected non-numeric workspace query to fail")
        }
    }
}
