import XCTest

final class LocalSitesPreviewTests: XCTestCase {
    private var tmpDir: URL!
    private var sitesDir: URL!
    private var outsideSecret: URL!

    override func setUpWithError() throws {
        tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("opad-sites-test-\(UUID().uuidString)", isDirectory: true)
        sitesDir = tmpDir.appendingPathComponent("Sites", isDirectory: true)
        let demoDir = sitesDir.appendingPathComponent("demo", isDirectory: true)
        let hiddenDir = sitesDir.appendingPathComponent(".hidden", isDirectory: true)
        try FileManager.default.createDirectory(at: demoDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: hiddenDir, withIntermediateDirectories: true)

        try Data("<!doctype html><h1>Hello OPad</h1><link rel=stylesheet href=./style.css>".utf8)
            .write(to: demoDir.appendingPathComponent("index.html"))
        try Data("body { color: #7aa2f7; }".utf8)
            .write(to: demoDir.appendingPathComponent("style.css"))
        try Data("console.log('ready');".utf8)
            .write(to: demoDir.appendingPathComponent("app.js"))
        try Data("<svg xmlns='http://www.w3.org/2000/svg'></svg>".utf8)
            .write(to: demoDir.appendingPathComponent("logo.svg"))
        try Data("SECRET=1".utf8)
            .write(to: demoDir.appendingPathComponent(".env"))
        try Data("hidden".utf8)
            .write(to: hiddenDir.appendingPathComponent("index.html"))

        outsideSecret = tmpDir.appendingPathComponent("outside.txt")
        try Data("DO NOT LEAK".utf8).write(to: outsideSecret)
        try FileManager.default.createSymbolicLink(
            at: demoDir.appendingPathComponent("escape.txt"),
            withDestinationURL: outsideSecret
        )
    }

    override func tearDownWithError() throws {
        if let tmpDir { try? FileManager.default.removeItem(at: tmpDir) }
    }

    private func req(
        _ method: String = "GET",
        _ target: String,
        peer: String? = "127.0.0.1",
        headers: [String: String] = [:]
    ) -> HTTPRequest {
        HTTPRequest(method: method, target: target, headers: headers, body: Data(), peer: peer)
    }

    func testDirectoryRedirectsToTrailingSlashAndServesIndexAndAssetsWithNoStore() {
        // /sites -> 301 /sites/
        let rootRedir = LocalSitesPreview.handle(req("GET", "/sites"), sitesRoot: sitesDir)
        XCTAssertEqual(rootRedir.status, 301)
        XCTAssertEqual(rootRedir.headers["Location"], "/sites/")
        XCTAssertEqual(rootRedir.headers["Cache-Control"], "no-store")

        // /sites/ -> HTML directory listing showing demo/ and hiding .hidden/
        let rootList = LocalSitesPreview.handle(req("GET", "/sites/"), sitesRoot: sitesDir)
        XCTAssertEqual(rootList.status, 200)
        XCTAssertEqual(rootList.headers["Content-Type"], "text/html; charset=utf-8")
        XCTAssertEqual(rootList.headers["Cache-Control"], "no-store")
        let listingHTML = String(decoding: rootList.body, as: UTF8.self)
        XCTAssertTrue(listingHTML.contains("demo/"))
        XCTAssertFalse(listingHTML.contains(".hidden"))

        // /sites/demo -> 301 /sites/demo/ (preserves relative ./style.css paths)
        let dirRedir = LocalSitesPreview.handle(req("GET", "/sites/demo"), sitesRoot: sitesDir)
        XCTAssertEqual(dirRedir.status, 301)
        XCTAssertEqual(dirRedir.headers["Location"], "/sites/demo/")

        // /sites/demo/ serves index.html even when WKWebView sends Referer & Sec-Fetch headers from loopback
        let indexRes = LocalSitesPreview.handle(
            req("GET", "/sites/demo/", peer: "::1", headers: [
                "sec-fetch-mode": "navigate",
                "sec-fetch-site": "none",
                "referer": "http://127.0.0.1:8491/sites/"
            ]),
            sitesRoot: sitesDir
        )
        XCTAssertEqual(indexRes.status, 200)
        XCTAssertEqual(indexRes.headers["Content-Type"], "text/html; charset=utf-8")
        XCTAssertEqual(indexRes.headers["Cache-Control"], "no-store")
        XCTAssertTrue(String(decoding: indexRes.body, as: UTF8.self).contains("Hello OPad"))

        // CSS, JS, SVG MIME types + no-store
        let css = LocalSitesPreview.handle(req("GET", "/sites/demo/style.css"), sitesRoot: sitesDir)
        XCTAssertEqual(css.status, 200)
        XCTAssertEqual(css.headers["Content-Type"], "text/css; charset=utf-8")
        XCTAssertEqual(css.headers["Cache-Control"], "no-store")

        let js = LocalSitesPreview.handle(req("GET", "/sites/demo/app.js"), sitesRoot: sitesDir)
        XCTAssertEqual(js.status, 200)
        XCTAssertEqual(js.headers["Content-Type"], "application/javascript; charset=utf-8")

        let svg = LocalSitesPreview.handle(req("GET", "/sites/demo/logo.svg"), sitesRoot: sitesDir)
        XCTAssertEqual(svg.status, 200)
        XCTAssertEqual(svg.headers["Content-Type"], "image/svg+xml")

        // HEAD allowed; POST refused
        XCTAssertEqual(LocalSitesPreview.handle(req("HEAD", "/sites/demo/index.html"), sitesRoot: sitesDir).status, 200)
        XCTAssertEqual(LocalSitesPreview.handle(req("POST", "/sites/demo/index.html"), sitesRoot: sitesDir).status, 405)
    }

