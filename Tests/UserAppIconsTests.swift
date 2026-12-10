import XCTest

/// The user's own app icons in Documents/icons/: an `icon` field names a plain PNG there (never a path out of it), an
/// app without one finds "<slug>.png", a running web app finds its configured app by the most specific URL, and the
/// config stays backward compatible.
final class UserAppIconsTests: XCTestCase {
    private var dir: URL!
    override func setUp() {
        super.setUp()
        dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try? FileManager.default.createDirectory(at: dir.appendingPathComponent("icons"), withIntermediateDirectories: true)
    }
    override func tearDown() {
        try? FileManager.default.removeItem(at: dir)
        AppIconResolver.user = UserAppIcons()
        super.tearDown()
    }
    private func touch(_ names: String...) {
        for n in names { FileManager.default.createFile(atPath: dir.appendingPathComponent("icons/\(n)").path, contents: Data([0])) }
    }

    func testIconFieldIsAPlainFileNameNeverAPath() {
        XCTAssertEqual(UserAppIcons.sanitized("board"), "board.png")
        XCTAssertEqual(UserAppIcons.sanitized(" board.png "), "board.png")
        XCTAssertEqual(UserAppIcons.sanitized("My Board_2"), "My Board_2.png")
        for bad in ["../board", "..", "a/b", "/abs/board.png", "a\\b", ".hidden", "", ".png", "a..b", "x\u{0}y", "x\ny", "~/x"] {
            XCTAssertNil(UserAppIcons.sanitized(bad), bad)
        }
    }

    func testSlugIsLowercaseHyphenated() {
        XCTAssertEqual(UserAppIcons.slug("My App"), "my-app")
        XCTAssertEqual(UserAppIcons.slug("  Board (Dev) 2 "), "board-dev-2")
        XCTAssertEqual(UserAppIcons.slug("--"), "")
    }

    func testExplicitIconThenSlugThenNothing() {
        touch("custom.png", "my-board.png", "notes-tui.png")
        var config = Config()
        config.webApps = [WebPreset(name: "My Board", url: "https://example.test:5443/boards", icon: "custom"),
                          WebPreset(name: "Other", url: "https://other.test/", icon: "missing.png")]
        config.tuiApps = [TUIAppEntry(name: "Notes TUI", command: "nvim")]
        config.guiApps = [GuiAppPreset(name: "Paint", command: "paint", icon: "../custom")]
        let icons = UserAppIcons(config: config, documents: dir)
        let path = { (n: String) in self.dir.appendingPathComponent("icons/\(n)").path }
        XCTAssertEqual(icons.icon(kind: .web, name: "My Board"), .file(path("custom.png"), 0), "the explicit field first")
        XCTAssertNil(icons.icon(kind: .web, name: "Other"), "a missing explicit file, and no slug file: none")
        XCTAssertEqual(icons.icon(kind: .tui, name: "notes tui"), .file(path("notes-tui.png"), 0), "by slug, any case")
        XCTAssertNil(icons.icon(kind: .gui, name: "Paint"), "a traversal is refused, and paint.png is not there")
        touch("my-board.png")
        var noField = config; noField.webApps?[0].icon = nil
        XCTAssertEqual(UserAppIcons(config: noField, documents: dir).icon(kind: .web, name: "My Board"), .file(path("my-board.png"), 0))
        XCTAssertNil(UserAppIcons(config: config, documents: nil).icon(kind: .web, name: "My Board"), "no documents folder")
    }

    func testMenuRowsTakeTheUsersIconBeforeTheShells() {
        touch("youtube.png", "my-board.png")
        var config = Config()
        config.webApps = [WebPreset(name: "My Board", url: "https://example.test:5443/boards"),
                          WebPreset(name: "YouTube", url: "https://youtube.com")]
        AppIconResolver.user = UserAppIcons(config: config, documents: dir)
        let board = OmarchyMenuItem(id: "apps.web.my board", icon: "󰖟", label: "My Board")
        guard case .file(let p, _)? = AppIconResolver.icon(for: board) else { return XCTFail("custom icon") }
        XCTAssertTrue(p.hasSuffix("/icons/my-board.png"))
        let yt = OmarchyMenuItem(id: "apps.web.youtube", icon: "󰖟", label: "YouTube")
        guard case .file? = AppIconResolver.icon(for: yt) else { return XCTFail("a user file beats the bundled PNG") }
        let plain = OmarchyMenuItem(id: "apps.web.plain", icon: "󰖟", label: "Plain")
        XCTAssertEqual(AppIconResolver.icon(for: plain), .monogram("P"), "nothing there: as before")
        XCTAssertEqual(AppIconResolver.icon(for: OmarchyMenuItem(id: "apps.terminal", icon: "󰆍", label: "Terminal")),
                       AppIconResolver.icon(app: "Terminal"), "stock rows are never looked up")
    }

