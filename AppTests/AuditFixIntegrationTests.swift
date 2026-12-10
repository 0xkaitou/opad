import XCTest
import SwiftUI
import UIKit
import WebKit
@testable import OPad

/// Fixes from the b8d759f simulator audit, through the real app types.
@MainActor final class AuditFixIntegrationTests: XCTestCase {
    private var dir: URL!
    override func setUp() {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("audit-" + UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    private func spin(_ seconds: TimeInterval) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }

    private func mount(_ wm: WindowManager) throws -> ShellWindow {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = ShellWindow(windowScene: scene)
        window.manager = wm
        window.rootViewController = DesktopHostingController(rootView: ShellView(wm: wm))
        window.makeKeyAndVisible()
        wm.sceneWindow = window
        spin(1.0)
        return window
    }

    private func meanBrightness(of view: UIView, in image: UIImage, window: UIWindow) -> Double {
        let rect = view.convert(view.bounds, to: window).insetBy(dx: 20, dy: 20)
        let size = window.bounds.size
        let w = Int(size.width), h = Int(size.height)
        var px = [UInt8](repeating: 0, count: w * h * 4)
        let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.translateBy(x: 0, y: CGFloat(h)); ctx.scaleBy(x: 1, y: -1)
        UIGraphicsPushContext(ctx); image.draw(in: CGRect(origin: .zero, size: size)); UIGraphicsPopContext()
        var sum = 0.0, n = 0.0
        for y in stride(from: max(0, Int(rect.minY)), to: min(h, Int(rect.maxY)), by: 4) {
            for x in stride(from: max(0, Int(rect.minX)), to: min(w, Int(rect.maxX)), by: 4) {
                let i = (y * w + x) * 4; sum += Double(px[i]) + Double(px[i + 1]) + Double(px[i + 2]); n += 3
            }
        }
        return n > 0 ? sum / n : 0
    }

    private func until(_ what: String, timeout: TimeInterval = 5, _ condition: () -> Bool) async throws {
        let end = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > end { XCTFail("timed out waiting for \(what)"); return }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    private func bodyText(_ web: WKWebView) async throws -> String {
        let text = try await web.evaluateJavaScript("document.body ? document.body.textContent : ''")
        return text as? String ?? ""
    }

    // MARK: P1-5 a floated start page stays drawn

    /// The start page is an HTML string; WebKit's own reload of it was an empty about:blank, drawn black.
    func testReloadOfTheStartPageDrawsItAgain() async throws {
        let web = TileWebView(frame: CGRect(x: 0, y: 0, width: 600, height: 400), configuration: WKWebViewConfiguration())
        web.loadHTMLString("<body>LOCAL PAGE start</body>", baseURL: nil)
        try await until("the start page") { !web.isLoading && web.url != nil }
        try await Task.sleep(for: .milliseconds(200))
        let first = try await bodyText(web)
        XCTAssertTrue(first.contains("LOCAL PAGE"))
        web.reload()
        try await Task.sleep(for: .milliseconds(300))
        try await until("the reload") { !web.isLoading }
        let again = try await bodyText(web)
        XCTAssertTrue(again.contains("LOCAL PAGE"), "a reload draws the start page again, never an empty page")
        web.loadHTMLString("<body>other</body>", baseURL: URL(string: "https://example.com/"))
        XCTAssertNil(web.startHTML, "a page with a base URL reloads the WebKit way")
    }

    private func floated(_ action: String) async throws {
        let wm = WindowManager(storage: dir)
        let window = try mount(wm)
        window.frame = CGRect(x: 0, y: 0, width: 1210, height: 834)
        spin(0.5)
        wm.desk.current.root = nil; wm.desk.current.focus = nil
        wm.run(action)
        let id = try XCTUnwrap(wm.currentTile?.id)
        spin(2.5)
        let web = try XCTUnwrap(wm.webSurfaces.object(forKey: id as NSUUID)?.web)
        wm.run("popout-toggle")
        spin(3.0)
        let image = await ShellSight.frontImage(wm: wm)
        let shot = try XCTUnwrap(image)
        XCTAssertGreaterThan(meanBrightness(of: web, in: shot, window: window), 20, "\(action): the floated page is drawn, not solid black")
        var text = ""
        let end = Date().addingTimeInterval(10)
        while !text.contains("LOCAL PAGE"), Date() < end {
            text = (try? await bodyText(web)) ?? ""
            if !text.contains("LOCAL PAGE") { try await Task.sleep(for: .milliseconds(200)) }
        }
        XCTAssertTrue(text.contains("LOCAL PAGE"), "\(action): the start page survives the float, got \(text.prefix(80)) at \(String(describing: web.url))")
        window.isHidden = true
    }

    func testFloatedPrivateBrowserStaysDrawn() async throws { try await floated("browser-private") }
    func testFloatedBrowserStaysDrawn() async throws { try await floated("web") }

    // MARK: Files

    private func files() throws -> (FilesController, URL) {
        let docs = dir.appendingPathComponent("Documents", isDirectory: true)
        try FileManager.default.createDirectory(at: docs.appendingPathComponent("Parent/Child", isDirectory: true), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: docs.appendingPathComponent("Parent/a.txt"))
        try Data("x".utf8).write(to: docs.appendingPathComponent("Parent/Child/b.txt"))
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "audit-" + UUID().uuidString))
        return (FilesController(documents: docs, defaults: defaults), docs)
    }

