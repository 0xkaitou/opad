import XCTest
import WebKit
@testable import OPad

/// Game Vibes over Omarchy Sync (~/Games/vibes <-> Documents/Games/vibes) and offline play in a Browser tile.
@MainActor final class GameVibesSyncTests: XCTestCase {
    private var dir: URL!
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        defaults = UserDefaults(suiteName: "GameVibesSyncTests-" + UUID().uuidString)
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("GameVibesSyncTests-" + UUID().uuidString)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    override func tearDown() {
        try? FileManager.default.removeItem(at: dir)
        super.tearDown()
    }

    private func game(_ html: String, _ more: [String: String] = [:]) -> GameVibes.Game {
        var g: GameVibes.Game = ["index.html": Data(html.utf8)]
        for (k, v) in more { g[k] = Data(v.utf8) }
        return g
    }

    /// A host filesystem: files and folders by SFTP path (`Games/vibes/...` under the login folder, or absolute).
    private final class FakeHost {
        var files: [String: Data] = [:]
        var links: Set<String> = []
        var dirs: Set<String> = []
        var omarchyPath: String? = "/home/u/.local/share/omarchy"
        var writes: [String] = []
        var removes: [String] = []

        func put(_ path: String, _ data: Data) {
            files[path] = data
            var parent = (path as NSString).deletingLastPathComponent
            while !parent.isEmpty, parent != "/" { dirs.insert(parent); parent = (parent as NSString).deletingLastPathComponent }
        }
        func put(_ slug: String, _ game: GameVibes.Game) {
            for (k, v) in game { put("Games/vibes/\(slug)/\(k)", v) }
        }
        func game(_ slug: String) -> GameVibes.Game {
            var g: GameVibes.Game = [:]
            for (k, v) in files where k.hasPrefix("Games/vibes/\(slug)/") { g[String(k.dropFirst("Games/vibes/\(slug)/".count))] = v }
            return g
        }

        var io: OmarchySync.GameIO {
            OmarchySync.GameIO(
                list: { path in
                    var out: [String: GameVibes.HostEntry] = [:]
                    let prefix = path + "/"
                    for (k, v) in self.files where k.hasPrefix(prefix) && !k.dropFirst(prefix.count).contains("/") {
                        out[String(k.dropFirst(prefix.count))] = .file(size: UInt64(v.count))
                    }
                    for d in self.dirs where d.hasPrefix(prefix) && !d.dropFirst(prefix.count).contains("/") {
                        out[String(d.dropFirst(prefix.count))] = .directory
                    }
                    for l in self.links where l.hasPrefix(prefix) && !l.dropFirst(prefix.count).contains("/") {
                        out[String(l.dropFirst(prefix.count))] = .other
                    }
                    return out
                },
                read: { self.links.contains($0) ? nil : self.files[$0] },
                write: { data, path in self.writes.append(path); self.put(path, data) },
                remove: { path in self.removes.append(path); self.files[path] = nil },
                omarchyPath: { self.omarchyPath })
        }
    }

    private var docs: URL { dir.appendingPathComponent("Documents", isDirectory: true) }
    private var localThree: URL { GameVibes.localDirectory(in: docs).appendingPathComponent(GameVibes.threeJS) }

    // MARK: Pull

    func testPullBringsWholeGamesWithSubfoldersAndThreeJSFromOmarchyPath() async throws {
        let host = FakeHost()
        let checkmate = game("cm", ["icon.svg": "<svg/>", "scenes/candy.webp": "W", "scenes/orbital.webp": "O"])
        host.put("checkmate", checkmate)
        host.put("death-wish", game("dw", ["solve.js": "solve()"]))
        host.put("/home/u/.local/share/omarchy/default/games/vibes/three.min.js", Data("THREE".utf8))
        let result = try await OmarchySync.pullGames(io: host.io, documents: docs, host: "h", defaults: defaults)
        XCTAssertEqual(result.written, 2)
        XCTAssertTrue(result.three)
        XCTAssertEqual(GameVibes.localGame("checkmate", in: docs), checkmate)
        XCTAssertEqual(GameVibes.localGame("death-wish", in: docs)?["solve.js"], Data("solve()".utf8))
        XCTAssertEqual(try String(contentsOf: localThree, encoding: .utf8), "THREE")
        XCTAssertEqual(OmarchySync.gameItems(written: result.written, kept: result.beside, keptSuffix: "-host", three: result.three),
                       ["2 games", "three.js"])
        // Nothing new the second time.
        let again = try await OmarchySync.pullGames(io: host.io, documents: docs, host: "h", defaults: defaults)
        XCTAssertEqual(again.written, 0)
        XCTAssertFalse(again.three)
    }

