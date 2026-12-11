import XCTest

final class ClipboardSyncTests: XCTestCase {
    func testConfigParsing() throws {
        let json = #"{"enabled":true,"endpointURL":"http://host:8480","pollIntervalMs":10,"pushTo":["http://a:8480"]}"#
        let c = try JSONDecoder().decode(ClipboardSyncConfig.self, from: Data(json.utf8))
        XCTAssertTrue(c.isEnabled)
        XCTAssertEqual(c.poll, 1.0, "poll is clamped to at least 1s")
        XCTAssertFalse(ClipboardSyncConfig(enabled: true, endpointURL: "ftp://x").isEnabled)
        XCTAssertFalse(ClipboardSyncConfig(enabled: false, endpointURL: "http://x").isEnabled)
    }
    func testLoopPrevention() {
        var s = ClipSyncState()
        let a = ClipPayload(kind: .text, data: Data("hi".utf8), at: 100)
        XCTAssertTrue(s.shouldApply(a)); s.note(a)
        XCTAssertFalse(s.shouldSend(a), "applied clip is not echoed back")
        XCTAssertFalse(s.shouldApply(a))
        let older = ClipPayload(kind: .text, data: Data("old".utf8), at: 50)
        XCTAssertFalse(s.shouldApply(older))
        let local = ClipPayload(kind: .text, data: Data("mine".utf8), at: 200)
        XCTAssertTrue(s.shouldSend(local)); s.note(local)
        XCTAssertFalse(s.shouldApply(ClipPayload(kind: .text, data: Data("mine".utf8), at: 300)), "same hash from peer is ignored")
        XCTAssertNotEqual(ClipSyncState.digest(.text, Data("x".utf8)), ClipSyncState.digest(.image, Data("x".utf8)))
    }
    func testWireFormat() async throws {
        let base = URL(string: "http://h:8480")!
        let box = Box()
        var client = ClipboardSyncClient(config: ClipboardSyncConfig(enabled: true, endpointURL: base.absoluteString, token: "t"))
        client.transport = { req in
            await box.add(req)
            let url = req.url!
            if url.path == "/v1/clip/latest" {
                let r = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["X-Clip-Kind": "text", "X-Clip-At": "42", "X-Clip-From": "mac"])!
                return (Data("hello".utf8), r)
            }
            if url.path == "/v1/devices" {
                let r = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (Data(#"{"devices":[{"name":"a","address":"100.1.1.1","self":true},{"name":"b","address":"100.1.1.2"}]}"#.utf8), r)
            }
            return (Data("{}".utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        let clip = try await client.latest()
        XCTAssertEqual(clip, ClipPayload(kind: .text, data: Data("hello".utf8), at: 42, from: "mac"))
        let peers = await client.peers()
        XCTAssertEqual(peers.map(\.absoluteString), ["http://h:8480", "http://100.1.1.2:8480"])
        let ok = await client.push(ClipPayload(kind: .image, data: Data([1]), at: 7), to: peers[1])
        XCTAssertTrue(ok)
        let reqs = await box.items
        XCTAssertEqual(reqs.first?.value(forHTTPHeaderField: "X-Tailclip"), "1")
        XCTAssertEqual(reqs.first?.value(forHTTPHeaderField: "Authorization"), "Bearer t")
        let post = reqs.last!
        XCTAssertEqual(post.httpMethod, "POST")
        XCTAssertEqual(post.url?.absoluteString, "http://100.1.1.2:8480/v1/clip?kind=image&at=7")
    }
    func testSourceHeaderAndGenericHeaders() async throws {
        let box = Box()
        var client = ClipboardSyncClient(config: ClipboardSyncConfig(enabled: true, endpointURL: "http://h:1", headers: ["X-Hub-Key": "k"]))
        client.transport = { req in await box.add(req); return (Data(), HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!) }
        let clip = ClipPayload(kind: .text, data: Data("a".utf8), at: 1)
        let peer = URL(string: "http://h:1")!
        _ = await client.push(clip, to: peer)
        _ = await client.push(clip, to: peer, source: .copy)
        _ = try await client.latest()
        let reqs = await box.items
        XCTAssertEqual(reqs[0].value(forHTTPHeaderField: "X-Tailclip-Source"), "watcher")
        XCTAssertEqual(reqs[1].value(forHTTPHeaderField: "X-Tailclip-Source"), "copy")
        XCTAssertNil(reqs[2].value(forHTTPHeaderField: "X-Tailclip-Source"), "GET carries no source")
        XCTAssertTrue(reqs.allSatisfy { $0.value(forHTTPHeaderField: "X-Hub-Key") == "k" })
        let cfg = try JSONDecoder().decode(ClipboardSyncConfig.self, from: Data(#"{"enabled":true,"endpointURL":"http://x:1","headers":{"A":"b"}}"#.utf8))
        XCTAssertEqual(cfg.headers, ["A": "b"])
    }
    func testChangeCountGate() {
        var g = PasteboardChangeGate(current: 5)
        XCTAssertFalse(g.shouldRead(5), "unchanged pasteboard is never read")
        XCTAssertTrue(g.shouldRead(6)); g.markHandled(6)
        XCTAssertFalse(g.shouldRead(6))
        XCTAssertTrue(g.shouldRead(8))
    }
    /// Batch B P0-4: a change that lands while a poll waits on the network is the next poll's, never sent under the
    /// old verdict (a dictation write) and never swallowed (a real copy).
    func testMidPollChangesAreLeftForTheNextPoll() {
        var gate = PasteboardChangeGate(current: 10)
        var ledger = TransientChangeLedger()
        // Quiet poll starts at 10; the user copies (11) during the wait.
        let quiet = ClipboardPollRace.after(startCount: 10, nowCount: 11)
        XCTAssertFalse(quiet.applyRemote, "a local copy is newer than whatever the peer had")
        gate.markHandled(quiet.handled)
        XCTAssertTrue(gate.shouldRead(11), "the real copy is read on the next poll")
        // Poll starts at 11 (the real copy, snapshotted); a dictation paste writes 12 during the wait.
        ledger.mark(12)
        let mid = ClipboardPollRace.after(startCount: 11, nowCount: 12)
        gate.markHandled(mid.handled)
        XCTAssertTrue(gate.shouldRead(12))
        XCTAssertTrue(ledger.contains(12), "the next poll sees 12 as transient and does not push it")
        XCTAssertEqual(ClipboardPollRace.after(startCount: 12, nowCount: 12), .init(applyRemote: true, handled: 12))
    }
    func testEmpty204() async throws {
        var client = ClipboardSyncClient(config: ClipboardSyncConfig(enabled: true, endpointURL: "http://h:1"))
        client.transport = { req in (Data(), HTTPURLResponse(url: req.url!, statusCode: 204, httpVersion: nil, headerFields: nil)!) }
        let none = try await client.latest()
        XCTAssertNil(none)
    }

    func testCompanionEndpointNormalizationAndRedactedSummary() {
        XCTAssertEqual(UniversalClipboardCompanion.normalizedEndpoint("my-mac.local"), "http://my-mac.local:8480")
        XCTAssertEqual(UniversalClipboardCompanion.normalizedEndpoint("192.168.1.10:9000/"), "http://192.168.1.10:9000")
        XCTAssertEqual(UniversalClipboardCompanion.normalizedEndpoint(" https://clip.example.com/ "), "https://clip.example.com")
        XCTAssertNil(UniversalClipboardCompanion.normalizedEndpoint(""))
        XCTAssertNil(UniversalClipboardCompanion.normalizedEndpoint("ftp://my-mac.local:8480"))

        XCTAssertTrue(UniversalClipboardCompanion.unixCommand.contains("tools/opad-clip/opad-clip"))
        XCTAssertTrue(UniversalClipboardCompanion.windowsCommand.contains("tools/opad-clip/opad-clip"))

        let cfg = ClipboardSyncConfig(enabled: true, endpointURL: "http://my-mac.local:8480", token: "super-secret-token-xyz")
        let summary = UniversalClipboardCompanion.safeSummary(cfg)
        XCTAssertFalse(summary.contains("super-secret-token-xyz"), "token must never appear in summaries")
        XCTAssertTrue(summary.contains("token=set"))
        XCTAssertTrue(summary.contains("my-mac.local:8480"))
    }
}
actor Box { var items: [URLRequest] = []; func add(_ r: URLRequest) { items.append(r) } }
