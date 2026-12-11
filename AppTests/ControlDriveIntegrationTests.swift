import XCTest
import SwiftUI
import UIKit
import WebKit
@testable import OPad

/// The control API's drive routes against the real shell: tiles, workspaces, web pages, terminals, config and toasts,
/// and one round trip over a real loopback socket.
@MainActor final class ControlDriveIntegrationTests: XCTestCase {
    private var dir: URL!
    private var page: HTTPListener?
    override func setUp() {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("drive-" + UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    override func tearDown() {
        page?.stop(); page = nil
        ShellSight.shared.managerForTests = nil
        try? FileManager.default.removeItem(at: dir)
    }

    private func spin(_ seconds: TimeInterval) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }

    private func mount(_ wm: WindowManager) throws -> ShellWindow {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = ShellWindow(windowScene: scene)
        window.manager = wm
        window.rootViewController = DesktopHostingController(rootView: ShellView(wm: wm))
        window.makeKeyAndVisible()
        window.frame = CGRect(x: 0, y: 0, width: 1210, height: 834)
        wm.sceneWindow = window
        spin(1.0)
        return window
    }

    private func shell() throws -> (WindowManager, ShellWindow) {
        let wm = WindowManager(storage: dir)
        let window = try mount(wm)
        for i in wm.desk.spaces.indices { wm.desk.spaces[i].root = nil; wm.desk.spaces[i].focus = nil }
        wm.desk.active = 0
        ShellSight.shared.managerForTests = wm
        spin(0.3)
        return (wm, window)
    }

    private func until(_ what: String, timeout: TimeInterval = 8, _ condition: () async -> Bool) async {
        let end = Date().addingTimeInterval(timeout)
        while await !condition() {
            if Date() > end { XCTFail("timed out waiting for \(what)"); return }
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    @discardableResult private func drive(_ wm: WindowManager, _ action: ControlAction, status: Int = 200,
                                          file: StaticString = #filePath, line: UInt = #line) async -> [String: Any] {
        let reply = await wm.control.drive(action)
        XCTAssertEqual(reply.status, status, "\(action) -> \(reply.body)", file: file, line: line)
        return reply.body
    }

    private func id(_ body: [String: Any]) throws -> UUID { try XCTUnwrap((body["id"] as? String).flatMap(UUID.init(uuidString:))) }

    // MARK: Tiles and workspaces

    func testOpenFocusCloseLayoutAndWorkspace() async throws {
        let (wm, window) = try shell()
        defer { window.isHidden = true }
        let calc = await drive(wm, .open(.init(kind: .calculator)))
        XCTAssertEqual(calc["kind"] as? String, "calculator")
        XCTAssertEqual(calc["workspace"] as? Int, 1)
        let notes = await drive(wm, .open(.init(kind: .notes, workspace: 3)))
        let notesID = try id(notes)
        XCTAssertEqual(notes["workspace"] as? Int, 3)
        XCTAssertEqual(wm.desk.active, 0, "open with a background workspace inserts silently without stealing active workspace")
        XCTAssertEqual(notes["silent"] as? Bool, true)

        let ws = await drive(wm, .workspace(1))
        XCTAssertEqual(ws["workspace"] as? Int, 1)
        XCTAssertEqual(wm.desk.active, 0)
        await drive(wm, .workspace(10 - 1))
        XCTAssertEqual(wm.desk.active, 8)

        let focus = await drive(wm, .focus(id: notesID.uuidString.lowercased()))
        XCTAssertEqual(focus["workspace"] as? Int, 3, "focus switches to the tile's workspace")
        XCTAssertEqual(focus["focused"] as? Bool, true)
        XCTAssertEqual(wm.currentTile?.id, notesID)
        await drive(wm, .focus(id: UUID().uuidString), status: 404)

        let files = await drive(wm, .open(.init(kind: .files)))
        let filesID = try id(files)
        spin(0.5)
        let floated = await drive(wm, .layout(id: filesID.uuidString, floating: true, toggle: false))
        XCTAssertEqual(floated["floating"] as? Bool, true)
        XCTAssertTrue(ControlController.isFloating(wm.desk.current, filesID))
        let tiled = await drive(wm, .layout(id: nil, floating: nil, toggle: true))
        XCTAssertEqual(tiled["floating"] as? Bool, false)
        XCTAssertFalse(ControlController.isFloating(wm.desk.current, filesID))

        let closed = await drive(wm, .close(id: filesID.uuidString))
        XCTAssertEqual(closed["closed"] as? Bool, true)
        XCTAssertNil(ShellSight.current(wm: wm, filesID))
        // A tile on another workspace closes without switching to it.
        await drive(wm, .workspace(1))
        let gone = await drive(wm, .close(id: notesID.uuidString))
        XCTAssertEqual(gone["closed"] as? Bool, true)
        XCTAssertEqual(wm.desk.active, 0)
        await drive(wm, .close(id: UUID().uuidString), status: 404)
    }

    func testOpenMatchesWebAppsAndHostsByNameInAnyCase() async throws {
        try Data(#"{"hosts":[{"name":"Box","hostname":"box.invalid","username":"me","port":2222}],"webApps":[{"name":"Fixture App","url":"https://example.com/app"}]}"#.utf8)
            .write(to: dir.appendingPathComponent("omarchy-pad.json"))
        let (wm, window) = try shell()
        defer { window.isHidden = true }
        let app = await drive(wm, .open(.init(kind: .webapp, name: "fixture app")))
        let appTile = try XCTUnwrap(ShellSight.current(wm: wm, try id(app)))
        XCTAssertEqual(appTile.webApp, true)
        XCTAssertEqual(appTile.address, "https://example.com/app")
        await drive(wm, .open(.init(kind: .webapp, name: "nope")), status: 404)
        let term = await drive(wm, .open(.init(kind: .terminal, host: "BOX")))
        XCTAssertEqual(ShellSight.current(wm: wm, try id(term))?.address, "me@box.invalid:2222")
        await drive(wm, .open(.init(kind: .terminal, host: "other")), status: 404)
        await drive(wm, .open(.init(kind: .viewer, path: "../../etc/hosts")), status: 400)
    }

    func testWorkspaceWakesTheScreensaver() async throws {
        let (wm, window) = try shell()
        defer { window.isHidden = true }
        wm.screensaver.startNow()
        XCTAssertTrue(wm.screensaver.isActive)
        await drive(wm, .workspace(2))
        XCTAssertFalse(wm.screensaver.isActive)
        XCTAssertEqual(wm.desk.active, 1)
    }

    func testLockedShellRefusesDriving() async throws {
        let (wm, window) = try shell()
        defer { window.isHidden = true; if wm.lock.isLocked { wm.lock.activate() } }
        wm.run("lock")
        spin(0.3)
        guard wm.lock.isLocked else { throw XCTSkip("no lock in this setup") }
        await drive(wm, .workspace(2), status: 423)
        await drive(wm, .tileContent(id: nil), status: 423)
    }

    // MARK: State and screenshot

    func testLiveStateCarriesWindowsBoundsAppsAndNoSecrets() async throws {
        try Data(#"{"hosts":[{"name":"Box","hostname":"box.invalid","username":"me","hostKey":"ssh-ed25519 HOSTKEYDATA","attachCommand":"SECRET_ENV=1 tmux"}]}"#.utf8)
            .write(to: dir.appendingPathComponent("omarchy-pad.json"))
        let (wm, window) = try shell()
        defer { window.isHidden = true }
        let notes = try id(await drive(wm, .open(.init(kind: .notes))))
        let calc = try id(await drive(wm, .open(.init(kind: .calculator))))
        spin(0.5)
        let state = try XCTUnwrap(ShellSight.shared.sightState())
        let json = state.json
        XCTAssertEqual(json["active_workspace"] as? Int, 1)
        for key in ["ok", "host", "compositor", "locked", "monitors", "workspaces", "hosts", "webApps", "tuiApps", "guiApps", "bar", "dock"] {
            XCTAssertNotNil(json[key], key)
        }
        let windows = try XCTUnwrap((json["workspaces"] as? [[String: Any]])?.first { $0["id"] as? Int == 1 }?["windows"] as? [[String: Any]])
        let byID = Dictionary(uniqueKeysWithValues: windows.compactMap { w in (w["id"] as? String).map { ($0, w) } })
        let n = try XCTUnwrap(byID[notes.uuidString]); let c = try XCTUnwrap(byID[calc.uuidString])
        XCTAssertEqual(n["kind"] as? String, "notes")
        XCTAssertEqual(c["floating"] as? Bool, true, "the calculator opens as a float")
        XCTAssertEqual(c["focused"] as? Bool, true)
        let bounds = try XCTUnwrap(c["bounds"] as? [String: Double])
        XCTAssertGreaterThan(bounds["width"] ?? 0, 0)
        XCTAssertGreaterThan(bounds["height"] ?? 0, 0)
        let hosts = try XCTUnwrap(json["hosts"] as? [[String: Any]])
        XCTAssertEqual(hosts.first?["name"] as? String, "Box")
        XCTAssertEqual(Set(hosts.first?.keys.map { $0 } ?? []), ["name", "hostname", "port", "username", "viaTailscale"])
        XCTAssertGreaterThan((json["webApps"] as? [Any])?.count ?? 0, 0)
        let text = String(decoding: try JSONSerialization.data(withJSONObject: json), as: UTF8.self)
        XCTAssertFalse(text.contains("HOSTKEYDATA")); XCTAssertFalse(text.contains("SECRET_ENV"))
    }

    func testScreenshotRouteAnswersAPNG() async throws {
        let (wm, window) = try shell()
        defer { window.isHidden = true }
        await drive(wm, .open(.init(kind: .calculator)))
        spin(0.5)
        let router = ControlRouter(config: ControlConfig(enabled: true, allowMeshReadOnly: true))
        let r = await router.handle(HTTPRequest(method: "GET", target: "/v1/screenshot?max_width=600", headers: [:], body: Data(), peer: "127.0.0.1"),
                                    screen: { q in await ShellSight.shared.sight(q) }) { _ in [:] }
        XCTAssertEqual(r.status, 200)
        XCTAssertEqual(r.headers["Content-Type"], "image/png")
        XCTAssertEqual(Array(r.body.prefix(8)), [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        XCTAssertEqual(UIImage(data: r.body)?.size.width, 600)
    }

    // MARK: Web

    private static let fixture = """
    <html><head><title>Fixture</title></head><body>
    <h1>Fixture page</h1>
    <input id="q" oninput="document.getElementById('typed').textContent='typed '+this.value" onchange="document.getElementById('changed').textContent='changed '+this.value">
    <button onclick="document.getElementById('out').textContent='clicked '+document.getElementById('q').value">Go now</button>
    <a id="next" href="/two">Second</a>
    <div id="typed"></div><div id="changed"></div><div id="out"></div>
    </body></html>
    """

    /// A page served from this process on loopback, so navigation is real and needs no network.
    private func servePage() async throws -> URL {
        let listener = HTTPListener(label: "drive-test-page")
        let port = UInt16.random(in: 20000...40000)
        listener.start(port: port) { req in
            let html = req.path == "/two" ? "<html><head><title>Two</title></head><body>Second page</body></html>" : Self.fixture
            return HTTPResponse(status: 200, headers: ["Content-Type": "text/html; charset=utf-8"], body: Data(html.utf8))
        }
        page = listener
        await until("the page server") { listener.isReady }
        return try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)/"))
    }

    private func readText(_ wm: WindowManager, _ tile: UUID) async -> String {
        (await wm.control.drive(.web(.init(id: tile.uuidString, verb: .read)))).body["text"] as? String ?? ""
    }

    func testWebNavigateFillClickReadBackAndForward() async throws {
        let base = try await servePage()
        let (wm, window) = try shell()
        defer { window.isHidden = true }
        let tile = try id(await drive(wm, .open(.init(kind: .browser))))
        await until("the web view") { wm.webSurfaces.object(forKey: tile as NSUUID)?.web != nil }
        let nav = await drive(wm, .web(.init(id: tile.uuidString, verb: .navigate, url: base.absoluteString)))
        XCTAssertEqual(nav["url"] as? String, base.absoluteString)
        await until("the fixture page") { await self.readText(wm, tile).contains("Fixture page") }

        await drive(wm, .web(.init(id: nil, verb: .fill, selector: "#q", value: "hello")))
        let afterFill = await readText(wm, tile)
        XCTAssertTrue(afterFill.contains("typed hello"), "fill fires input: \(afterFill)")
        XCTAssertTrue(afterFill.contains("changed hello"), "fill fires change")

        let click = await drive(wm, .web(.init(id: tile.uuidString, verb: .click, text: "go now")))
        XCTAssertEqual(click["tag"] as? String, "button", "a visible-text match, any case")
        let read = await drive(wm, .web(.init(id: tile.uuidString, verb: .read)))
        XCTAssertEqual(read["title"] as? String, "Fixture")
        XCTAssertEqual(read["url"] as? String, base.absoluteString)
        XCTAssertTrue((read["text"] as? String ?? "").contains("clicked hello"))

        await drive(wm, .web(.init(id: tile.uuidString, verb: .click, selector: "#nothing")), status: 404)
        await drive(wm, .web(.init(id: tile.uuidString, verb: .click, selector: "#next")))
        await until("the second page") { await self.readText(wm, tile).contains("Second page") }
        await drive(wm, .web(.init(id: tile.uuidString, verb: .back)))
        await until("back on the fixture") { await self.readText(wm, tile).contains("Fixture page") }
        await drive(wm, .web(.init(id: tile.uuidString, verb: .forward)))
        await until("forward to the second page") { await self.readText(wm, tile).contains("Second page") }
        await drive(wm, .web(.init(id: tile.uuidString, verb: .reload)))
        await until("the reload") { await self.readText(wm, tile).contains("Second page") }

        let content = await drive(wm, .tileContent(id: tile.uuidString))
        XCTAssertEqual(content["kind"] as? String, "browser")
        XCTAssertEqual(content["url"] as? String, base.appendingPathComponent("two").absoluteString)
        XCTAssertTrue((content["text"] as? String ?? "").contains("Second page"))
    }

    func testIncognitoAndPrivateTilesStayOffTheWire() async throws {
        let base = try await servePage()
        let (wm, window) = try shell()
        defer { window.isHidden = true }
        let incognito = try id(await drive(wm, .open(.init(kind: .browser, url: base.absoluteString, isPrivate: true))))
        XCTAssertEqual(ShellSight.current(wm: wm, incognito)?.isIncognito, true)
        spin(1.5)
        let content = await drive(wm, .tileContent(id: incognito.uuidString))
        XCTAssertTrue(content["url"] is NSNull)
        XCTAssertEqual(content["text"] as? String, "")
        let read = await drive(wm, .web(.init(id: incognito.uuidString, verb: .read)))
        XCTAssertTrue(read["url"] is NSNull)
        XCTAssertEqual(read["text"] as? String, "")
        let state = try XCTUnwrap(ShellSight.shared.sightState()).json
        let text = String(decoding: try JSONSerialization.data(withJSONObject: state), as: UTF8.self)
        XCTAssertFalse(text.contains("127.0.0.1:"), "an incognito address never shows in the state")

        wm.run("tile-private")
        XCTAssertEqual(ShellSight.current(wm: wm, incognito)?.isPrivate, true)
        await drive(wm, .tileContent(id: incognito.uuidString), status: 403)
        await drive(wm, .web(.init(id: incognito.uuidString, verb: .click, text: "Go now")), status: 403)
    }

    // MARK: Terminal, files, notes

    func testTileContentReadsTerminalLinesFilesAndNotes() async throws {
        // The Files tile lists the app's own Documents.
        let folder = "drive-test-" + UUID().uuidString.prefix(8)
        let root = FileServerController.documents.appendingPathComponent(folder, isDirectory: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Inner", isDirectory: true), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: root.appendingPathComponent("a.txt"))
        defer { try? FileManager.default.removeItem(at: root) }
        let (wm, window) = try shell()
        defer { window.isHidden = true }

        let term = try id(await drive(wm, .open(.init(kind: .terminal))))
        let session = DisplayCoordinator.shared.terminal(for: term)
        session.view.feed(text: "first line\r\nsecond line\r\n")
        spin(0.3)
        let lines = await drive(wm, .tileContent(id: term.uuidString))
        XCTAssertEqual(lines["kind"] as? String, "terminal")
        let rows = try XCTUnwrap(lines["lines"] as? [String])
        XCTAssertTrue(rows.contains { $0.contains("first line") }, "\(rows)")
        XCTAssertTrue(rows.contains { $0.contains("second line") })
        XCTAssertNotNil(lines["host"])

        let files = try id(await drive(wm, .open(.init(kind: .files, path: "~/" + folder))))
        await until("the Files listing") {
            let body = (await wm.control.drive(.tileContent(id: files.uuidString))).body
            return (body["entries"] as? [[String: Any]])?.count == 2
        }
        let listing = await drive(wm, .tileContent(id: files.uuidString))
        XCTAssertEqual(listing["path"] as? String, "~/" + folder)
        XCTAssertNotNil(listing["mode"] as? String)
        let entries = try XCTUnwrap(listing["entries"] as? [[String: Any]])
        XCTAssertEqual(Set(entries.compactMap { $0["name"] as? String }), ["Inner", "a.txt"])
        XCTAssertEqual(entries.first { $0["name"] as? String == "Inner" }?["isDir"] as? Bool, true)

        let notes = try id(await drive(wm, .open(.init(kind: .notes))))
        spin(0.5)
        wm.notesBuffers.attach(notes) { "remember the milk" }
        let note = await drive(wm, .tileContent(id: notes.uuidString))
        XCTAssertEqual(note["kind"] as? String, "notes")
        XCTAssertEqual(note["text"] as? String, "remember the milk")
        let focused = await drive(wm, .tileContent(id: nil))
        XCTAssertEqual(focused["id"] as? String, notes.uuidString, "no id reads the focused tile")
    }

    // MARK: Config reload and toast

    func testConfigReloadKeepsTerminalsOpen() async throws {
        let (wm, window) = try shell()
        defer { window.isHidden = true }
        let term = try id(await drive(wm, .open(.init(kind: .terminal))))
        let session = DisplayCoordinator.shared.terminal(for: term)
        session.view.feed(text: "still here\r\n")
        let before = wm.availableWebApps.count
        try Data(#"{"hosts":[{"name":"A","hostname":"a.invalid","username":"u"},{"name":"B","hostname":"b.invalid","username":"u"}],"webApps":[{"name":"New App","url":"https://example.com/new"}]}"#.utf8)
            .write(to: dir.appendingPathComponent("omarchy-pad.json"))
        let reply = await drive(wm, .configReload)
        XCTAssertEqual(reply["hosts"] as? Int, 2)
        XCTAssertEqual(reply["webApps"] as? Int, before + 1)
        XCTAssertEqual(wm.availableWebApps.count, before + 1)
        XCTAssertNotNil(ShellSight.current(wm: wm, term), "the terminal tile survives")
        XCTAssertTrue(DisplayCoordinator.shared.existingTerminal(for: term) === session, "the same session: nothing reconnects")
        let lines = (await drive(wm, .tileContent(id: term.uuidString)))["lines"] as? [String] ?? []
        XCTAssertTrue(lines.contains { $0.contains("still here") })

        try Data("{ not json".utf8).write(to: dir.appendingPathComponent("omarchy-pad.json"))
        await drive(wm, .configReload, status: 422)
        XCTAssertEqual(wm.config.hosts?.count, 2, "a broken file changes nothing")
    }

    func testToastPostsAndExpires() async throws {
        let (wm, window) = try shell()
        defer { window.isHidden = true }
        await drive(wm, .toast("Build finished", duration: 0.3))
        XCTAssertTrue(wm.notifications.state.visible.contains { $0.title == "Build finished" })
        await until("the toast to go") { !wm.notifications.state.visible.contains { $0.title == "Build finished" } }
    }

    // MARK: Over a real socket

    func testLoopbackSocketDrivesKeylessOnlyWhenAllowed() async throws {
        let (wm, window) = try shell()
        defer { window.isHidden = true; wm.control.config = ControlConfig() }
        let port = Int.random(in: 41000...50000)
        func call(_ method: String, _ path: String, _ body: String? = nil, headers: [String: String] = [:]) async throws -> (Int, [String: Any]) {
            var r = URLRequest(url: URL(string: "http://127.0.0.1:\(port)\(path)")!)
            r.httpMethod = method
            r.timeoutInterval = 10
            if let body { r.httpBody = Data(body.utf8); r.setValue("application/json", forHTTPHeaderField: "Content-Type") }
            for (k, v) in headers { r.setValue(v, forHTTPHeaderField: k) }
            let (data, response) = try await URLSession.shared.data(for: r)
            return ((response as? HTTPURLResponse)?.statusCode ?? 0, (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:])
        }
        wm.control.config = ControlConfig(enabled: true, port: port, allowMeshReadOnly: true)
        await until("the control listener") { wm.control.isReady }
        let (readStatus, state) = try await call("GET", "/v1/state")
        XCTAssertEqual(readStatus, 200)
        XCTAssertNotNil(state["hosts"])
        let (refused, _) = try await call("POST", "/v1/toast", #"{"text":"no"}"#)
        XCTAssertEqual(refused, 401, "read-only mesh access never drives")

        wm.control.config = ControlConfig(enabled: true, port: port, allowMeshReadOnly: true, allowMeshDrive: true)
        let (opened, body) = try await call("POST", "/v1/tile/open", #"{"kind":"calc"}"#)
        XCTAssertEqual(opened, 200)
        XCTAssertEqual(body["kind"] as? String, "calculator")
        let (csrf, _) = try await call("POST", "/v1/toast", #"{"text":"x"}"#, headers: ["Origin": "https://evil.example"])
        XCTAssertEqual(csrf, 403)
        let (fetchSite, _) = try await call("GET", "/v1/state", headers: ["Sec-Fetch-Site": "cross-site"])
        XCTAssertEqual(fetchSite, 403)
    }
}