    func testPullPrefersTheVibesFoldersThreeJSThenFallsBackToTheSystemCopy() async throws {
        let host = FakeHost()
        host.put("g", game("x"))
        host.put("Games/vibes/three.min.js", Data("VIBES".utf8))
        host.put("/home/u/.local/share/omarchy/default/games/vibes/three.min.js", Data("OMARCHY".utf8))
        _ = try await OmarchySync.pullGames(io: host.io, documents: docs, host: "h", defaults: defaults)
        XCTAssertEqual(try String(contentsOf: localThree, encoding: .utf8), "VIBES")

        try FileManager.default.removeItem(at: localThree)
        let packaged = FakeHost()
        packaged.put("g", game("x"))
        packaged.omarchyPath = nil
        packaged.put("/usr/share/omarchy/default/games/vibes/three.min.js", Data("SYSTEM".utf8))
        let result = try await OmarchySync.pullGames(io: packaged.io, documents: docs, host: "h2", defaults: defaults)
        XCTAssertTrue(result.three)
        XCTAssertEqual(try String(contentsOf: localThree, encoding: .utf8), "SYSTEM")

        // OPad's own three.min.js is never replaced.
        try Data("MINE".utf8).write(to: localThree)
        _ = try await OmarchySync.pullGames(io: host.io, documents: docs, host: "h", defaults: defaults)
        XCTAssertEqual(try String(contentsOf: localThree, encoding: .utf8), "MINE")
    }

    func testPullSkipsUnsafeNamesSymlinksAndBadFiles() async throws {
        let host = FakeHost()
        host.put("ok", game("fine", ["notes.md": "ignored", "deep/er/x.png": "too deep"]))
        host.put("Games/vibes/Bad.Slug/index.html", Data("x".utf8))
        host.put("Games/vibes/.hidden/index.html", Data("x".utf8))
        host.links.insert("Games/vibes/linked")
        host.put("linkpage", game("x"))
        host.links.insert("Games/vibes/linkpage/index.html")
        host.put("Games/vibes/noindex/icon.svg", Data("x".utf8))
        let result = try await OmarchySync.pullGames(io: host.io, documents: docs, host: "h", defaults: defaults)
        XCTAssertEqual(result.written, 1)
        XCTAssertEqual(GameVibes.localSlugs(in: docs), ["ok"])
        XCTAssertEqual(GameVibes.localGame("ok", in: docs), game("fine"))
    }

    func testPullTakesAHostEditOPadLeftAloneAndKeepsBothOtherwise() async throws {
        let host = FakeHost()
        host.put("g", game("v1"))
        _ = try await OmarchySync.pullGames(io: host.io, documents: docs, host: "h", defaults: defaults)
        host.put("g", game("v2", ["scenes/a.webp": "A"]))
        var r = try await OmarchySync.pullGames(io: host.io, documents: docs, host: "h", defaults: defaults)
        XCTAssertEqual(r.written, 1)
        XCTAssertEqual(GameVibes.localGame("g", in: docs), game("v2", ["scenes/a.webp": "A"]))
        try GameVibes.writeLocal(game("mine"), slug: "g", in: docs)
        host.put("g", game("theirs", ["scenes/a.webp": "A"]))
        r = try await OmarchySync.pullGames(io: host.io, documents: docs, host: "h", defaults: defaults)
        XCTAssertEqual(r.beside, 1)
        XCTAssertEqual(GameVibes.localGame("g", in: docs), game("mine"), "OPad's edit is never written over")
        XCTAssertEqual(GameVibes.localGame("g-host", in: docs), game("theirs", ["scenes/a.webp": "A"]))
    }

    // MARK: Push