    private func host<V: View>(_ view: V) -> UIWindow {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 590, height: 500))
        window.rootViewController = UIHostingController(rootView: view)
        window.isHidden = false
        window.layoutIfNeeded()
        spin(0.2)
        return window
    }

    /// P0-1: Trash and Recents in Columns mode drew `pane.location!` and crashed.
    func testColumnsOnTrashAndRecentsDrawsWithoutCrashing() async throws {
        let (files, _) = try files()
        let theme = WindowManager(storage: dir).theme
        files.setMode(.columns)
        for place in [FilePlace.trash, .recents] {
            files.go(0, place)
            let window = host(FilesColumnsView(files: files, index: 0, theme: theme).frame(width: 590, height: 500))
            let pane = host(FilesPaneView(files: files, index: 0, theme: theme).frame(width: 590, height: 500))
            XCTAssertNotNil(window.rootViewController?.view)
            XCTAssertNotNil(pane.rootViewController?.view)
            window.isHidden = true; pane.isHidden = true
        }
    }

    /// P0-2: closing the split pane redrew pane 1 after it was gone.
    func testClosingTheSplitPaneDrawsWithoutCrashing() async throws {
        let (files, _) = try files()
        let theme = WindowManager(storage: dir).theme
        files.reload(0)
        try await until("the listing") { !files.panes[0].loading }
        files.toggleSplit()
        XCTAssertEqual(files.panes.count, 2)
        var windows: [UIWindow] = []
        for mode in [FilesViewMode.columns, .list, .grid] {
            files.panes[1].mode = mode
            windows.append(host(FilesPaneView(files: files, index: 1, theme: theme).frame(width: 590, height: 500)))
        }
        windows.append(host(FilesColumnsView(files: files, index: 1, theme: theme)))
        windows.append(host(FilesListView(files: files, index: 1, theme: theme)))
        windows.append(host(FilesGridView(files: files, index: 1, theme: theme)))
        files.toggleSplit()
        XCTAssertEqual(files.panes.count, 1)
        spin(0.3)
        for w in windows { w.layoutIfNeeded(); w.isHidden = true }
    }

    /// P1-1: going into a subfolder in Columns cleared the parent column for good.
    func testColumnsKeepTheParentListingAfterGoingIn() async throws {
        let (files, docs) = try files()
        files.setMode(.columns)
        let parent = docs.appendingPathComponent("Parent").path
        let child = docs.appendingPathComponent("Parent/Child").path
        files.go(0, .folder(FileLocation(root: docs.path, path: parent)))
        try await until("the parent") { !files.panes[0].loading && !files.panes[0].items.isEmpty }
        files.go(0, .folder(FileLocation(root: docs.path, path: child)))
        try await until("the child and its parent column") {
            !files.panes[0].loading && !(files.panes[0].listing[FilePath.normalized(parent)] ?? []).isEmpty
        }
        XCTAssertTrue(files.columnPaths(0).contains(FilePath.normalized(parent)))
        XCTAssertTrue(files.panes[0].listing[FilePath.normalized(parent)]?.contains { $0.name == "Child" } == true)
    }

    func testFilesShowFriendlyPathsAndASingularCount() throws {
        let (files, docs) = try files()
        XCTAssertEqual(files.friendlyPath(docs.path), "~")
        XCTAssertEqual(files.friendlyPath(docs.appendingPathComponent("Parent").path), "~/Parent")
        XCTAssertEqual(FilesController.itemCount(1), "1 item")
        XCTAssertEqual(FilesController.itemCount(2), "2 items")
    }

    // MARK: P1-3 Sign ink

    func testSignCanvasStaysLightInDarkMode() throws {
        let viewer = ViewerController(documents: dir)
        XCTAssertEqual(viewer.canvas.overrideUserInterfaceStyle, .light, "ink is drawn for a white page, never inverted to white")
    }

    // MARK: P2 Calculator tape and the menu tick

    func testCalculatorTapeShowsPrettyOperators() {
        XCTAssertEqual(CalcFormat.pretty("12*7"), "12×7")
        XCTAssertEqual(CalcFormat.pretty("9/3"), "9÷3")
    }

    func testShowBarTickFollowsTheBar() throws {
        let wm = WindowManager(storage: dir)
        func tick(_ nav: OmarchyMenuNavigator) -> Bool? {
            func find(_ item: OmarchyMenuItem) -> OmarchyMenuItem? {
                if item.id == "appearance.style.bar.visible" { return item }
                for c in item.children ?? [] { if let f = find(c) { return f } }
                return nil
            }
            return nav.stack.first.flatMap(find)?.checked
        }
        let shown = wm.barHidden
        var nav = OmarchyMenuNavigator(root: wm.buildOmarchyMenuRoot())
        XCTAssertEqual(tick(nav), !shown)
        wm.run("toggle-bar")
        XCTAssertNotEqual(wm.barHidden, shown)
        nav.refresh(root: wm.buildOmarchyMenuRoot())
        XCTAssertEqual(tick(nav), shown, "the tick follows the bar after a refresh")
        wm.run("toggle-bar")
    }
}