    func testRunningWebAppMatchesTheMostSpecificConfiguredURL() {
        touch("boards.png", "root.png")
        var config = Config()
        config.webApps = [WebPreset(name: "Root", url: "https://example.test:5443/", icon: "root"),
                          WebPreset(name: "Boards", url: "https://example.test:5443/boards", icon: "boards"),
                          WebPreset(name: "Plain Maps", url: "https://www.google.com/maps")]
        let icons = UserAppIcons(config: config, documents: dir)
        XCTAssertEqual(icons.webApp(for: "https://example.test:5443/boards/42?x=1")?.name, "Boards")
        XCTAssertEqual(icons.webApp(for: "https://example.test:5443/boards")?.name, "Boards")
        XCTAssertEqual(icons.webApp(for: "https://example.test:5443/boardsx")?.name, "Root", "a path prefix is whole segments")
        XCTAssertEqual(icons.webApp(for: "https://example.test:5443/")?.name, "Root")
        XCTAssertNil(icons.webApp(for: "https://example.test/boards"), "another port is another app")
        XCTAssertNil(icons.webApp(for: "http://example.test:5443/boards"), "another scheme is another app")
        AppIconResolver.user = icons
        guard case .file(let p, _)? = AppIconResolver.running(webURL: "https://example.test:5443/boards/1") else { return XCTFail() }
        XCTAssertTrue(p.hasSuffix("/boards.png"))
        XCTAssertEqual(AppIconResolver.running(webURL: "https://www.google.com/maps/place/x"), AppIconResolver.known(app: "Google Maps"),
                       "a configured app with no file keeps the shell's icon")
        XCTAssertEqual(AppIconResolver.running(tui: "htop"), AppIconResolver.known(app: "htop"))
    }

    func testOldConfigsDecodeAndSaveWithoutTheField() throws {
        let old = #"{"webApps":[{"name":"A","url":"https://a.test"}],"tuiApps":[{"name":"T","command":"top"}],"guiApps":[{"name":"G","command":"g"}]}"#
        let config = try Config.decode(Data(old.utf8))
        XCTAssertNil(config.webApps?[0].icon); XCTAssertNil(config.tuiApps?[0].icon); XCTAssertNil(config.guiApps?[0].icon)
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(config), as: UTF8.self).contains("\"icon\""))
        let new = try Config.decode(Data(#"{"webApps":[{"name":"A","url":"https://a.test","icon":"a"}],"tuiApps":[{"name":"T","command":"top","icon":"t.png"}]}"#.utf8))
        XCTAssertEqual(new.webApps?[0].icon, "a"); XCTAssertEqual(new.tuiApps?[0].icon, "t.png")
    }

    func testFileServerMakesTheIconsFolderAndReportsTheWrite() throws {
        try FileManager.default.removeItem(at: dir.appendingPathComponent("icons"))
        final class Seen: @unchecked Sendable { var parts: [[String]] = [] }
        let seen = Seen()
        var router = FileServerRouter(roots: [("Documents", dir)], token: "t")
        router.onWrite = { parts, _ in seen.parts.append(parts) }
        func put(_ path: String) -> Int {
            let raw = "PUT \(path) HTTP/1.1\r\nAuthorization: Bearer t\r\nContent-Length: 1\r\n\r\nx"
            guard case .request(let req, _) = HTTPRequest.parse(Data(raw.utf8)) else { XCTFail("parse"); return 0 }
            return router.handle(req).status
        }
        XCTAssertEqual(put("/Documents/icons/my-board.png"), 201)
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("icons/my-board.png").path))
        XCTAssertEqual(put("/Documents/other/x.png"), 409, "only the icons folder is made on demand")
        XCTAssertEqual(put("/Documents/icons/../escape.png"), 404)
        XCTAssertTrue(UserIconWrite.applies(parts: ["Documents", "icons", "my-board.png"]))
        XCTAssertFalse(UserIconWrite.applies(parts: ["Documents", "icons", "notes.txt"]))
        XCTAssertFalse(UserIconWrite.applies(parts: ["Documents", "icons", "sub", "a.png"]))
        XCTAssertFalse(UserIconWrite.applies(parts: ["Documents", "icons", ".hidden.png"]))
        XCTAssertEqual(seen.parts, [["Documents", "icons", "my-board.png"]])
    }
}