    func testPushWritesNewGamesWithSubfoldersAndMakesSureThreeJSIsThere() async throws {
        let host = FakeHost()
        try GameVibes.writeLocal(game("mine", ["scenes/x.png": "P", "logic.js": "L"]), slug: "mine", in: docs)
        try GameVibes.writeLocal(game("two"), slug: "two", in: docs)
        try Data("LOCAL3".utf8).write(to: localThree)
        let r = try await OmarchySync.pushGames(documents: docs, io: host.io, host: "h", defaults: defaults)
        XCTAssertEqual(r.written, 2)
        XCTAssertTrue(r.three)
        XCTAssertEqual(host.game("mine"), game("mine", ["scenes/x.png": "P", "logic.js": "L"]))
        XCTAssertEqual(host.files["Games/vibes/three.min.js"], Data("LOCAL3".utf8), "no Omarchy copy on the host: OPad's goes")
        XCTAssertEqual(OmarchySync.gameItems(written: 1, kept: 0, keptSuffix: "-ipad", three: false), ["1 game"])
        XCTAssertEqual(OmarchySync.gameItems(written: r.written, kept: r.copies, keptSuffix: "-ipad", three: r.three), ["2 games", "three.js"])
        // The host's own three.min.js, when Omarchy ships one, is what goes into ~/Games/vibes.
        let other = FakeHost()
        other.put("/home/u/.local/share/omarchy/default/games/vibes/three.min.js", Data("OMARCHY".utf8))
        _ = try await OmarchySync.pushGames(documents: docs, io: other.io, host: "o", defaults: defaults)
        XCTAssertEqual(other.files["Games/vibes/three.min.js"], Data("OMARCHY".utf8))
    }

    func testPushNeverWritesOverAHostEditAndPutsOPadsBesideItAsIPadCopy() async throws {
        let host = FakeHost()
        try GameVibes.writeLocal(game("v1"), slug: "g", in: docs)
        _ = try await OmarchySync.pushGames(documents: docs, io: host.io, host: "h", defaults: defaults)
        // Both sides change it.
        host.put("g", game("host edit"))
        try GameVibes.writeLocal(game("ipad edit", ["scenes/s.webp": "S"]), slug: "g", in: docs)
        let r = try await OmarchySync.pushGames(documents: docs, io: host.io, host: "h", defaults: defaults)
        XCTAssertEqual(r.copies, 1)
        XCTAssertEqual(host.game("g"), game("host edit"), "the host's edit is preserved")
        XCTAssertEqual(host.game("g-ipad"), game("ipad edit", ["scenes/s.webp": "S"]))
        XCTAssertEqual(OmarchySync.gameItems(written: r.written, kept: r.copies, keptSuffix: "-ipad", three: false),
                       ["1 game kept beside (-ipad)"])
        // Pushing again changes nothing.
        host.writes = []
        let again = try await OmarchySync.pushGames(documents: docs, io: host.io, host: "h", defaults: defaults)
        XCTAssertEqual(again.copies, 0)
        XCTAssertFalse(host.writes.contains { $0.hasPrefix("Games/vibes/g") })
    }

    func testPushTakesOverAnUnchangedHostGameAndDropsFilesTheGameNoLongerHas() async throws {
        let host = FakeHost()
        try GameVibes.writeLocal(game("v1", ["old.js": "o", "scenes/a.webp": "A"]), slug: "g", in: docs)
        _ = try await OmarchySync.pushGames(documents: docs, io: host.io, host: "h", defaults: defaults)
        try GameVibes.writeLocal(game("v2"), slug: "g", in: docs)
        let r = try await OmarchySync.pushGames(documents: docs, io: host.io, host: "h", defaults: defaults)
        XCTAssertEqual(r.written, 1)
        XCTAssertEqual(host.game("g"), game("v2"))
        XCTAssertEqual(Set(host.removes), ["Games/vibes/g/old.js", "Games/vibes/g/scenes/a.webp"])
    }

