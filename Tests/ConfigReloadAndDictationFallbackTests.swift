import XCTest

/// A config written through the file server is recognised for a live reload, and dictation tries each configured
/// fallback server when the primary cannot be reached or answers 5xx, staying identical to before without fallbacks.
final class ConfigReloadAndDictationFallbackTests: XCTestCase {
    // MARK: dictation.fallbackEndpoints

    private func config(_ primary: String?, _ fallbacks: [String]?) -> DictationEngineConfig {
        DictationEngineConfig(engine: nil, endpointURL: primary, model: nil, language: nil, fallbackEndpoints: fallbacks)
    }

    func testEndpointsArePrimaryThenValidFallbacksInOrder() {
        let c = config("http://a.example:8080", ["  https://b.example/v1/audio/transcriptions ", "ftp://bad", "", "not a url",
                                                 "http://a.example:8080", "http://c.example"])
        XCTAssertEqual(c.endpoints.map(\.absoluteString),
                       ["http://a.example:8080", "https://b.example/v1/audio/transcriptions", "http://c.example"])
        XCTAssertEqual(config(nil, ["http://b.example"]).endpoints, [], "fallbacks never stand in for a missing primary")
        XCTAssertEqual(DictationEngineConfig.effectiveKind(config(nil, ["http://b.example"])), .apple)
        XCTAssertEqual(config("http://a.example", nil).endpoints.count, 1)
    }

