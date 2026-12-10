import XCTest
@testable import OPad

/// A config PUT through the file server's router reaches a real WindowManager and is applied at once; a later
/// saveConfig never writes over an external edit it has not applied; a broken file is not applied.
@MainActor final class ConfigHotReloadIntegrationTests: XCTestCase {
    private var dir: URL!
    override func setUp() {
        super.setUp()
        dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    override func tearDown() {
        try? FileManager.default.removeItem(at: dir)
        super.tearDown()
    }

    private var file: URL { dir.appendingPathComponent(Config.fileName) }

    /// The listener's own router (FileServerController.router) over `dir` as Documents, wired to `wm`.
    private func put(_ body: String, into wm: WindowManager, path: String = "/Documents/omarchy-pad.json") -> Int {
        let router = FileServerController.router(roots: [("Documents", dir)], token: "t") { [weak wm] in wm?.reloadConfigFromDisk() }
        let raw = "PUT \(path) HTTP/1.1\r\nAuthorization: Bearer t\r\nContent-Length: \(body.utf8.count)\r\n\r\n\(body)"
        guard case .request(let req, _) = HTTPRequest.parse(Data(raw.utf8)) else { XCTFail("parse"); return 0 }
        return router.handle(req).status
    }
    /// The router hands the reload to the main actor; let it run.
    private func drain() async { for _ in 0..<5 { await Task.yield() } ; try? await Task.sleep(nanoseconds: 50_000_000) }

    func testAConfigPutIsAppliedLive() async throws {
        let wm = WindowManager(storage: dir)
        XCTAssertNil(wm.config.dictation)
        XCTAssertEqual(put(#"{"dock":{"position":"left"},"dictation":{"endpointURL":"http://a.example","fallbackEndpoints":["http://b.example"]}}"#, into: wm), 201)
        await drain()
        XCTAssertEqual(wm.config.dock?.position, "left")
        XCTAssertEqual(wm.config.dictation?.endpoints.map(\.host), ["a.example", "b.example"])
        XCTAssertEqual(wm.dictation.engineConfig?.fallbackEndpoints, ["http://b.example"], "applied through config's didSet")
        XCTAssertEqual(wm.notice, "Settings reloaded from \(Config.fileName)")

        // A save after the reload keeps the external values and adds its own.
        wm.config.dock?.autohide = true
        try wm.saveConfig()
        let saved = try Config.decode(Data(contentsOf: file))
        XCTAssertEqual(saved.dock?.position, "left")
        XCTAssertEqual(saved.dock?.autohide, true)
    }

    func testSaveNeverOverwritesAnExternalEditItHasNotApplied() throws {
        let wm = WindowManager(storage: dir)
        try wm.saveConfig()
        // Written behind the shell's back (no reload has run yet).
        try Data(#"{"dock":{"position":"right"}}"#.utf8).write(to: file)
        wm.config.dock = DockConfig(position: "bottom")
        XCTAssertThrowsError(try wm.saveConfig())
        XCTAssertEqual(try Config.decode(Data(contentsOf: file)).dock?.position, "right", "the external edit is still on disk")
        XCTAssertEqual(wm.config.dock?.position, "right", "and is what the shell runs now")
        XCTAssertTrue(wm.notice.contains("changed on disk"))
        // Now in step: the next save writes.
        wm.config.dock?.autohide = true
        XCTAssertNoThrow(try wm.saveConfig())
        XCTAssertEqual(try Config.decode(Data(contentsOf: file)).dock?.autohide, true)
    }

    func testABrokenOrForeignPutIsNotApplied() async throws {
        let wm = WindowManager(storage: dir)
        wm.config.dock = DockConfig(position: "left")
        try wm.saveConfig()
        wm.notice = ""
        XCTAssertEqual(put("{ not json", into: wm), 204)
        await drain()
        XCTAssertEqual(wm.config.dock?.position, "left", "invalid JSON never reaches the shell")
        XCTAssertEqual(wm.notice, "")
        XCTAssertEqual(put(#"{"hosts":[{"name":"","hostname":"","username":""}]}"#, into: wm), 204)
        wm.reloadConfigFromDisk() // JSON but not a valid config: the reload refuses it
        XCTAssertEqual(wm.config.dock?.position, "left")
        XCTAssertTrue(wm.notice.contains("not applied"))
        XCTAssertEqual(put(#"{"dock":{"position":"right"}}"#, into: wm, path: "/Documents/other.json"), 201)
        await drain()
        XCTAssertEqual(wm.config.dock?.position, "left", "another file is just a file")
    }

    /// A fresh install has no omarchy-pad.json yet: a shell.json dropped into Documents (or pulled) still applies.
    func testShellJSONAloneAppliesOnAFreshInstall() throws {
        let wm = WindowManager(storage: dir)
        try? FileManager.default.removeItem(at: file)
        XCTAssertFalse(wm.reloadConfigFromDisk(), "nothing on disk: nothing to apply")
        let shell = #"{"bar":{"position":"bottom"},"dock":{"position":"left","autohide":true},"idle":{"lock":600}}"#
        try Data(shell.utf8).write(to: dir.appendingPathComponent(ShellJSON.fileName))
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        XCTAssertTrue(wm.reloadConfigFromDisk())
        XCTAssertEqual(wm.config.dock?.position, "left")
        XCTAssertEqual(wm.config.dock?.autohide, true)
        XCTAssertEqual(wm.config.bar?.position, "bottom")
        XCTAssertEqual(wm.config.lock?.afterMinutes, 10)
        XCTAssertEqual(wm.notice, "Settings reloaded from shell.json")
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path), "reloading does not invent omarchy-pad.json")
    }
}