    func testPushLeavesUnchangedStockGamesAndSymlinkedHostFoldersAlone() async throws {
        let host = FakeHost()
        let stock = game("stock neon")
        try GameVibes.writeLocal(stock, slug: "neon-swarm", in: docs)
        try GameVibes.writeLocal(game("edited cards"), slug: "cards", in: docs)
        try GameVibes.writeLocal(game("linked"), slug: "linked", in: docs)
        host.links.insert("Games/vibes/linked")
        let digests = ["neon-swarm": GameVibes.digest(stock), "cards": GameVibes.digest(game("stock cards"))]
        let r = try await OmarchySync.pushGames(documents: docs, io: host.io, host: "h", defaults: defaults, stock: digests)
        XCTAssertEqual(r.written, 1)
        XCTAssertEqual(host.game("neon-swarm"), [:], "an untouched stock game is Omarchy's own: not duplicated")
        XCTAssertEqual(host.game("cards"), game("edited cards"), "a stock game the user changed is theirs to push")
        XCTAssertFalse(host.writes.contains { $0.hasPrefix("Games/vibes/linked") }, "never written through a symlink")
    }

    // MARK: Export Bundle

    func testExportBundleCarriesTheUsersGamesUnderGamesVibes() throws {
        let wm = WindowManager(storage: dir)
        try GameVibes.writeLocal(game("<p>mine</p>", ["icon.svg": "<svg/>", "scenes/a.webp": "A"]), slug: "my-game", in: wm.documents)
        let stockRoot = GameVibes.stockDirectory(bundle: Bundle.main.bundleURL)
        let neon = try XCTUnwrap(GameVibes.readGame(at: stockRoot.appendingPathComponent("neon-swarm")))
        try GameVibes.writeLocal(neon, slug: "neon-swarm", in: wm.documents)
        let root = try wm.omarchySync.exportBundle()
        defer { try? FileManager.default.removeItem(at: root) }
        let base = root.appendingPathComponent("Games/vibes/my-game")
        XCTAssertEqual(try String(contentsOf: base.appendingPathComponent("index.html"), encoding: .utf8), "<p>mine</p>")
        XCTAssertEqual(try String(contentsOf: base.appendingPathComponent("icon.svg"), encoding: .utf8), "<svg/>")
        XCTAssertEqual(try String(contentsOf: base.appendingPathComponent("scenes/a.webp"), encoding: .utf8), "A")
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("Games/vibes/neon-swarm").path),
                       "an unchanged stock game is already on every Omarchy machine")
    }

    // MARK: Launcher

    func testTheLauncherListsGamesAndOpensOneThemedInABrowserTile() throws {
        let wm = WindowManager(storage: dir)
        XCTAssertTrue(wm.gameVibesItems().isEmpty)
        let apps = wm.buildOmarchyMenuRoot().children?.first { $0.id == "root.apps" }?.children ?? []
        let launcher = try XCTUnwrap(apps.first { $0.id == "apps.gamevibes" })
        XCTAssertEqual(launcher.label, "Game Vibes")
        XCTAssertEqual(launcher.action, .openPanel(GameVibes.panel))
        XCTAssertTrue(PickerPanels.names.contains(GameVibes.panel))

        GameVibes.seedStock(bundle: Bundle.main.bundleURL, documents: wm.documents, defaults: defaults)
        XCTAssertEqual(wm.gameVibesItems().map(\.label), ["Cards", "Checkmate", "Death Wish", "Neon Swarm"])
        XCTAssertEqual(wm.gameVibesItems().last?.action, .openGame(slug: "neon-swarm"))
        let id = try XCTUnwrap(wm.openGame("neon-swarm"))
        let tile = try XCTUnwrap(wm.desk.current.root?.layout(in: .unit).map(\.0).first { $0.id == id })
        XCTAssertEqual(tile.kind, .web)
        XCTAssertEqual(tile.webApp, true)
        XCTAssertTrue(wm.desk.current.isFullscreen, "Game Vibes opens fullscreen like a console")
        let address = try XCTUnwrap(tile.address)
        XCTAssertTrue(address.hasPrefix(GameVibes.localDirectory(in: wm.documents).appendingPathComponent("neon-swarm/index.html").absoluteString))
        XCTAssertTrue(address.contains("#palette="))
        XCTAssertNil(wm.openGame("../Notes"))
        XCTAssertNil(wm.openGame("missing"))

        // Running the Game Vibes launcher opens the interactive CRT picker (Games/vibes/index.html) fullscreen.
        wm.desk.current.toggleFullscreen()
        wm.run(GameVibes.panel)
        XCTAssertNil(wm.panel, "Game Vibes opens a fullscreen interactive picker tile, not the generic AppGrid modal")
        XCTAssertTrue(wm.desk.current.isFullscreen)
        let pickerTile = try XCTUnwrap(wm.currentTile)
        XCTAssertEqual(pickerTile.kind, .web)
        XCTAssertEqual(pickerTile.webApp, true)
        let pickerAddress = try XCTUnwrap(pickerTile.address)
        XCTAssertTrue(pickerAddress.hasPrefix(GameVibes.localDirectory(in: wm.documents).appendingPathComponent("index.html").absoluteString))
        XCTAssertTrue(pickerAddress.contains("#palette="))
    }

    // MARK: Browser

    private final class RecordingWebView: WKWebView {
        var fileLoads: [(url: URL, access: URL)] = []
        var requests: [URL] = []
        override func loadFileURL(_ URL: URL, allowingReadAccessTo readAccessURL: URL) -> WKNavigation? {
            fileLoads.append((URL, readAccessURL)); return nil
        }
        override func load(_ request: URLRequest) -> WKNavigation? { requests.append(request.url!); return nil }
    }

    func testABrowserTileReadsOnlyGamesVibesNeverDocuments() async throws {
        try GameVibes.writeLocal(game("x"), slug: "g", in: docs)
        let web = RecordingWebView(frame: .zero)
        let page = GameVibes.localDirectory(in: docs).appendingPathComponent("g/index.html")
        XCTAssertTrue(BrowserTile.startLoad(web, address: page.absoluteString + "#palette=%7B%7D", documents: docs))
        for _ in 0..<50 where web.fileLoads.isEmpty { try await Task.sleep(nanoseconds: 100_000_000) }
        let load = try XCTUnwrap(web.fileLoads.first, "loads once its file: fence is up")
        XCTAssertEqual(load.access.standardizedFileURL.path, GameVibes.localDirectory(in: docs).standardizedFileURL.path)
        XCTAssertNotEqual(load.access.standardizedFileURL.path, docs.standardizedFileURL.path)
        XCTAssertEqual(load.url.path, page.path)
        XCTAssertEqual(load.url.fragment, "palette=%7B%7D")

        // Anything else that is a file is refused: a note, a game's other file, a traversal.
        let note = docs.appendingPathComponent("Notes/secret.html")
        try FileManager.default.createDirectory(at: note.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("s".utf8).write(to: note)
        for address in [note.absoluteString, GameVibes.localDirectory(in: docs).appendingPathComponent("g/../../../Notes/secret.html").absoluteString,
                        "file:///etc/passwd"] {
            XCTAssertFalse(BrowserTile.startLoad(web, address: address, documents: docs), address)
        }
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(web.fileLoads.count, 1)
        XCTAssertTrue(BrowserTile.startLoad(web, address: "https://example.org/", documents: docs))
        XCTAssertEqual(web.requests, [URL(string: "https://example.org/")!])
    }

    // MARK: Playing the stock games for real

    /// Loads a stock game exactly as a Browser tile does, on screen, and reports every console error, uncaught
    /// exception and failed asset.
    private func play(_ slug: String, file: StaticString = #filePath, line: UInt = #line) async throws -> (WKWebView, UIWindow) {
        GameVibes.seedStock(bundle: Bundle.main.bundleURL, documents: docs, defaults: defaults)
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let watch = """
        window.__errors = [];
        const note = (kind, what) => window.__errors.push(kind + ': ' + String(what));
        addEventListener('error', e => {
          const t = e.target;
          if (t && t !== window && (t.src || t.href)) note('asset', t.src || t.href); else note('error', e.message);
        }, true);
        addEventListener('unhandledrejection', e => note('rejection', e.reason));
        const original = console.error.bind(console);
        console.error = (...args) => { note('console', args.join(' ')); original(...args); };
        """
        config.userContentController.addUserScript(WKUserScript(source: watch, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 1024, height: 768)
        let web = WKWebView(frame: window.bounds, configuration: config)
        window.addSubview(web)
        window.isHidden = false
        let wm = WindowManager(storage: dir)
        let address = try XCTUnwrap(GameVibes.launchAddress(slug, documents: docs, values: wm.theme.palette.values, light: wm.theme.isLight))
        XCTAssertTrue(BrowserTile.startLoad(web, address: address, documents: docs), file: file, line: line)
        let deadline = Date().addingTimeInterval(20)
        while Date() < deadline {
            try await Task.sleep(nanoseconds: 200_000_000)
            if (try? await web.evaluateJavaScript("document.readyState === 'complete' && typeof THREE === 'object'")) as? Bool == true { break }
        }
        try await Task.sleep(nanoseconds: 1_000_000_000)
        return (web, window)
    }

    private func value(_ web: WKWebView, _ js: String) async throws -> Any? { try await web.evaluateJavaScript(js) }

    /// The frame's screen (its module script keeps `state` private): the overlay showing, else playing.
    private func screen(_ web: WKWebView) async throws -> String? {
        try await value(web, "(document.querySelector('#title.show, #paused.show, #over.show, #help.show') || {id: 'playing'}).id") as? String
    }

    private func assertCleanAndThemed(_ web: WKWebView, file: StaticString = #filePath, line: UInt = #line) async throws {
        let errors = try await value(web, "window.__errors") as? [String]
        XCTAssertEqual(errors, [], file: file, line: line)
        let v1 = try await value(web, "typeof THREE") as? String
        XCTAssertEqual(v1, "object", "three.min.js loaded from ../", file: file, line: line)
        let v2 = try await value(web, "document.querySelectorAll('canvas').length > 0") as? Bool
        XCTAssertEqual(v2, true, file: file, line: line)
        let wm = WindowManager(storage: dir)
        let bg = String(format: "#%06x", wm.theme.palette.values["background"]! & 0xFFFFFF)
        let css = try await value(web, "getComputedStyle(document.documentElement).getPropertyValue('--background').trim().toLowerCase()") as? String
        XCTAssertEqual(css, bg, "the game took OPad's theme", file: file, line: line)
    }

    private func press(_ web: WKWebView, _ code: String, key: String) async throws {
        _ = try await value(web, "dispatchEvent(new KeyboardEvent('keydown', {code: '\(code)', key: '\(key)', bubbles: true})); 0")
        try await Task.sleep(nanoseconds: 300_000_000)
        _ = try await value(web, "dispatchEvent(new KeyboardEvent('keyup', {code: '\(code)', key: '\(key)', bubbles: true})); 0")
        try await Task.sleep(nanoseconds: 500_000_000)
    }

    func testNeonSwarmPlaysOfflineCleanThemedAndStartsFromTheKeyboard() async throws {
        let (web, window) = try await play("neon-swarm")
        defer { window.isHidden = true }
        try await assertCleanAndThemed(web)
        let v3 = try await screen(web)
        XCTAssertEqual(v3, "title")
        try await press(web, "Space", key: " ")
        let v4 = try await screen(web)
        XCTAssertEqual(v4, "playing", "Space starts a round")
        try await press(web, "Escape", key: "Escape")
        let v5 = try await screen(web)
        XCTAssertEqual(v5, "paused")
        let v6 = try await value(web, "window.__errors") as? [String]
        XCTAssertEqual(v6, [])
    }

    func testCheckmatePlaysOfflineWithItsSceneImagesCleanAndThemed() async throws {
        let (web, window) = try await play("checkmate")
        defer { window.isHidden = true }
        try await assertCleanAndThemed(web)
        // Every scene picture in scenes/ loads (a CSS background fails silently, so load each one).
        let loaded = try await web.callAsyncJavaScript("""
            const names = ['atelier', 'candy', 'orbital', 'woodland'];
            const sizes = await Promise.all(names.map(n => new Promise(done => {
              const img = new Image(); img.onload = () => done(img.naturalWidth); img.onerror = () => done(0);
              img.src = 'scenes/' + n + '.webp';
            })));
            return sizes.every(w => w > 0);
            """, contentWorld: .page) as? Bool
        XCTAssertEqual(loaded, true)
        // Nothing outside Games/vibes is readable from a game.
        let note = docs.appendingPathComponent("secret.png")
        try Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==")!.write(to: note)
        let escaped = try await web.callAsyncJavaScript("""
            return await new Promise(done => { const img = new Image(); img.onload = () => done(true); img.onerror = () => done(false);
              img.src = '../../../secret.png'; });
            """, contentWorld: .defaultClient) as? Bool
        XCTAssertEqual(escaped, false, "Documents itself stays out of a game's reach")
        try await press(web, "Space", key: " ")
        let v7 = try await screen(web)
        XCTAssertNotEqual(v7, "title", "the keyboard reaches the game")
        let v8 = try await value(web, "window.__errors") as? [String]
        XCTAssertEqual(v8, [])
    }

    func testLauncherFitsStripWithoutOverZoomAtIPadProViewport() async throws {
        // Reproduce a saved hostless browser zoom (`browser.zoom.local = 1.5`), which previously zoomed
        // file:// Game Vibes pages to 150% and pushed the canvas off-center.
        let localZoomKey = BrowserZoom.key(nil)
        let priorLocalZoom = UserDefaults.standard.object(forKey: localZoomKey)
        UserDefaults.standard.set(1.5, forKey: localZoomKey)
        defer {
            if let priorLocalZoom { UserDefaults.standard.set(priorLocalZoom, forKey: localZoomKey) }
            else { UserDefaults.standard.removeObject(forKey: localZoomKey) }
        }
        GameVibes.seedStock(bundle: Bundle.main.bundleURL, documents: docs, defaults: defaults)
        XCTAssertNotNil(GameVibes.writeLauncherIndex(bundle: Bundle.main.bundleURL, documents: docs))
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.preferredContentMode = .desktop
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 1389, height: 970)
        let web = TileWebView(frame: window.bounds, configuration: config)
        window.addSubview(web)
        window.isHidden = false
        defer { window.isHidden = true }
        let wm = WindowManager(storage: dir)
        let address = try XCTUnwrap(GameVibes.launcherAddress(documents: docs, values: wm.theme.palette.values, light: wm.theme.isLight))
        XCTAssertTrue(BrowserTile.startLoad(web, address: address, documents: docs))
        let deadline = Date().addingTimeInterval(15)
        while Date() < deadline {
            try await Task.sleep(nanoseconds: 200_000_000)
            if (try? await web.evaluateJavaScript("document.readyState === 'complete' && typeof SC === 'number'")) as? Bool == true { break }
        }
        try await Task.sleep(nanoseconds: 1_500_000_000)
        // Simulate didCommit running BrowserZoom.render(BrowserZoom.stored(for: web.url), in: web).
        XCTAssertEqual(BrowserZoom.stored(for: web.url), 1, "file:// Game Vibes must ignore browser.zoom.local")
        XCTAssertFalse(BrowserZoom.follows(web.url, changedHost: ""))
        BrowserZoom.render(BrowserZoom.stored(for: web.url), in: web)
        try await Task.sleep(nanoseconds: 400_000_000)
        let js = "(() => { const allVisible = hits.length === GAMES.length && hits.every(h => h.x - h.half >= 0 && h.x + h.half <= W); return JSON.stringify({iw: innerWidth, ih: innerHeight, vv: visualViewport ? visualViewport.scale : 1, sc: SC, W, H, bands: deck.bands.length, hits: hits.length, allVisible}); })()"
        let info = try await web.evaluateJavaScript(js) as? String
        let data = try XCTUnwrap(info?.data(using: .utf8))
        let obj = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(obj["iw"] as? Double ?? 0, 1389, accuracy: 1, "file:// Game Vibes must stay at full 1389pt layout width")
        XCTAssertEqual(obj["vv"] as? Double ?? 0, 1, accuracy: 0.01, "visualViewport.scale must remain 1.0")
        XCTAssertEqual(obj["sc"] as? Int, 2, "1389x970 iPad Pro viewport should keep SC=2 so the CRT picker is not over-zoomed")
        XCTAssertGreaterThanOrEqual(obj["W"] as? Double ?? 0, 550)
        XCTAssertEqual(obj["bands"] as? Int, 1)
        XCTAssertEqual(obj["allVisible"] as? Bool, true, "all 4 stock game icons must fit fully inside the viewport")
    }
}
