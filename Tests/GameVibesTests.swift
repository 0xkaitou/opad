import XCTest
import Foundation

final class GameVibesTests: XCTestCase {
    private var docs: URL!

    override func setUp() {
        super.setUp()
        docs = FileManager.default.temporaryDirectory.appendingPathComponent("GameVibesTests-" + UUID().uuidString)
            .appendingPathComponent("Documents", isDirectory: true)
        try? FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)
    }
    override func tearDown() {
        try? FileManager.default.removeItem(at: docs.deletingLastPathComponent())
        super.tearDown()
    }

    private func game(_ html: String, icon: String? = nil) -> GameVibes.Game {
        var g: GameVibes.Game = ["index.html": Data(html.utf8)]
        if let icon { g["icon.svg"] = Data(icon.utf8) }
        return g
    }

    // MARK: Slugs

    func testSlugsAreLowercaseLettersDigitsAndDashesOnly() {
        for ok in ["space-dodge", "a", "9lives", "x-1-y", String(repeating: "a", count: 64)] {
            XCTAssertTrue(GameVibes.isValidSlug(ok), ok)
        }
        for bad in ["", ".", "..", ".hidden", "a/b", "../etc", "-lead", "Upper", "a.b", "a b", "a_b", "é", "a\u{0}",
                    String(repeating: "a", count: 65), "a/../b", "~"] {
            XCTAssertFalse(GameVibes.isValidSlug(bad), bad)
        }
    }

    func testConflictCopySlugsStayValidAndPointBack() {
        let long = String(repeating: "z", count: 64)
        XCTAssertTrue(GameVibes.isValidSlug(GameVibes.ipadCopySlug(long)))
        XCTAssertTrue(GameVibes.isValidSlug(GameVibes.hostCopySlug(long)))
        XCTAssertEqual(GameVibes.ipadCopySlug("snake"), "snake-ipad")
        XCTAssertEqual(GameVibes.hostCopySlug("snake"), "snake-host")
        XCTAssertEqual(GameVibes.copyOriginal("snake-ipad", suffix: "-ipad"), "snake")
        XCTAssertNil(GameVibes.copyOriginal("-ipad", suffix: "-ipad"))
        XCTAssertNil(GameVibes.copyOriginal("snake", suffix: "-ipad"))
    }

    func testHostEntriesComeFromTheListingsOwnModeBits() {
        XCTAssertEqual(GameVibes.HostEntry(permissions: 0o100644, size: 10), .file(size: 10))
        XCTAssertEqual(GameVibes.HostEntry(permissions: 0o040755, size: 4096), .directory)
        XCTAssertEqual(GameVibes.HostEntry(permissions: 0o120777, size: 12), .other, "a symlink is neither a file nor a folder")
        XCTAssertEqual(GameVibes.HostEntry(permissions: nil, size: 1), .other)
        XCTAssertTrue(GameVibes.HostEntry.file(size: UInt64(GameVibes.maxFileBytes)).isSyncableFile)
        XCTAssertFalse(GameVibes.HostEntry.file(size: UInt64(GameVibes.maxFileBytes) + 1).isSyncableFile)
        XCTAssertFalse(GameVibes.HostEntry.directory.isSyncableFile)
    }

    func testTheStockThreeJSLivesUnderOmarchyPath() {
        XCTAssertEqual(GameVibes.omarchyThreeJSDirectory(omarchyPath: "/home/u/.local/share/omarchy/\n"),
                       "/home/u/.local/share/omarchy/default/games/vibes")
        XCTAssertTrue(GameVibes.omarchyPathCommand.contains("OMARCHY_PATH"))
    }

    // MARK: Three-way rule

    func testPushNeverWritesOverAHostGameChangedSinceTheLastSync() {
        let v1 = game("v1"), v2 = game("v2"), host = game("host")
        XCTAssertEqual(GameVibes.pushTarget(slug: "g", local: v1, host: nil, base: nil, hostCopy: nil), .write)
        XCTAssertEqual(GameVibes.pushTarget(slug: "g", local: v1, host: v1, base: nil, hostCopy: nil), .skip)
        XCTAssertEqual(GameVibes.pushTarget(slug: "g", local: v2, host: v1, base: GameVibes.digest(v1), hostCopy: nil), .write)
        XCTAssertEqual(GameVibes.pushTarget(slug: "g", local: v2, host: host, base: GameVibes.digest(v1), hostCopy: nil), .copy("g-ipad"))
        XCTAssertEqual(GameVibes.pushTarget(slug: "g", local: v2, host: host, base: nil, hostCopy: nil), .copy("g-ipad"))
        XCTAssertEqual(GameVibes.pushTarget(slug: "g", local: v2, host: host, base: nil, hostCopy: v2), .skip)
    }

    func testPullTakesAHostEditOnlyWhenOPadsGameIsUnchanged() {
        let v1 = game("v1"), host = game("host"), mine = game("mine")
        XCTAssertEqual(GameVibes.pullTarget(host: v1, local: nil, base: nil, beside: nil), .write)
        XCTAssertEqual(GameVibes.pullTarget(host: v1, local: v1, base: nil, beside: nil), .skip)
        XCTAssertEqual(GameVibes.pullTarget(host: host, local: v1, base: GameVibes.digest(v1), beside: nil), .write)
        XCTAssertEqual(GameVibes.pullTarget(host: host, local: mine, base: GameVibes.digest(v1), beside: nil), .beside)
        XCTAssertEqual(GameVibes.pullTarget(host: host, local: mine, base: nil, beside: host), .skip)
    }

    func testAGamesDigestCoversEveryFileAndItsName() {
        XCTAssertNotEqual(GameVibes.digest(game("a")), GameVibes.digest(game("a", icon: "<svg/>")))
        XCTAssertNotEqual(GameVibes.digest(["index.html": Data("x".utf8)]), GameVibes.digest(["icon.svg": Data("x".utf8)]))
        XCTAssertEqual(GameVibes.digest(game("a", icon: "i")), GameVibes.digest(game("a", icon: "i")))
    }

    // MARK: OPad's copy

    func testLocalGamesRoundTripAndAnIconTheGameDroppedIsRemoved() throws {
        try GameVibes.writeLocal(game("<p>hi</p>", icon: "<svg/>"), slug: "space-dodge", in: docs)
        XCTAssertEqual(GameVibes.localSlugs(in: docs), ["space-dodge"])
        XCTAssertEqual(GameVibes.localGame("space-dodge", in: docs), game("<p>hi</p>", icon: "<svg/>"))
        try GameVibes.writeLocal(game("<p>v2</p>"), slug: "space-dodge", in: docs)
        XCTAssertEqual(GameVibes.localGame("space-dodge", in: docs), game("<p>v2</p>"))
        let icon = GameVibes.localDirectory(in: docs).appendingPathComponent("space-dodge/icon.svg")
        XCTAssertFalse(FileManager.default.fileExists(atPath: icon.path))
    }

    func testWritingRefusesBadSlugsForeignFilesAndOversizedFiles() {
        XCTAssertThrowsError(try GameVibes.writeLocal(game("x"), slug: "../Notes", in: docs))
        XCTAssertThrowsError(try GameVibes.writeLocal(game("x"), slug: ".hidden", in: docs))
        XCTAssertThrowsError(try GameVibes.writeLocal(["icon.svg": Data()], slug: "no-index", in: docs))
        XCTAssertThrowsError(try GameVibes.writeLocal(["index.html": Data(), "evil.sh": Data()], slug: "extra", in: docs))
        XCTAssertThrowsError(try GameVibes.writeLocal(["index.html": Data(), ".env": Data()], slug: "dotfile", in: docs))
        XCTAssertThrowsError(try GameVibes.writeLocal(["index.html": Data(count: GameVibes.maxFileBytes + 1)], slug: "big", in: docs))
        XCTAssertFalse(FileManager.default.fileExists(atPath: docs.appendingPathComponent("Notes").path))
    }

    func testSymlinksAreNeverGamesNorWrittenThrough() throws {
        let outside = docs.deletingLastPathComponent().appendingPathComponent("outside", isDirectory: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try Data("secret".utf8).write(to: outside.appendingPathComponent("index.html"))
        let root = GameVibes.localDirectory(in: docs)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        // A game folder that is a symlink out of Documents.
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("linked"), withDestinationURL: outside)
        XCTAssertEqual(GameVibes.localSlugs(in: docs), [])
        XCTAssertNil(GameVibes.localGame("linked", in: docs))
        XCTAssertThrowsError(try GameVibes.writeLocal(game("x"), slug: "linked", in: docs))
        XCTAssertEqual(try String(contentsOf: outside.appendingPathComponent("index.html"), encoding: .utf8), "secret")
        // An index.html that is a symlink inside a real folder.
        let real = root.appendingPathComponent("real", isDirectory: true)
        try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: real.appendingPathComponent("index.html"),
                                                   withDestinationURL: outside.appendingPathComponent("index.html"))
        XCTAssertNil(GameVibes.localGame("real", in: docs))
        XCTAssertEqual(GameVibes.localSlugs(in: docs), [])
        // Writing replaces the link itself, never the file it points at.
        try GameVibes.writeLocal(game("mine"), slug: "real", in: docs)
        XCTAssertEqual(GameVibes.localGame("real", in: docs), game("mine"))
        XCTAssertEqual(try String(contentsOf: outside.appendingPathComponent("index.html"), encoding: .utf8), "secret")
    }

    func testAVibesFolderThatIsASymlinkIsRefused() throws {
        let outside = docs.deletingLastPathComponent().appendingPathComponent("elsewhere", isDirectory: true)
        try FileManager.default.createDirectory(at: outside.appendingPathComponent("g"), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: outside.appendingPathComponent("g/index.html"))
        try FileManager.default.createDirectory(at: docs.appendingPathComponent("Games"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: GameVibes.localDirectory(in: docs), withDestinationURL: outside)
        XCTAssertFalse(GameVibes.localRootIsSafe(docs))
        XCTAssertEqual(GameVibes.localSlugs(in: docs), [])
        XCTAssertThrowsError(try GameVibes.writeLocal(game("x"), slug: "g", in: docs))
        XCTAssertNil(GameVibes.playableURL(outside.appendingPathComponent("g/index.html").absoluteString, documents: docs))
    }

    func testAtMostSixtyFourGamesAreListed() throws {
        for i in 0..<70 { try GameVibes.writeLocal(game("\(i)"), slug: String(format: "g%02d", i), in: docs) }
        XCTAssertEqual(GameVibes.localSlugs(in: docs).count, GameVibes.maxGames)
    }

    // MARK: Playing offline

    func testAGamePageIsRebuiltUnderThisInstallsDocuments() throws {
        try GameVibes.writeLocal(game("<p>play</p>"), slug: "space-dodge", in: docs)
        let page = GameVibes.localDirectory(in: docs).appendingPathComponent("space-dodge/index.html")
        XCTAssertEqual(GameVibes.playableURL(page.absoluteString, documents: docs)?.path, page.path)
        // An address saved by an earlier install (another container) still opens this install's game.
        let old = "file:///private/var/mobile/Containers/Data/Application/OLD/Documents/Games/vibes/space-dodge/index.html"
        XCTAssertEqual(GameVibes.playableURL(old, documents: docs)?.path, page.path)
        XCTAssertTrue(GameVibes.isPlayable(page, documents: docs))
        XCTAssertFalse(GameVibes.isPlayable(URL(string: old)!, documents: docs), "a navigation must be the page itself")
    }

    func testOnlyAGamesIndexInsideGamesVibesIsPlayable() throws {
        try GameVibes.writeLocal(game("x"), slug: "g", in: docs)
        let root = GameVibes.localDirectory(in: docs)
        let notes = docs.appendingPathComponent("Notes", isDirectory: true)
        try FileManager.default.createDirectory(at: notes, withIntermediateDirectories: true)
        try Data("private".utf8).write(to: notes.appendingPathComponent("index.html"))
        for address in [
            root.appendingPathComponent("g/../../../Notes/index.html").absoluteString,
            root.appendingPathComponent("g/icon.svg").absoluteString,
            root.appendingPathComponent("missing/index.html").absoluteString,
            root.appendingPathComponent("Bad.Slug/index.html").absoluteString,
            notes.appendingPathComponent("index.html").absoluteString,
            root.appendingPathComponent("three.min.js").absoluteString,
            "https://example.org/Games/vibes/g/index.html",
            "Games/vibes/g/index.html",
        ] {
            XCTAssertNil(GameVibes.playableURL(address, documents: docs), address)
        }
    }

    func testReadAccessIsGamesVibesNeverDocuments() {
        let access = GameVibes.readAccessURL(documents: docs)
        XCTAssertEqual(access.standardizedFileURL.path, docs.appendingPathComponent("Games/vibes").standardizedFileURL.path)
        XCTAssertNotEqual(access.standardizedFileURL.path, docs.standardizedFileURL.path)
        XCTAssertFalse(docs.standardizedFileURL.path.hasPrefix(access.standardizedFileURL.path))
    }

    func testAGameTilesContentRulesBlockEveryFileLoadOutsideGamesVibes() throws {
        let documents = URL(fileURLWithPath: "/var/mobile/Containers/Data/Application/AB-12/Documents", isDirectory: true)
        let json = GameVibes.contentRules(documents: documents)
        let rules = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [[String: [String: String]]])
        XCTAssertEqual(rules.count, 2)
        XCTAssertEqual(rules[0]["trigger"]?["url-filter"], "^file:")
        XCTAssertEqual(rules[0]["action"]?["type"], "block")
        let allow = try XCTUnwrap(rules[1]["trigger"]?["url-filter"])
        XCTAssertEqual(rules[1]["action"]?["type"], "ignore-previous-rules")
        let rx = try NSRegularExpression(pattern: allow)
        func matches(_ s: String) -> Bool { rx.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil }
        XCTAssertTrue(matches("file:///var/mobile/Containers/Data/Application/AB-12/Documents/Games/vibes/neon-swarm/index.html"))
        XCTAssertTrue(matches("file:///var/mobile/Containers/Data/Application/AB-12/Documents/Games/vibes/three.min.js"))
        XCTAssertFalse(matches("file:///var/mobile/Containers/Data/Application/AB-12/Documents/Notes/a.md"))
        XCTAssertFalse(matches("file:///var/mobile/Containers/Data/Application/AB-12/Documents/Games/vibesX/a.js"))
        XCTAssertFalse(matches("file:///var/mobile/Containers/Data/Application/AB-12/Documents/Games/vibes"))
    }

    func testBrowserPolicyAllowsAFileURLOnlyAsAGameInTheMainFrame() {
        let url = URL(fileURLWithPath: "/x/Documents/Games/vibes/g/index.html")
        func decide(localGame: Bool, newWindow: Bool = false, mainFrame: Bool = true) -> BrowserLinkPolicy {
            BrowserLinkPolicy.decide(url: url, current: nil, newWindow: newWindow, mainFrame: mainFrame, userLink: true,
                                     commandClick: false, appTile: false, localGame: localGame)
        }
        XCTAssertEqual(decide(localGame: true), .allow)
        XCTAssertEqual(decide(localGame: false), .cancel)
        XCTAssertEqual(decide(localGame: true, newWindow: true), .cancel)
        XCTAssertEqual(decide(localGame: true, mainFrame: false), .cancel)
    }

    // MARK: Subfiles

    func testGameFilesMayBePagesScriptsStylesAndImagesOneFolderDown() {
        for ok in ["index.html", "icon.svg", "solve.js", "style.css", "scenes/candy.webp", "img/a_b-2.png", "Level1.JS", "a.min.js"] {
            XCTAssertTrue(GameVibes.isSafeFilePath(ok), ok)
        }
        for bad in ["", "/index.html", "a//b.js", "../x.js", "scenes/../index.html", ".env", ".hidden.js", "scenes/.x.png",
                    "a/b/c.png", "run.sh", "notes.md", "data.json", "index", "a..js", "-x.js", "scenes/", "sc enes/a.png",
                    "scenes.d/a.png", "~/a.js", "a\\b.js"] {
            XCTAssertFalse(GameVibes.isSafeFilePath(bad), bad)
        }
        XCTAssertTrue(GameVibes.isSafeFolderName("scenes"))
        XCTAssertFalse(GameVibes.isSafeFolderName(".git"))
        XCTAssertFalse(GameVibes.isSafeFolderName(".."))
    }

    func testAGameWithSubfoldersRoundTripsAndLeavesUnsyncedFilesAlone() throws {
        let full: GameVibes.Game = ["index.html": Data("p".utf8), "solve.js": Data("s".utf8),
                                    "scenes/a.webp": Data([1, 2]), "scenes/b.webp": Data([3])]
        try GameVibes.writeLocal(full, slug: "checkmate", in: docs)
        XCTAssertEqual(GameVibes.localGame("checkmate", in: docs), full)
        let dir = GameVibes.localDirectory(in: docs).appendingPathComponent("checkmate")
        try Data("mine".utf8).write(to: dir.appendingPathComponent("NOTES.md"))
        try GameVibes.writeLocal(["index.html": Data("p2".utf8), "scenes/a.webp": Data([9])], slug: "checkmate", in: docs)
        XCTAssertEqual(GameVibes.localGame("checkmate", in: docs), ["index.html": Data("p2".utf8), "scenes/a.webp": Data([9])])
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("NOTES.md").path), "not a game file: kept")
        try GameVibes.writeLocal(["index.html": Data("p3".utf8)], slug: "checkmate", in: docs)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("scenes").path), "an emptied subfolder goes")
        XCTAssertThrowsError(try GameVibes.writeLocal(["index.html": Data(), "a/b/c.png": Data()], slug: "deep", in: docs))
        XCTAssertThrowsError(try GameVibes.writeLocal(["index.html": Data(), "../x.js": Data()], slug: "up", in: docs))
        var many: GameVibes.Game = ["index.html": Data()]
        for i in 0..<GameVibes.maxFilesPerGame { many["f\(i).js"] = Data() }
        XCTAssertThrowsError(try GameVibes.writeLocal(many, slug: "many", in: docs))
    }

    func testASymlinkedSubfolderIsNeitherReadNorWrittenThrough() throws {
        let outside = docs.deletingLastPathComponent().appendingPathComponent("out", isDirectory: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try Data("secret".utf8).write(to: outside.appendingPathComponent("a.webp"))
        try GameVibes.writeLocal(["index.html": Data("p".utf8)], slug: "g", in: docs)
        let dir = GameVibes.localDirectory(in: docs).appendingPathComponent("g")
        try FileManager.default.createSymbolicLink(at: dir.appendingPathComponent("scenes"), withDestinationURL: outside)
        XCTAssertEqual(GameVibes.localGame("g", in: docs), ["index.html": Data("p".utf8)])
        try GameVibes.writeLocal(["index.html": Data("p".utf8), "scenes/a.webp": Data("mine".utf8)], slug: "g", in: docs)
        XCTAssertEqual(try String(contentsOf: outside.appendingPathComponent("a.webp"), encoding: .utf8), "secret")
        XCTAssertEqual(GameVibes.localType(dir.appendingPathComponent("scenes")), .typeDirectory)
        XCTAssertEqual(GameVibes.localGame("g", in: docs)?["scenes/a.webp"], Data("mine".utf8))
    }

    // MARK: Stock games

    private func makeStock(_ games: [String: GameVibes.Game], three: String? = "THREE") throws -> URL {
        let bundle = docs.deletingLastPathComponent().appendingPathComponent("App.app-" + UUID().uuidString, isDirectory: true)
        let root = GameVibes.stockDirectory(bundle: bundle)
        for (slug, game) in games {
            for (path, data) in game {
                let url = root.appendingPathComponent(slug).appendingPathComponent(path)
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: url)
            }
        }
        if let three { try Data(three.utf8).write(to: root.appendingPathComponent(GameVibes.threeJS)) }
        return bundle
    }

    private func suite() -> UserDefaults {
        let name = "GameVibesTests-" + UUID().uuidString
        let d = UserDefaults(suiteName: name)!
        d.removePersistentDomain(forName: name)
        return d
    }

    func testStockGamesSeedOnceAndNeverOverwriteTheUsersGames() throws {
        let checkmate: GameVibes.Game = ["index.html": Data("cm".utf8), "scenes/a.webp": Data([1])]
        let bundle = try makeStock(["checkmate": checkmate, "cards": game("cards")])
        let defaults = suite()
        try GameVibes.writeLocal(game("my own cards"), slug: "cards", in: docs)
        XCTAssertEqual(GameVibes.seedStock(bundle: bundle, documents: docs, defaults: defaults), ["checkmate"])
        XCTAssertEqual(GameVibes.localGame("checkmate", in: docs), checkmate)
        XCTAssertEqual(GameVibes.localGame("cards", in: docs), game("my own cards"), "the user's game by that name stays")
        let three = GameVibes.localDirectory(in: docs).appendingPathComponent(GameVibes.threeJS)
        XCTAssertEqual(try String(contentsOf: three, encoding: .utf8), "THREE")
        // An edit survives the next launch; a deleted stock game stays deleted.
        try GameVibes.writeLocal(["index.html": Data("edited".utf8)], slug: "checkmate", in: docs)
        XCTAssertEqual(GameVibes.seedStock(bundle: bundle, documents: docs, defaults: defaults), [])
        XCTAssertEqual(GameVibes.localGame("checkmate", in: docs), ["index.html": Data("edited".utf8)])
        try FileManager.default.removeItem(at: GameVibes.localDirectory(in: docs).appendingPathComponent("checkmate"))
        XCTAssertEqual(GameVibes.seedStock(bundle: bundle, documents: docs, defaults: defaults), [])
        XCTAssertNil(GameVibes.localGame("checkmate", in: docs))
        // The user's own three.min.js is never replaced.
        try Data("mine".utf8).write(to: three)
        GameVibes.seedStock(bundle: bundle, documents: docs, defaults: defaults)
        XCTAssertEqual(try String(contentsOf: three, encoding: .utf8), "mine")
    }

    func testAnUntouchedStockGameTakesANewerStockVersion() throws {
        let defaults = suite()
        let v1 = try makeStock(["neon-swarm": game("v1")])
        GameVibes.seedStock(bundle: v1, documents: docs, defaults: defaults)
        let v2 = try makeStock(["neon-swarm": game("v2")])
        XCTAssertEqual(GameVibes.seedStock(bundle: v2, documents: docs, defaults: defaults), ["neon-swarm"])
        XCTAssertEqual(GameVibes.localGame("neon-swarm", in: docs), game("v2"))
        XCTAssertEqual(GameVibes.stockDigests(bundle: v2), ["neon-swarm": GameVibes.digest(game("v2"))])
    }

    func testTheShippedStockGamesAreWellFormedAndPlayable() throws {
        let bundle = Bundle(for: Self.self).bundleURL
        let root = GameVibes.stockDirectory(bundle: bundle)
        let slugs = try FileManager.default.contentsOfDirectory(atPath: root.path).filter(GameVibes.isValidSlug).sorted()
        XCTAssertEqual(slugs, ["cards", "checkmate", "death-wish", "neon-swarm"])
        for slug in slugs {
            let g = try XCTUnwrap(GameVibes.readGame(at: root.appendingPathComponent(slug)), slug)
            XCTAssertTrue(GameVibes.isWellFormed(g), slug)
            XCTAssertNotNil(g["icon.svg"], slug)
            XCTAssertTrue(String(decoding: g["index.html"]!, as: UTF8.self).contains("../three.min.js"), slug)
        }
        XCTAssertEqual(GameVibes.readGame(at: root.appendingPathComponent("checkmate"))?.keys.filter { $0.hasPrefix("scenes/") }.count, 4)
        XCTAssertNotNil(GameVibes.readGame(at: root.appendingPathComponent("death-wish"))?["solve.js"])
        XCTAssertEqual(GameVibes.seedStock(bundle: bundle, documents: docs, defaults: suite()), slugs)
        XCTAssertEqual(GameVibes.localSlugs(in: docs), slugs)
        let indexURL = try XCTUnwrap(GameVibes.writeLauncherIndex(bundle: bundle, documents: docs))
        let html = try String(contentsOf: indexURL, encoding: .utf8)
        XCTAssertFalse(html.contains("/*GAMES*/[]"))
        XCTAssertTrue(html.contains("neon-swarm") && html.contains("checkmate") && html.contains("cards") && html.contains("death-wish"))
        let launcher = GameVibes.launcherAddress(documents: docs, values: ["background": 0x1a1b26], light: false)
        let playable = try XCTUnwrap(GameVibes.playableURL(launcher, documents: docs))
        XCTAssertTrue(playable.path.hasSuffix("/Games/vibes/index.html"))
        XCTAssertTrue(GameVibes.isPlayable(playable, documents: docs))
        XCTAssertNil(GameVibes.playableURL(docs.appendingPathComponent("index.html").absoluteString, documents: docs))
    }

    // MARK: Theme

    func testTheLaunchAddressCarriesTheThemeAsTheGamesPaletteJSON() throws {
        try GameVibes.writeLocal(game("x"), slug: "neon-swarm", in: docs)
        let values: [String: UInt32] = ["background": 0x16242d, "foreground": 0xd6e2ee, "accent": 0x8bc9eb, "muted": 0x304860,
                                        "red": 0xff0000, "green": 0x00ff00, "yellow": 0xffff00, "blue": 0x0000ff,
                                        "magenta": 0xff00ff, "cyan": 0x00ffff, "cursor": 0x123456]
        let address = try XCTUnwrap(GameVibes.launchAddress("neon-swarm", documents: docs, values: values, light: true))
        let url = try XCTUnwrap(URL(string: address))
        XCTAssertTrue(url.isFileURL)
        XCTAssertTrue(url.path.hasSuffix("/Games/vibes/neon-swarm/index.html"))
        let fragment = try XCTUnwrap(url.fragment)
        XCTAssertTrue(fragment.hasPrefix("palette="))
        let json = try XCTUnwrap(fragment.dropFirst("palette=".count).removingPercentEncoding)
        let palette = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: String])
        XCTAssertEqual(palette["mode"], "light")
        XCTAssertEqual(palette["background"], "#16242d")
        XCTAssertEqual(palette["accent"], "#8bc9eb")
        XCTAssertNil(palette["orange"], "a colour the theme lacks stays the game's own")
        XCTAssertNil(palette["cursor"])
        // A page reopened from its saved address keeps the palette.
        XCTAssertEqual(GameVibes.playableURL(address, documents: docs)?.fragment, url.fragment)
        XCTAssertNil(GameVibes.launchAddress("../x", documents: docs, values: values, light: false))
        XCTAssertEqual(GameVibes.title("neon-swarm"), "Neon Swarm")
    }

    // MARK: Bundle

    func testTheBundleCarriesGamesWhereOmarchyLooksForThem() {
        let files = OmarchyBundle.files(shellJSON: nil, themes: [], webApps: [], notes: [],
                                        games: [("space-dodge", game("<p>hi</p>", icon: "<svg/>")), ("../evil", game("x")),
                                                ("no-index", ["icon.svg": Data()]),
                                                ("checkmate", ["index.html": Data(), "scenes/a.webp": Data([1])]),
                                                ("sneaky", ["index.html": Data(), "../../.ssh/authorized_keys.js": Data()])])
        XCTAssertEqual(files.map(\.path).sorted(), ["Games/vibes/checkmate/index.html", "Games/vibes/checkmate/scenes/a.webp",
                                                     "Games/vibes/space-dodge/icon.svg", "Games/vibes/space-dodge/index.html"])
    }
}
