import XCTest
import PencilKit
@testable import OPad

@MainActor final class OmarchySyncTests: XCTestCase {
    private var dir: URL!
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        defaults = UserDefaults(suiteName: "OmarchySyncTests-" + UUID().uuidString)
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("OmarchySyncTests-" + UUID().uuidString)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    override func tearDown() {
        try? FileManager.default.removeItem(at: dir)
        super.tearDown()
    }

    func testSketchStrokesBecomeSVGPathsInCanvasCoordinates() {
        let points = (0..<5).map { i in
            PKStrokePoint(location: CGPoint(x: 10 + Double(i) * 20, y: 40), timeOffset: Double(i) * 0.01,
                          size: CGSize(width: 4, height: 4), opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2)
        }
        var stroke = PKStroke(ink: PKInk(.pen, color: .red), path: PKStrokePath(controlPoints: points, creationDate: Date()))
        stroke.transform = CGAffineTransform(translationX: 100, y: 0)
        let traits = UITraitCollection(userInterfaceStyle: .light)
        let strokes = SketchSVGExport.strokes(PKDrawing(strokes: [stroke]), traits: traits)
        XCTAssertEqual(strokes.count, 1)
        XCTAssertGreaterThan(strokes[0].points.count, 1)
        XCTAssertGreaterThanOrEqual(strokes[0].points.map(\.x).min() ?? 0, 100, "the stroke's transform is applied")
        XCTAssertEqual(strokes[0].red, 1, accuracy: 0.01)
        XCTAssertEqual(strokes[0].green, 0, accuracy: 0.01)

        let svg = SketchSVGExport.svg(PKDrawing(strokes: [stroke]), size: CGSize(width: 300, height: 200), paper: .white, traits: traits)
        XCTAssertTrue(svg.contains("<svg"))
        XCTAssertTrue(svg.contains("width=\"300\""))
        XCTAssertTrue(svg.contains("#ffffff"), "the paper colour is the background")
        XCTAssertTrue(svg.contains("<path") || svg.contains("<circle"))
        XCTAssertNotNil(svg.data(using: .utf8).map { XMLParser(data: $0).parse() }.flatMap { $0 ? true : nil })
    }