    func testPathTraversalEncodedTraversalDotfilesAndSymlinkEscapeAreBlocked() {
        for bad in [
            "/sites/../outside.txt",
            "/sites/demo/../../outside.txt",
            "/sites/%2e%2e/outside.txt",
            "/sites/demo/%2e%2e%2foutside.txt",
            "/sites/demo/.env",
            "/sites/.hidden/index.html",
            "/sites/demo/escape.txt"
        ] {
            let res = LocalSitesPreview.handle(req("GET", bad), sitesRoot: sitesDir)
            XCTAssertEqual(res.status, 403, "Expected 403 for \(bad), got \(res.status)")
        }
    }

    func testLoopbackOnlyUnauthAccessVersusRemoteRejectionInControlRouter() async {
        // External Control API completely disabled (`ControlConfig()`), yet loopback `/sites/` works
        // while remote peers and `/v1/*` stay strictly blocked!
        let disabledRouter = ControlRouter(config: ControlConfig(), host: "OPad", sitesRoot: sitesDir)

        for loopback in ["127.0.0.1", "::1", "::ffff:127.0.0.1"] {
            let ok = await disabledRouter.handle(req("GET", "/sites/demo/", peer: loopback)) { _ in ["ok": true] }
            XCTAssertEqual(ok.status, 200, "Loopback \(loopback) should load /sites/demo/")
        }

        for remote in ["192.168.1.25", "10.0.0.8", "100.64.1.2", nil] {
            let denied = await disabledRouter.handle(req("GET", "/sites/demo/", peer: remote)) { _ in ["ok": true] }
            XCTAssertEqual(denied.status, 403, "Unauthenticated non-loopback \(String(describing: remote)) must be refused")
        }

        // Relayed header refused even from 127.0.0.1
        let relayed = await disabledRouter.handle(
            req("GET", "/sites/demo/", peer: "127.0.0.1", headers: ["x-forwarded-for": "203.0.113.5"])
        ) { _ in ["ok": true] }
        XCTAssertEqual(relayed.status, 403)

        // Control API `/v1/*` remains 401 unauthorized when ControlConfig is disabled even from loopback!
        let apiDenied = await disabledRouter.handle(req("GET", "/v1/capabilities", peer: "127.0.0.1")) { _ in ["ok": true] }
        XCTAssertEqual(apiDenied.status, 401)

        // With valid Bearer token, an authorized remote peer can also read /sites/
        let authedRouter = ControlRouter(
            config: ControlConfig(enabled: true, port: 8491, token: "test-tok"),
            host: "OPad",
            sitesRoot: sitesDir
        )
        let remoteAuthed = await authedRouter.handle(
            req("GET", "/sites/demo/", peer: "100.64.1.2", headers: ["authorization": "Bearer test-tok"])
        ) { _ in ["ok": true] }
        XCTAssertEqual(remoteAuthed.status, 200)
    }
}
