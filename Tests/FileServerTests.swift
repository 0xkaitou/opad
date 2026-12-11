import XCTest

final class FileServerTests: XCTestCase {
    var dir: URL!
    var router: FileServerRouter!
    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("fs-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        router = FileServerRouter(roots: [("Documents", dir)], token: "secret")
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }
    func req(_ m: String, _ p: String, body: String = "", headers: [String: String] = [:], auth: Bool = true) -> HTTPRequest {
        var h = headers; if auth { h["authorization"] = "Bearer secret" }
        return HTTPRequest(method: m, target: p, headers: h, body: Data(body.utf8))
    }
    func testAuthRequired() {
        XCTAssertEqual(router.handle(req("GET", "/", auth: false)).status, 401)
        XCTAssertEqual(router.handle(req("GET", "/", headers: ["authorization": "Bearer nope"], auth: false)).status, 401)
        XCTAssertEqual(FileServerRouter(roots: [], token: "").handle(req("GET", "/")).status, 401, "empty token never authorizes")
        let basicPass = "Basic " + Data("u:secret".utf8).base64EncodedString()
        XCTAssertEqual(router.handle(req("GET", "/", headers: ["authorization": basicPass], auth: false)).status, 200)
        // macOS Finder / Linux dav:// / Windows Explorer may pass the token in either Username or Password.
        let basicUserEmptyPass = "Basic " + Data("secret:".utf8).base64EncodedString()
        XCTAssertEqual(router.handle(req("GET", "/", headers: ["authorization": basicUserEmptyPass], auth: false)).status, 200)
        let basicUserAnyPass = "Basic " + Data("secret:ignored".utf8).base64EncodedString()
        XCTAssertEqual(router.handle(req("GET", "/", headers: ["authorization": basicUserAnyPass], auth: false)).status, 200)
        let basicWrong = "Basic " + Data("wrong:nope".utf8).base64EncodedString()
        XCTAssertEqual(router.handle(req("GET", "/", headers: ["authorization": basicWrong], auth: false)).status, 401)
    }

    func testMountInfoURLsAndTokenGeneration() {
        let guide = FileServerMountInfo.mountGuide(ip: "192.168.1.42", port: 8490, rootName: "Documents")
        XCTAssertEqual(guide.httpURL, "http://192.168.1.42:8490/Documents")
        XCTAssertEqual(guide.davURL, "dav://192.168.1.42:8490/Documents")
        XCTAssertEqual(guide.macOSCommand, "⌘K → http://192.168.1.42:8490/Documents")
        XCTAssertEqual(guide.linuxCommand, "dav://192.168.1.42:8490/Documents")
        XCTAssertEqual(guide.windowsCommand, "Map Network Drive → http://192.168.1.42:8490/Documents")

        let fallback = FileServerMountInfo.mountGuide(ip: "   ", port: 9000, rootName: "/Notes/")
        XCTAssertEqual(fallback.httpURL, "http://<ipad-ip>:9000/Notes")
        XCTAssertEqual(fallback.davURL, "dav://<ipad-ip>:9000/Notes")

        let t1 = FileServerMountInfo.generateToken()
        let t2 = FileServerMountInfo.generateToken()
        XCTAssertEqual(t1.count, 24)
        XCTAssertNotEqual(t1, t2)
    }
    func testPutGetDeleteMkcolRange() throws {
        XCTAssertEqual(router.handle(req("MKCOL", "/Documents/notes")).status, 201)
        XCTAssertEqual(router.handle(req("PUT", "/Documents/notes/a%20b.txt", body: "hello world")).status, 201)
        XCTAssertEqual(router.handle(req("PUT", "/Documents/notes/a%20b.txt", body: "hello world")).status, 204)
        let get = router.handle(req("GET", "/Documents/notes/a%20b.txt"))
        XCTAssertEqual(String(data: get.body, encoding: .utf8), "hello world")
        let part = router.handle(req("GET", "/Documents/notes/a%20b.txt", headers: ["range": "bytes=6-"]))
        XCTAssertEqual(part.status, 206); XCTAssertEqual(String(data: part.body, encoding: .utf8), "world")
        XCTAssertEqual(router.handle(req("GET", "/Documents/notes/a%20b.txt", headers: ["range": "bytes=99-"])).status, 416)
        let idx = try JSONSerialization.jsonObject(with: router.handle(req("GET", "/Documents/notes")).body) as! [String: Any]
        XCTAssertEqual((idx["entries"] as! [[String: Any]]).first?["name"] as? String, "a b.txt")
        XCTAssertEqual(router.handle(req("DELETE", "/Documents/notes/a%20b.txt")).status, 204)
        XCTAssertEqual(router.handle(req("GET", "/Documents/notes/a%20b.txt")).status, 404)
        XCTAssertEqual(router.handle(req("DELETE", "/Documents")).status, 403)
        XCTAssertEqual(router.handle(req("PUT", "/Documents/missing/x", body: "1")).status, 409)
    }
    func testTraversalRefused() throws {
        XCTAssertEqual(router.handle(req("GET", "/Documents/../etc/passwd")).status, 404)
        XCTAssertEqual(router.handle(req("GET", "/Documents/%2e%2e/x")).status, 404)
        let outside = FileManager.default.temporaryDirectory.appendingPathComponent("out-" + UUID().uuidString)
        try Data("x".utf8).write(to: outside)
        try FileManager.default.createSymbolicLink(at: dir.appendingPathComponent("link"), withDestinationURL: outside)
        XCTAssertEqual(router.handle(req("GET", "/Documents/link")).status, 404, "symlink escape refused")
        XCTAssertEqual(router.handle(req("GET", "/Nope/x")).status, 404)
    }
    func testPropfind() {
        _ = router.handle(req("PUT", "/Documents/f.txt", body: "abc"))
        let r = router.handle(req("PROPFIND", "/Documents", headers: ["depth": "1"]))
        XCTAssertEqual(r.status, 207)
        let xml = String(data: r.body, encoding: .utf8)!
        XCTAssertTrue(xml.contains("<D:href>/Documents/</D:href>") && xml.contains("/Documents/f.txt") && xml.contains("<D:getcontentlength>3"))
    }
    func testParser() {
        let raw = Data("PUT /Documents/a HTTP/1.1\r\nHost: x\r\nContent-Length: 5\r\nAuthorization: Bearer t\r\n\r\nhel".utf8)
        guard case .need = HTTPRequest.parse(raw) else { return XCTFail("needs more body") }
        guard case .request(let r, let used) = HTTPRequest.parse(raw + Data("lo".utf8)) else { return XCTFail("complete") }
        XCTAssertEqual(r.method, "PUT"); XCTAssertEqual(r.body, Data("hello".utf8)); XCTAssertEqual(used, raw.count + 2)
        XCTAssertEqual(r.headers["authorization"], "Bearer t")
        guard case .invalid = HTTPRequest.parse(Data("garbage\r\n\r\n".utf8)) else { return XCTFail("invalid") }
    }