    func testExportBundleWritesAnOmarchyHomeTree() throws {
        let wm = WindowManager(storage: dir)
        wm.config.webApps = [WebPreset(name: "Example Chat", url: "https://chat.example.org/")]
        let notes = NotesStore.directory(in: wm.documents)
        try FileManager.default.createDirectory(at: notes, withIntermediateDirectories: true)
        try Data("# Groceries\nmilk\n".utf8).write(to: notes.appendingPathComponent("groceries.md"))

        let root = try wm.omarchySync.exportBundle()
        defer { try? FileManager.default.removeItem(at: root) }
        let shell = try Data(contentsOf: root.appendingPathComponent(".config/omarchy/shell.json"))
        XCTAssertTrue((try JSONSerialization.jsonObject(with: shell)) is [String: Any])
        let slug = OmarchyHostPaths.themeSlug(wm.theme.name)
        let colors = try String(contentsOf: root.appendingPathComponent(".config/omarchy/themes/\(slug)/colors.toml"), encoding: .utf8)
        XCTAssertNoThrow(try OmarchyPalette(colors))
        let desktop = try String(contentsOf: root.appendingPathComponent(".local/share/applications/Example Chat.desktop"), encoding: .utf8)
        XCTAssertEqual(WebAppDesktopEntry.parse(desktop)?.url, "https://chat.example.org/")
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("Notes/groceries.md"), encoding: .utf8), "# Groceries\nmilk\n")
    }

    func testExportBundleCarriesSketchpadSVGsUnderNotesSketches() throws {
        let wm = WindowManager(storage: dir)
        let svg = Data(#"<svg xmlns="http://www.w3.org/2000/svg" width="10" height="10"/>"#.utf8)
        try svg.write(to: wm.documents.appendingPathComponent("Sketch-2026-12-08 01.02.03.svg"))
        try Data("x".utf8).write(to: wm.documents.appendingPathComponent("unrelated.svg"))
        let root = try wm.omarchySync.exportBundle()
        defer { try? FileManager.default.removeItem(at: root) }
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("Notes/Sketches/Sketch-2026-12-08 01.02.03.svg")), svg)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("Notes/Sketches/unrelated.svg").path))
        XCTAssertEqual(OmarchySync.sketchSVGs(in: wm.documents).map(\.lastPathComponent), ["Sketch-2026-12-08 01.02.03.svg"])
    }

    func testPulledThemesAreStoredInTheShellsOwnDocuments() throws {
        let wm = WindowManager(storage: dir)
        let colors = try String(contentsOf: Bundle.main.bundleURL.appendingPathComponent("Themes/tokyo-night/colors.toml"), encoding: .utf8)
        try wm.omarchySync.storeTheme(name: "Host Pick", colors: colors, wallpaper: Data([0x89, 0x50, 0x4E, 0x47]))
        let folder = wm.documents.appendingPathComponent("Themes/host-pick")
        XCTAssertEqual(try String(contentsOf: folder.appendingPathComponent("colors.toml"), encoding: .utf8), colors)
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent("background").path))
        XCTAssertThrowsError(try wm.omarchySync.storeTheme(name: "Bad", colors: "not a palette", wallpaper: nil))
    }

    func testAStockThemePushesItsBundledWallpaperUnderItsRealType() throws {
        let wm = WindowManager(storage: dir)
        let stock = Theme.current("builtin:tokyo-night")
        let wallpaper = try XCTUnwrap(OmarchySync.wallpaper(for: stock, documents: wm.documents),
                                      "a stock theme's bundled wallpaper is found")
        XCTAssertEqual(wallpaper.name, "opad-background.webp")
        XCTAssertEqual(OmarchyWallpaper.imageExtension(wallpaper.data), "webp")
    }

    func testPullImportsTheHostsScreensaverIdle() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "OmarchySyncTests-" + UUID().uuidString))
        XCTAssertTrue(OmarchySync.importScreensaver(from: Data(#"{"idle":{"screensaver":420}}"#.utf8), defaults: defaults))
        XCTAssertEqual(defaults.object(forKey: ScreensaverState.preferenceKey) as? Int, 420)
        XCTAssertEqual(ScreensaverController.configuredIdleSeconds(defaults: defaults), 420)
        XCTAssertFalse(OmarchySync.importScreensaver(from: Data(#"{"idle":{"screensaver":420}}"#.utf8), defaults: defaults),
                       "the same value is not a change")
        XCTAssertFalse(OmarchySync.importScreensaver(from: Data(#"{"idle":{"lock":600}}"#.utf8), defaults: defaults))
        XCTAssertEqual(defaults.object(forKey: ScreensaverState.preferenceKey) as? Int, 420, "no screensaver key leaves OPad's")
        XCTAssertTrue(OmarchySync.importScreensaver(from: Data(#"{"idle":{"screensaver":0}}"#.utf8), defaults: defaults))
        XCTAssertEqual(ScreensaverController.configuredIdleSeconds(defaults: defaults), 0)
    }

    func testMenuStepsReachTheSyncService() {
        XCTAssertEqual(OmarchySyncStep.allCases, [.pull, .push, .applyTheme, .exportBundle])
    }

    // MARK: Feedback

    private func syncWithHost() -> (WindowManager, OmarchySync) {
        let wm = WindowManager(storage: dir)
        wm.config.hosts = [Host(name: "box", hostname: "box.example.org", username: "u")]
        let sync = wm.omarchySync
        sync.defaults = defaults
        return (wm, sync)
    }

    private func syncCard(_ wm: WindowManager) -> ToastNotification? {
        wm.notifications.state.history.first { $0.app == OmarchySyncFeedback.app }
    }

    func testNoHostFromTheMenuSaysSoAndOpensSettings() {
        let wm = WindowManager(storage: dir)
        wm.config.hosts = []
        wm.omarchySync.perform(.push)
        XCTAssertEqual(wm.notice, "Add an SSH host in Settings first")
        XCTAssertEqual(wm.omarchySync.status, "Add an SSH host in Settings first")
        XCTAssertEqual(wm.currentTile?.kind, .settings, "Settings opens so the host can be added")
        XCTAssertFalse(wm.omarchySync.busy)
    }

    func testPushShowsItsProgressInTheBarThenAnOmarchySyncCard() async {
        let (wm, sync) = syncWithHost()
        var seenDuring = ""
        sync.session = { _, wm, _ in
            seenDuring = wm.notice
            return ["shell.json", "theme Kanagawa", "2 web apps", "3 notes", "1 sketch"]
        }
        wm.omarchySync.perform(.push)
        XCTAssertEqual(wm.notice, "Pushing to box…", "the bar says so from the first moment")
        XCTAssertTrue(sync.busy)
        await sync.task?.value
        XCTAssertEqual(seenDuring, "Pushing to box…")
        XCTAssertEqual(wm.notice, "", "the progress line clears when the push ends")
        XCTAssertFalse(sync.busy)
        let card = syncCard(wm)
        XCTAssertEqual(card?.title, "Pushed to box")
        XCTAssertEqual(card?.body, "shell.json · theme Kanagawa · 2 web apps · 3 notes · 1 sketch")
        XCTAssertEqual(card?.kind, .confirmation)
        XCTAssertEqual(card?.glyph, OmarchySyncFeedback.glyph)
        XCTAssertEqual(card?.urgency, .normal)
        XCTAssertEqual(sync.status, "Pushed to box · shell.json · theme Kanagawa · 2 web apps · 3 notes · 1 sketch")
    }

    func testPullWithNothingNewAndApplyThemeSayWhatHappened() async {
        let (wm, sync) = syncWithHost()
        sync.session = { _, _, _ in [] }
        sync.perform(.pull)
        XCTAssertEqual(wm.notice, "Pulling from box…")
        await sync.task?.value
        XCTAssertEqual(syncCard(wm)?.title, "Pulled from box")
        XCTAssertEqual(syncCard(wm)?.body, "Everything already up to date")

        sync.session = { _, _, _ in ["theme \(wm.theme.name)"] }
        sync.perform(.applyTheme)
        XCTAssertEqual(wm.notice, "Applying \(wm.theme.name) on box…")
        await sync.task?.value
        XCTAssertEqual(syncCard(wm)?.title, "Applied on box")
        XCTAssertEqual(syncCard(wm)?.body, "theme \(wm.theme.name)")
        XCTAssertEqual(wm.notifications.state.history.filter { $0.app == OmarchySyncFeedback.app }.count, 1,
                       "each step's card replaces the last one")
    }

    func testAFailedStepPostsAFailureCard() async {
        let (wm, sync) = syncWithHost()
        sync.session = { _, _, _ in throw RemoteFiles.Failure("Connection refused") }
        sync.perform(.push)
        await sync.task?.value
        let card = syncCard(wm)
        XCTAssertEqual(card?.title, "Push to box failed")
        XCTAssertEqual(card?.body, "Connection refused")
        XCTAssertEqual(card?.kind, .error)
        XCTAssertEqual(card?.glyph, OmarchySyncFeedback.failureGlyph)
        XCTAssertEqual(wm.notice, "")
        XCTAssertEqual(sync.status, "Push to box failed: Connection refused")
        XCTAssertFalse(sync.busy)
    }

    // MARK: Notes never lost

    private final class FakeHostNotes {
        var files: [String: Data] = [:]
        var io: OmarchySync.NoteIO {
            OmarchySync.NoteIO(list: { self.files.keys.sorted() }, read: { self.files[$0] },
                               write: { self.files[$1] = $0 })
        }
    }

    private func note(_ name: String, _ text: String) throws {
        let url = NotesStore.url(for: name, in: dir)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    func testPushKeepsADifferingHostNoteAndPutsOPadsBesideItAsIPadCopy() async throws {
        let host = FakeHostNotes()
        try note("plan", "v1")
        // First push: the host has none, so it is written; the host's copy is now the synced one.
        var result = try await OmarchySync.pushNotes(NotesStore.list(in: dir), io: host.io, host: "h", defaults: defaults)
        XCTAssertEqual(result.written, 1)
        XCTAssertEqual(host.files["plan.md"], Data("v1".utf8))
        // Edited only on OPad: goes over the host's unchanged copy.
        try note("plan", "v2")
        result = try await OmarchySync.pushNotes(NotesStore.list(in: dir), io: host.io, host: "h", defaults: defaults)
        XCTAssertEqual(result.written, 1)
        XCTAssertEqual(host.files["plan.md"], Data("v2".utf8))
        // Edited on both: the host's stays, OPad's lands beside it.
        host.files["plan.md"] = Data("host v3".utf8)
        try note("plan", "ipad v3")
        result = try await OmarchySync.pushNotes(NotesStore.list(in: dir), io: host.io, host: "h", defaults: defaults)
        XCTAssertEqual(result.copies, 1)
        XCTAssertEqual(host.files["plan.md"], Data("host v3".utf8), "the host's edit is never written over")
        XCTAssertEqual(host.files["plan-ipad.md"], Data("ipad v3".utf8))
        // Pushing again changes nothing.
        result = try await OmarchySync.pushNotes(NotesStore.list(in: dir), io: host.io, host: "h", defaults: defaults)
        XCTAssertEqual(result.written + result.copies, 0)
        // A host note OPad never synced, with different text: beside it too.
        host.files["Ideas.md"] = Data("host ideas".utf8)
        try note("ideas", "ipad ideas")
        result = try await OmarchySync.pushNotes(NotesStore.list(in: dir), io: host.io, host: "h", defaults: defaults)
        XCTAssertEqual(host.files["Ideas.md"], Data("host ideas".utf8))
        XCTAssertEqual(host.files["Ideas-ipad.md"], Data("ipad ideas".utf8))
    }

    func testPullTakesHostEditsOPadLeftAloneAndKeepsBothOtherwise() async throws {
        let host = FakeHostNotes()
        host.files["todo.md"] = Data("one".utf8)
        var result = try await OmarchySync.pullNotes(io: host.io, documents: dir, host: "h", defaults: defaults)
        XCTAssertEqual(result.written, 1)
        // The host edits, OPad did not: the host's edit comes in over it.
        host.files["todo.md"] = Data("two".utf8)
        result = try await OmarchySync.pullNotes(io: host.io, documents: dir, host: "h", defaults: defaults)
        XCTAssertEqual(result.written, 1)
        XCTAssertEqual(try String(contentsOf: NotesStore.url(for: "todo", in: dir), encoding: .utf8), "two")
        // Both edit: OPad's stays, the host's lands beside it.
        host.files["todo.md"] = Data("host three".utf8)
        try note("todo", "ipad three")
        result = try await OmarchySync.pullNotes(io: host.io, documents: dir, host: "h", defaults: defaults)
        XCTAssertEqual(result.beside, 1)
        XCTAssertEqual(try String(contentsOf: NotesStore.url(for: "todo", in: dir), encoding: .utf8), "ipad three")
        XCTAssertEqual(try String(contentsOf: NotesStore.url(for: "todo-host", in: dir), encoding: .utf8), "host three")
        // OPad's own -ipad copy from a Push, the same as OPad's note, does not come back as a new note.
        host.files["todo-ipad.md"] = Data("ipad three".utf8)
        result = try await OmarchySync.pullNotes(io: host.io, documents: dir, host: "h", defaults: defaults)
        XCTAssertEqual(result.written + result.beside, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: NotesStore.url(for: "todo-ipad", in: dir).path))
    }
}
