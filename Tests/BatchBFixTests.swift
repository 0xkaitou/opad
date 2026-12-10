import XCTest
import CoreGraphics

/// Batch B re-gate of cb18478: the fixes that are pure logic.
final class BatchBFixTests: XCTestCase {
    override func tearDown() { AppIconResolver.user = UserAppIcons(); super.tearDown() }

    // MARK: P0-1: keys owed to a big note are not written off under load

    func testABigNoteBurstIsNotWrittenOffAtOneSecond() {
        XCTAssertGreaterThanOrEqual(KeyOrder<String>.bigNoteTimeout, 3.0)
        var order = KeyOrder<String>()
        for i in 0..<160 { order.sent(at: Double(i) * 0.02, patience: KeyOrder<String>.bigNoteTimeout) }
        // The editor took 144 of them, then went quiet for 1.5 s (load 6): ⌥W must still wait for the last 16.
        for i in 0..<144 { order.arrived(at: 3.2 + Double(i) * 0.001) }
        XCTAssertFalse(order.admitChord("close", at: 3.4))
        XCTAssertEqual(order.release(at: 3.4 + 1.5), [], "1.5 s of quiet is not the end of a 3 MB note's backlog")
        XCTAssertEqual(order.pending, 16)
        for i in 0..<16 { order.arrived(at: 5.0 + Double(i) * 0.001) }
        XCTAssertEqual(order.release(at: 5.1), ["close"], "⌥W runs once the tail landed")
    }

    // MARK: P0-1 / P0-2: a reopening big note is waited on, its keys never sent by the tile route at 2 s

    func testKeysForANotesTileWaitLongerForItsEditor() {
        XCTAssertEqual(HeldReplay.step(registers: true, claimed: false, waited: 2.5, limit: HeldReplay.notesWait), .wait)
        XCTAssertEqual(HeldReplay.step(registers: true, claimed: true, waited: 2.5, limit: HeldReplay.notesWait), .deliver)
        XCTAssertEqual(HeldReplay.step(registers: true, claimed: false, waited: HeldReplay.notesWait, limit: HeldReplay.notesWait), .giveUp)
        XCTAssertEqual(HeldReplay.step(registers: true, claimed: false, waited: 2.5), .giveUp, "other tiles keep the 2 s wait")
    }

    // MARK: P1: one-finger edge pull

    func testTheEdgeBandReachesWhereFingersLand() {
        XCTAssertEqual(WebEdgePan.edge(x: 24, width: 900), .back, "g's misses started at x 16-24")
        XCTAssertEqual(WebEdgePan.edge(x: 900 - 24, width: 900), .forward)
        XCTAssertNil(WebEdgePan.edge(x: 40, width: 900))
    }

    // MARK: P1: capture overlays

    func testOnlyAnOverlayOverTheShotIsHidden() {
        let shot = CGRect(x: 10, y: 50, width: 600, height: 800)
        let toasts = CGRect(x: 900, y: 40, width: 300, height: 120)
        XCTAssertFalse(CaptureOverlayCheck.hides(overlays: [toasts], target: shot), "toasts elsewhere stay up")
        XCTAssertTrue(CaptureOverlayCheck.hides(overlays: [toasts], target: CGRect(x: 0, y: 0, width: 1300, height: 900)))
        XCTAssertTrue(CaptureOverlayCheck.hides(overlays: [.infinite], target: shot), "a frame not known yet counts as over it")
        XCTAssertFalse(CaptureOverlayCheck.hides(overlays: [], target: shot))
    }

    // MARK: P2: header names, locked titles

    func testHeaderNamesAreTrimmed() throws {
        let raw = Data("GET /v1/state HTTP/1.1\r\nOrigin : http://evil.example\r\nHost: x\r\n\r\n".utf8)
        guard case .request(let req, _) = HTTPRequest.parse(raw) else { return XCTFail() }
        XCTAssertEqual(req.headers["origin"], "http://evil.example")
        XCTAssertTrue(ControlPeer.isBrowserOrRelayed(req.headers))
        XCTAssertTrue(ControlPeer.isBrowserOrRelayed(["Origin ": "http://x"]))
    }

    func testWindowTitlesAreHiddenWhileLocked() throws {
        func state(locked: Bool) -> ControlSightState {
            ControlSightState(host: "ipad", locked: locked, active: 1, monitors: [],
                              spaces: [.init(id: 1, monitor: "m", windows: [.init(kind: "notes", title: "Taxes 2026", id: "a", isPrivate: false)])])
        }
        func titles(_ json: [String: Any]) -> [String] {
            ((json["workspaces"] as? [[String: Any]]) ?? []).flatMap { ($0["windows"] as? [[String: Any]]) ?? [] }.compactMap { $0["title"] as? String }
        }
        XCTAssertEqual(titles(state(locked: false).json), ["Taxes 2026"])
        XCTAssertEqual(titles(state(locked: true).json), [""])
    }

    // MARK: P2: a configured web app is itself, never the Browser glyph

    func testAConfiguredWebAppWithoutAnIconShowsItsInitial() {
        AppIconResolver.user = UserAppIcons(entries: [.init(kind: .web, name: "Mail", url: "https://mail.example.test/", icon: nil)], files: [])
        XCTAssertEqual(AppIconResolver.running(webURL: "https://mail.example.test/inbox"), .monogram("M"))
        XCTAssertNil(AppIconResolver.running(webURL: "https://other.example.test/"), "a plain page keeps the Browser glyph")
    }
}
