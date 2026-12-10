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
        let basic = "Basic " + Data("u:secret".utf8).base64EncodedString()
        XCTAssertEqual(router.handle(req("GET", "/", headers: ["authorization": basic], auth: false)).status, 200)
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
}