    func testOldConfigsDecodeUnchangedAndTheNewFieldRoundTrips() throws {
        let old = try JSONDecoder().decode(DictationEngineConfig.self, from: Data(#"{"endpointURL":"http://a.example"}"#.utf8))
        XCTAssertNil(old.fallbackEndpoints)
        XCTAssertEqual(old.endpoints.map(\.absoluteString), ["http://a.example"])
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(old), as: UTF8.self).contains("fallbackEndpoints"),
                       "an old config is saved back without the new key")
        let new = try JSONDecoder().decode(DictationEngineConfig.self,
                                           from: Data(#"{"endpointURL":"http://a.example","fallbackEndpoints":["http://b.example"]}"#.utf8))
        XCTAssertEqual(new.fallbackEndpoints, ["http://b.example"])
        XCTAssertEqual(try JSONDecoder().decode(DictationEngineConfig.self, from: JSONEncoder().encode(new)), new)
        let whole = try Config.decode(Data(#"{"dictation":{"endpointURL":"http://a.example","fallbackEndpoints":["http://b.example"]}}"#.utf8))
        XCTAssertEqual(whole.dictation?.endpoints.count, 2)
    }

    func testRequestGoesToTheGivenEndpointWithTheStandardPath() throws {
        let c = config("http://a.example", ["http://b.example:9000"])
        let fallback = try XCTUnwrap(c.endpoints.last)
        let req = try XCTUnwrap(DictationHTTPTranscriber.request(wav: Data([1]), config: c, endpoint: fallback, boundary: "B"))
        XCTAssertEqual(req.url?.absoluteString, "http://b.example:9000/inference")
        XCTAssertEqual(DictationHTTPTranscriber.request(wav: Data([1]), config: c, boundary: "B")?.url?.absoluteString,
                       "http://a.example/inference", "no endpoint given: the primary, as before")
    }

    /// Answers per host: an HTTP status, or a URLError code to throw.
    private final class FakeServers: @unchecked Sendable {
        enum Reply { case status(Int), fail(URLError.Code) }
        let replies: [String: Reply]
        private let lock = NSLock()
        private var _hosts: [String] = []
        var hosts: [String] { lock.lock(); defer { lock.unlock() }; return _hosts }
        init(_ replies: [String: Reply]) { self.replies = replies }
        func transport() -> DictationFailover.Transport {
            { [self] request in
                let host = request.url?.host ?? "?"
                lock.lock(); _hosts.append(host); lock.unlock()
                switch replies[host] ?? .fail(.cannotFindHost) {
                case .fail(let code): throw URLError(code)
                case .status(let status):
                    return (Data(#"{"text":"from \#(host)"}"#.utf8),
                            HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
                }
            }
        }
    }

    private let three = ["http://b.example", "http://c.example"]

    func testUnreachablePrimaryFallsThroughToTheFirstServerThatAnswers() async throws {
        for failure in [URLError.Code.cannotConnectToHost, .timedOut, .networkConnectionLost, .notConnectedToInternet, .cannotFindHost] {
            let servers = FakeServers(["a.example": .fail(failure), "b.example": .status(200)])
            let outcome = try await DictationFailover.send(wav: Data([1]), config: config("http://a.example", three), transport: servers.transport())
            guard case .answered(let data, 200, let endpoint) = outcome else { return XCTFail("\(failure): \(outcome)") }
            XCTAssertEqual(endpoint.host, "b.example")
            XCTAssertEqual(DictationHTTPTranscriber.parse(data), "from b.example")
            XCTAssertEqual(servers.hosts, ["a.example", "b.example"], "c is never asked")
        }
    }

    func testServerErrorFallsThroughButAClientErrorDoesNot() async throws {
        let five = FakeServers(["a.example": .status(503), "b.example": .status(200)])
        var outcome = try await DictationFailover.send(wav: Data([1]), config: config("http://a.example", three), transport: five.transport())
        guard case .answered(_, 200, let endpoint) = outcome else { return XCTFail("\(outcome)") }
        XCTAssertEqual(endpoint.host, "b.example")
        let four = FakeServers(["a.example": .status(400), "b.example": .status(200)])
        outcome = try await DictationFailover.send(wav: Data([1]), config: config("http://a.example", three), transport: four.transport())
        guard case .answered(_, 400, _) = outcome else { return XCTFail("\(outcome)") }
        XCTAssertEqual(four.hosts, ["a.example"], "the server is up: its answer stands")
    }

    func testEveryServerDownIsUnreachableAfterTryingEach() async throws {
        let servers = FakeServers([:])
        let outcome = try await DictationFailover.send(wav: Data([1]), config: config("http://a.example", three), transport: servers.transport())
        XCTAssertEqual(outcome, .unreachable(attempts: 3))
        XCTAssertEqual(servers.hosts, ["a.example", "b.example", "c.example"])
    }

    func testAServerErrorIsReportedOverALaterUnreachableOne() async throws {
        let servers = FakeServers(["a.example": .status(502)])
        let outcome = try await DictationFailover.send(wav: Data([1]), config: config("http://a.example", three), transport: servers.transport())
        guard case .answered(_, 502, let endpoint) = outcome else { return XCTFail("\(outcome)") }
        XCTAssertEqual(endpoint.host, "a.example")
        XCTAssertEqual(servers.hosts.count, 3)
    }

    func testWithoutFallbacksItIsOneRequestAsBefore() async throws {
        let down = FakeServers([:])
        var outcome = try await DictationFailover.send(wav: Data([1]), config: config("http://a.example", nil), transport: down.transport())
        XCTAssertEqual(outcome, .unreachable(attempts: 1))
        let error = FakeServers(["a.example": .status(500)])
        outcome = try await DictationFailover.send(wav: Data([1]), config: config("http://a.example", nil), transport: error.transport())
        guard case .answered(_, 500, _) = outcome else { return XCTFail("\(outcome)") }
        XCTAssertEqual(error.hosts, ["a.example"])
        let none = FakeServers([:])
        outcome = try await DictationFailover.send(wav: Data([1]), config: config(nil, three), transport: none.transport())
        XCTAssertEqual(outcome, .notConfigured)
        XCTAssertEqual(none.hosts, [])
    }

    func testACancelledRequestStopsTheChain() async {
        let servers = FakeServers(["a.example": .fail(.cancelled), "b.example": .status(200)])
        do {
            _ = try await DictationFailover.send(wav: Data([1]), config: config("http://a.example", three), transport: servers.transport())
            XCTFail("a cancel is not a dead server")
        } catch {}
        XCTAssertEqual(servers.hosts, ["a.example"])
    }

    // MARK: file server config writes

    func testOnlyAJSONObjectWrittenToTheConfigApplies() {
        let parts = ConfigHotReload.parts
        XCTAssertTrue(ConfigHotReload.applies(parts: parts, body: Data(#"{"dock":{}}"#.utf8)))
        XCTAssertTrue(ConfigHotReload.applies(parts: parts, body: Data("{}".utf8)))
        XCTAssertFalse(ConfigHotReload.applies(parts: parts, body: Data("{ broken".utf8)))
        XCTAssertFalse(ConfigHotReload.applies(parts: parts, body: Data("[1]".utf8)))
        XCTAssertFalse(ConfigHotReload.applies(parts: parts, body: Data()))
        XCTAssertFalse(ConfigHotReload.applies(parts: ["Documents", "other.json"], body: Data("{}".utf8)))
        XCTAssertFalse(ConfigHotReload.applies(parts: ["Documents", "sub", "omarchy-pad.json"], body: Data("{}".utf8)))
        XCTAssertFalse(ConfigHotReload.applies(parts: ["Folder", "omarchy-pad.json"], body: Data("{}".utf8)))
    }

    func testRouterReportsAWrittenFileOnlyAfterItIsOnDisk() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        final class Seen: @unchecked Sendable { var writes: [[String]] = []; var onDisk: [Bool] = [] }
        let seen = Seen()
        var router = FileServerRouter(roots: [("Documents", dir)], token: "t")
        router.onWrite = { parts, _ in
            seen.writes.append(parts)
            seen.onDisk.append(FileManager.default.fileExists(atPath: dir.appendingPathComponent(parts.dropFirst().joined(separator: "/")).path))
        }
        func put(_ path: String, _ body: String, token: String = "t") -> Int {
            let raw = "PUT \(path) HTTP/1.1\r\nAuthorization: Bearer \(token)\r\nContent-Length: \(body.utf8.count)\r\n\r\n\(body)"
            guard case .request(let req, _) = HTTPRequest.parse(Data(raw.utf8)) else { XCTFail("parse"); return 0 }
            return router.handle(req).status
        }
        XCTAssertEqual(put("/Documents/omarchy-pad.json", "{}"), 201)
        XCTAssertEqual(put("/Documents/omarchy-pad.json", "{}", token: "wrong"), 401)
        XCTAssertEqual(put("/Documents/missing/x.json", "{}"), 409)
        XCTAssertEqual(seen.writes, [["Documents", "omarchy-pad.json"]], "only the write that happened")
        XCTAssertEqual(seen.onDisk, [true])
    }
}