    func testWebDAVClass2OptionsLockProppatchMoveCopyAndChunkedPut() {
        let opt = router.handle(req("OPTIONS", "/Documents"))
        XCTAssertEqual(opt.status, 200)
        XCTAssertEqual(opt.headers["DAV"], "1, 2")
        XCTAssertTrue(opt.headers["Allow"]?.contains("LOCK") == true)
        XCTAssertTrue(opt.headers["Allow"]?.contains("MOVE") == true)

        // LOCK on non-existent file creates 0-byte placeholder (RFC 4918 / macOS mount_webdav)
        let locked = router.handle(req("LOCK", "/Documents/finder.txt"))
        XCTAssertEqual(locked.status, 201)
        XCTAssertTrue(locked.headers["Lock-Token"]?.hasPrefix("<opaquelocktoken:") == true)
        XCTAssertTrue(String(data: locked.body, encoding: .utf8)?.contains("<D:activelock>") == true)

        // Chunked PUT parsing (macOS mount_webdav uses Transfer-Encoding: chunked)
        let chunkedRaw = Data(
            "PUT /Documents/finder.txt HTTP/1.1\r\nHost: localhost\r\nAuthorization: Bearer secret\r\nTransfer-Encoding: chunked\r\n\r\n5\r\nhello\r\n6\r\n world\r\n0\r\n\r\n".utf8
        )
        guard case let .request(parsed, _) = HTTPRequest.parse(chunkedRaw) else {
            return XCTFail("Expected chunked request to parse")
        }
        XCTAssertEqual(String(data: parsed.body, encoding: .utf8), "hello world")
        XCTAssertEqual(router.handle(parsed).status, 204)

        // PROPPATCH & UNLOCK
        XCTAssertEqual(router.handle(req("PROPPATCH", "/Documents/finder.txt")).status, 207)
        XCTAssertEqual(router.handle(req("UNLOCK", "/Documents/finder.txt")).status, 204)

        // PROPFIND includes creationdate, etag, contenttype
        let pf = router.handle(req("PROPFIND", "/Documents/finder.txt", headers: ["depth": "0"]))
        XCTAssertEqual(pf.status, 207)
        let xml = String(data: pf.body, encoding: .utf8) ?? ""
        XCTAssertTrue(xml.contains("<D:creationdate>"))
        XCTAssertTrue(xml.contains("<D:getetag>"))
        XCTAssertTrue(xml.contains("<D:getcontenttype>text/plain"))

        // COPY + MOVE with Overwrite check
        XCTAssertEqual(router.handle(req("COPY", "/Documents/finder.txt", headers: ["destination": "http://127.0.0.1:8490/Documents/copy.txt"])).status, 201)
        XCTAssertEqual(router.handle(req("MOVE", "/Documents/copy.txt", headers: ["destination": "/Documents/finder.txt", "overwrite": "F"])).status, 412)
        XCTAssertEqual(router.handle(req("MOVE", "/Documents/copy.txt", headers: ["destination": "/Documents/moved.txt"])).status, 201)
        XCTAssertEqual(String(data: router.handle(req("GET", "/Documents/moved.txt")).body, encoding: .utf8), "hello world")
        XCTAssertEqual(router.handle(req("GET", "/Documents/copy.txt")).status, 404)
    }
}
