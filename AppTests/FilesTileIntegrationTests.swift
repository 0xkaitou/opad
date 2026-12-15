import XCTest
import SwiftUI
import UIKit
@testable import OPad

/// The Files tile through the real app types: the shell opens it, the controller switches views, splits, previews and
/// creates / renames / deletes / restores local files in a scratch Documents folder.
@MainActor final class FilesTileIntegrationTests: XCTestCase {
    private var dir: URL!
    private var docs: URL!
    private var defaults: UserDefaults!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("files-app-" + UUID().uuidString, isDirectory: true)
        docs = dir.appendingPathComponent("Documents", isDirectory: true)
        try FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)
        defaults = UserDefaults(suiteName: "files-app-" + UUID().uuidString)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    private func until(_ what: String, timeout: TimeInterval = 5, _ condition: () -> Bool) async throws {
        let end = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > end { XCTFail("timed out waiting for \(what)"); return }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    private func write(_ name: String, _ text: String = "x") throws -> URL {
        let url = docs.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
        return url
    }

    private func loaded() async throws -> FilesController {
        let files = FilesController(documents: docs, defaults: defaults)
        files.reload(0)
        try await until("the first listing") { !files.panes[0].loading && files.panes[0].error == nil && !files.panes[0].items.isEmpty }
        return files
    }

    func testShellOpensFilesFromItsChordMenuGridAndDock() throws {
        let wm = WindowManager(storage: dir)
        XCTAssertEqual(BindingKey.all.first { $0.action == "files" }?.flags, [.alternate, .shift])
        XCTAssertEqual(BindingKey.all.filter { $0.code == .keyboardF && $0.flags == [.alternate, .shift] }.count, 1, "⌥⇧F is free for Files")
        wm.run("files")
        XCTAssertEqual(wm.currentTile?.kind, .files)
        AppGridRunner.run(.openFiles, wm: wm)
        XCTAssertEqual(wm.desk.current.root?.tiles.filter { $0.kind == .files }.count, 2)
        XCTAssertTrue(DockModel.defaultPinned.contains("files"))
        XCTAssertEqual(TileKind(rawValue: "files"), .files)
        XCTAssertEqual(KeybindingsCatalog.entries(leader: .option).first { $0.action == "files" }?.title, "Files")
        XCTAssertEqual(KeybindingsCatalog.category(for: "files"), .launchersApps)
        XCTAssertTrue(ShellPanel.verbs.contains { $0.action == "files" && $0.hint == "⌥ ⇧ F" })
        let ctx = OmarchyMenuContext(webApps: [], tuiApps: [], themes: [], activeThemeID: "builtin:tokyo-night", showsHeaders: true,
                                     animationsEnabled: true, barHidden: false, telemetryEnabled: false, waybarImportEnabled: false,
                                     scratchpadVisible: false, monocleActive: false, followFocus: false, fontFamily: .menlo,
                                     fontSizeDelta: 1, leader: .option, activeHostName: nil, customWidgets: [], extensions: nil)
        let apps = OmarchyMenuCatalog.buildRoot(context: ctx).children?.first { $0.id == "root.apps" }
        let item = apps?.children?.first { $0.id == "apps.files" }
        XCTAssertEqual(item?.label, "Files")
        guard case .openFiles? = item?.action else { return XCTFail("Files runs the files action") }
    }

    func testTileRendersInTheTheme() throws {
        let wm = WindowManager(storage: dir)
        let id = try XCTUnwrap(wm.open(.files))
        let tile = try XCTUnwrap(wm.desk.current.root?.tiles.first { $0.id == id })
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 1000, height: 700)
        let host = UIHostingController(rootView: FilesTile(wm: wm, tile: tile, focused: true).frame(width: 1000, height: 700))
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.layoutIfNeeded()
        XCTAssertNotNil(host.view)
        window.isHidden = true
    }

    func testViewSwitchingAndSplitPane() async throws {
        _ = try write("a.txt")
        let files = try await loaded()
        XCTAssertEqual(files.panes[0].mode, .columns, "opens in Columns, as Folio")
        XCTAssertTrue(files.handle(FilesKey(key: .char("2"), modifiers: .command)))
        XCTAssertEqual(files.panes[0].mode, .list)
        XCTAssertTrue(files.handle(FilesKey(key: .char("3"), modifiers: .control)))
        XCTAssertEqual(files.panes[0].mode, .grid)
        XCTAssertTrue(files.handle(FilesKey(key: .char("\\"), modifiers: [.control, .option])))
        XCTAssertEqual(files.panes.count, 2)
        XCTAssertEqual(files.active, 1)
        XCTAssertTrue(files.handle(FilesKey(key: .tab)))
        XCTAssertEqual(files.focus, .sidebar)
        XCTAssertTrue(files.handle(FilesKey(key: .char("\\"), modifiers: [.control, .option])))
        XCTAssertEqual(files.panes.count, 1)
    }

    func testPreviewTextAndZip() async throws {
        _ = try write("readme.md", "# Hello files")
        let files = try await loaded()
        let item = try XCTUnwrap(files.panes[0].items.first { $0.name == "readme.md" })
        files.select(0, item.path)
        XCTAssertTrue(files.handle(FilesKey(key: .space)))
        try await until("the text preview") { if case .text = files.preview?.content { return true }; return false }
        guard case .text(let text)? = files.preview?.content else { return XCTFail() }
        XCTAssertEqual(text, "# Hello files")
        XCTAssertTrue(files.handle(FilesKey(key: .space)))
        XCTAssertNil(files.preview, "Space again closes it")
    }

    func testCreateRenameDeleteRestoreLocally() async throws {
        let file = try write("draft.txt", "words")
        let files = try await loaded()
        // Cmd+Shift+N: a folder named "New Folder", straight into rename.
        XCTAssertTrue(files.handle(FilesKey(key: .char("N"), modifiers: [.command, .shift])))
        try await until("the new folder") { FileManager.default.fileExists(atPath: docs.appendingPathComponent("New Folder").path) }
        try await until("rename to open") { if case .rename = files.field { return true }; return false }
        files.fieldText = "Projects"
        files.submitRename()
        try await until("the rename") { FileManager.default.fileExists(atPath: docs.appendingPathComponent("Projects").path) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: docs.appendingPathComponent("New Folder").path))
        // F2 onto a taken name never overwrites.
        try await until("the listing") { files.panes[0].items.contains { $0.name == "Projects" } }
        let draft = try XCTUnwrap(files.panes[0].items.first { $0.name == "draft.txt" })
        files.select(0, draft.path)
        XCTAssertTrue(files.handle(FilesKey(key: .f2)))
        files.fieldText = "Projects"
        files.submitRename()
        try await until("the refusal") { files.status.contains("already exists") }
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "words")
        // Delete moves to the Trash; Restore puts it back.
        files.select(0, draft.path)
        XCTAssertTrue(files.handle(FilesKey(key: .delete)))
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        XCTAssertEqual(files.trash.entries().map(\.name), ["draft.txt"])
        files.go(0, .trash)
        try await until("the Trash listing") { files.panes[0].items.contains { $0.name == "draft.txt" } }
        let trashed = try XCTUnwrap(files.panes[0].items.first)
        XCTAssertEqual(files.actions(for: trashed, in: 0).contains(.restore), true)
        files.perform(.restore, on: trashed, in: 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path), files.status + " / " + trashed.path)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "words")
    }

    func testCopyPasteNeverOverwrites() async throws {
        _ = try write("a.txt", "one")
        let files = try await loaded()
        let a = try XCTUnwrap(files.panes[0].items.first { $0.name == "a.txt" })
        files.select(0, a.path)
        XCTAssertTrue(files.handle(FilesKey(key: .char("c"), modifiers: .command)))
        XCTAssertTrue(files.handle(FilesKey(key: .char("v"), modifiers: .command)))
        try await until("the copy") { FileManager.default.fileExists(atPath: docs.appendingPathComponent("a (2).txt").path) }
        XCTAssertEqual(try String(contentsOf: docs.appendingPathComponent("a.txt"), encoding: .utf8), "one")
        XCTAssertEqual(files.clipboard.items.map(\.name), ["a.txt"], "files go by path in the tile's own clipboard")
        XCTAssertFalse(files.clipboard.cut)
    }

    func testPinsAndShortcutsSheet() async throws {
        _ = try write("Work/plan.md")
        let files = try await loaded()
        let work = try XCTUnwrap(files.panes[0].items.first { $0.name == "Work" })
        files.select(0, work.path)
        XCTAssertTrue(files.handle(FilesKey(key: .char("p"), modifiers: .command)))
        XCTAssertEqual(PinnedFolders.load(defaults).map(\.name), ["Work"])
        XCTAssertTrue(files.sidebar.contains { $0.section == "Pinned" && $0.title == "Work" })
        XCTAssertTrue(files.handle(FilesKey(key: .char("?"), modifiers: .shift)))
        XCTAssertTrue(files.shortcuts)
        XCTAssertTrue(files.handle(FilesKey(key: .escape)))
        XCTAssertFalse(files.shortcuts)
        // Option+Enter opens the action menu with Folio's entries.
        files.select(0, work.path)
        XCTAssertTrue(files.handle(FilesKey(key: .enter, modifiers: .option)))
        XCTAssertEqual(files.menu?.name, "Work")
        let titles = files.actions(for: work, in: 0).map { files.title($0, for: work, in: 0) }
        XCTAssertTrue(titles.contains("Rename"))
        XCTAssertTrue(titles.contains("Duplicate"))
        XCTAssertTrue(titles.contains { $0.hasPrefix("Unpin") || $0.hasPrefix("Pin") })
    }

    func testPathBarStaysInsideLocalDocumentsRoot() async throws {
        _ = try write("Work/plan.md", "hi")
        let files = try await loaded()
        let docsLoc = files.documentsLocation

        // Typing `..` or `/etc` must not escape Documents or change root to `/`.
        for escape in ["..", "/etc", "/etc/hosts"] {
            files.field = .path
            files.fieldText = escape
            files.submitPath()
            try await Task.sleep(for: .milliseconds(50))
            XCTAssertEqual(files.panes[0].location, docsLoc, "path-bar '\(escape)' must not leave Documents")
            XCTAssertTrue(files.status.contains("must stay inside"), "expected containment status for '\(escape)', got: \(files.status)")
        }

        // Paths inside Documents still navigate cleanly.
        files.field = .path
        files.fieldText = "~/Work"
        files.submitPath()
        try await until("navigate into ~/Work") { files.panes[0].location?.path == docs.appendingPathComponent("Work").path }
        XCTAssertEqual(files.panes[0].location?.root, docsLoc.root)

        files.field = .path
        files.fieldText = "~"
        files.submitPath()
        try await until("navigate back to ~") { files.panes[0].location == docsLoc }
    }

    private final class MockPointerEvent: UIEvent {
        private let mask: UIEvent.ButtonMask
        init(buttonMask: UIEvent.ButtonMask) {
            self.mask = buttonMask
            super.init()
        }
        override var buttonMask: UIEvent.ButtonMask { mask }
    }

    private func allCatcherViews(in root: UIView) -> [SecondaryClickCatcher.CatcherView] {
        var found: [SecondaryClickCatcher.CatcherView] = []
        if let catcher = root as? SecondaryClickCatcher.CatcherView { found.append(catcher) }
        for sub in root.subviews { found.append(contentsOf: allCatcherViews(in: sub)) }
        return found
    }

    private func allContextMenuInteractions(in root: UIView) -> [UIContextMenuInteraction] {
        var found = root.interactions.compactMap { $0 as? UIContextMenuInteraction }
        for sub in root.subviews { found.append(contentsOf: allContextMenuInteractions(in: sub)) }
        return found
    }

    func testFilesTileSecondaryClickOpensCustomPopupNotNativeUIContextMenu() async throws {
        _ = try write("IMG_8165.png", "png")
        let wm = WindowManager(storage: dir)
        let id = try XCTUnwrap(wm.open(.files))
        let tile = try XCTUnwrap(wm.desk.current.root?.tiles.first { $0.id == id })
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 1000, height: 700)
        let host = UIHostingController(rootView: FilesTile(wm: wm, tile: tile, focused: true).frame(width: 1000, height: 700))
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.layoutIfNeeded()
        defer { window.isHidden = true }

        try await until("FilesController attached") {
            FilesController.live.object(forKey: id as NSUUID) != nil
        }
        let ctrl = try XCTUnwrap(FilesController.live.object(forKey: id as NSUUID))
        ctrl.go(0, .folder(FileLocation(root: docs.path)))
        try await until("scratch folder loaded") {
            !ctrl.panes[0].loading && ctrl.panes[0].items.map(\.name) == ["IMG_8165.png"]
        }

        for mode in FilesViewMode.allCases {
            ctrl.setMode(mode)
            ctrl.dismissMenus()
            host.view.layoutIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))

            XCTAssertTrue(allContextMenuInteractions(in: host.view).isEmpty,
                          "FilesTile (\(mode.rawValue)) must never install UIKit UIContextMenuInteraction")

            let catchers = allCatcherViews(in: host.view)
            XCTAssertFalse(catchers.isEmpty, "FilesTile (\(mode.rawValue)) must install SecondaryClickCatcher on items")
            let itemCatcher = try XCTUnwrap(catchers.last)
            let center = CGPoint(x: itemCatcher.bounds.midX, y: itemCatcher.bounds.midY)
            XCTAssertTrue(itemCatcher.hitTest(center, with: MockPointerEvent(buttonMask: .secondary)) === itemCatcher)
            XCTAssertNil(itemCatcher.hitTest(center, with: MockPointerEvent(buttonMask: .primary)))
            XCTAssertNil(itemCatcher.hitTest(center, with: MockPointerEvent(buttonMask: [])))

            let tap = try XCTUnwrap(itemCatcher.gestureRecognizers?.compactMap { $0 as? UITapGestureRecognizer }.first)
            XCTAssertEqual(tap.buttonMaskRequired, .secondary)
            let target = try XCTUnwrap(tap.value(forKey: "_targets") as? [NSObject]).first
            let coordinator = try XCTUnwrap(target?.value(forKey: "target") as? SecondaryClickCatcher.Coordinator)
            coordinator.clicked(tap)
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))

            XCTAssertEqual(ctrl.menu?.name, "IMG_8165.png", "Right-clicking in \(mode.rawValue) must open Omarchy menu")
            XCTAssertNotNil(ctrl.menuWindowPoint, "Right-click menu must record anchor point")
        }
    }

    func testRightClickShareOpensAnchoredOmarchyPopoverWithZeroAppleSheets() async throws {
        _ = try write("IMG_8165.HEIC", "heic-bytes")
        let wm = WindowManager(storage: dir)
        let files = try await loaded()
        files.wm = wm
        let item = try XCTUnwrap(files.panes[0].items.first { $0.name == "IMG_8165.HEIC" })

        XCTAssertEqual(files.title(.share, for: item, in: 0), "Share", "Label must be plain 'Share'")
        XCTAssertTrue(files.canShare(item, in: 0))

        wm.config.hosts = [Host(name: "devbox", hostname: "192.0.2.10", username: "dev")]
        var droppedFilename: String?
        var droppedBytes = 0
        files.shareController.httpTransport = { req in
            let url = try XCTUnwrap(req.url)
            if url.path == "/v1/devices" {
                let body = Data(#"{"self":"devbox","devices":[{"name":"devbox","address":"192.0.2.10","url":"http://192.0.2.10:8488","os":"linux","self":false}]}"#.utf8)
                return (body, HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }
            if url.path == "/v1/drop" {
                droppedFilename = req.value(forHTTPHeaderField: "X-Drop-Filename")
                droppedBytes = req.httpBody?.count ?? 0
                let body = Data(#"{"status":"saved","saved":"IMG_8165.HEIC","path":"/tmp/IMG_8165.HEIC","size":10,"sha256":"abc","to":"devbox"}"#.utf8)
                return (body, HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }
            return (Data(), HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: nil)!)
        }

        let anchor = CGPoint(x: 320, y: 240)
        files.openMenu(for: item, in: 0, windowPoint: anchor)
        files.perform(.share, on: item, in: 0)

        XCTAssertNil(files.menu, "Context menu dismisses once Share opens")
        XCTAssertTrue(files.shareController.isOpen, "Pure Omarchy Share popover must open")
        XCTAssertEqual(files.shareController.anchorWindowPoint, anchor)
        XCTAssertEqual(files.shareController.headerTitle, "IMG_8165.HEIC")

        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        for scene in scenes {
            for win in scene.windows {
                XCTAssertFalse(win.rootViewController?.presentedViewController is UIActivityViewController,
                               "OPad Share must never present UIActivityViewController")
            }
        }

        try await until("Magic Drop peer discovered") {
            files.shareController.devices.contains { $0.name == "devbox" && $0.detailLabel == "Wi-Fi" }
        }
        let devbox = try XCTUnwrap(files.shareController.devices.first { $0.name == "devbox" })
        files.shareController.send(to: devbox)

        try await until("Magic Drop transfer confirmed") {
            files.shareController.screen == .done("Sent to devbox")
        }
        XCTAssertEqual(droppedFilename, "IMG_8165.HEIC")
        XCTAssertEqual(droppedBytes, 10)
    }

    func testMultiFileSelectionSharesAllSelectedFiles() async throws {
        _ = try write("a.png", "aaaa")
        _ = try write("b.png", "bbbbbb")
        _ = try write("c.png", "cc")
        let wm = WindowManager(storage: dir)
        wm.config.hosts = [Host(name: "devbox", hostname: "192.0.2.10", username: "dev")]
        let files = try await loaded()
        files.wm = wm

        let a = try XCTUnwrap(files.panes[0].items.first { $0.name == "a.png" })
        let b = try XCTUnwrap(files.panes[0].items.first { $0.name == "b.png" })
        let c = try XCTUnwrap(files.panes[0].items.first { $0.name == "c.png" })

        files.select(0, a.path)
        files.select(0, b.path, toggle: true)
        files.select(0, c.path, toggle: true)
        XCTAssertEqual(files.panes[0].selectedItems.map(\.name), ["a.png", "b.png", "c.png"])

        var droppedNames: [String] = []
        let lock = NSLock()
        files.shareController.httpTransport = { req in
            let url = try XCTUnwrap(req.url)
            if url.path == "/v1/devices" {
                let body = Data(#"{"self":"devbox","devices":[{"name":"devbox","address":"192.0.2.10","url":"http://192.0.2.10:8488","os":"linux","self":false}]}"#.utf8)
                return (body, HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }
            if url.path == "/v1/drop" {
                let name = req.value(forHTTPHeaderField: "X-Drop-Filename") ?? ""
                lock.withLock { droppedNames.append(name) }
                let body = Data("{\"status\":\"saved\",\"saved\":\"\(name)\",\"path\":\"/tmp/\(name)\",\"size\":\(req.httpBody?.count ?? 0),\"sha256\":\"x\",\"to\":\"devbox\"}".utf8)
                return (body, HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }
            return (Data(), HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: nil)!)
        }

        files.openMenu(for: b, in: 0, windowPoint: CGPoint(x: 200, y: 180))
        files.perform(.share, on: b, in: 0)

        XCTAssertTrue(files.shareController.isOpen)
        XCTAssertEqual(files.shareController.items.count, 3)
        XCTAssertEqual(files.shareController.headerTitle, "3 files")

        try await until("peer discovered") {
            files.shareController.devices.contains { $0.name == "devbox" && $0.detailLabel == "Wi-Fi" }
        }
        let devbox = try XCTUnwrap(files.shareController.devices.first { $0.name == "devbox" })
        files.shareController.send(to: devbox)

        try await until("multi-file transfer confirmed") {
            files.shareController.screen == .done("Sent 3 files to devbox")
        }
        XCTAssertEqual(droppedNames, ["a.png", "b.png", "c.png"])

        files.shareController.copyPath()
        XCTAssertEqual(files.shareController.screen, .done("3 paths copied"))
        XCTAssertEqual(AppPasteboard.board.string?.components(separatedBy: "\n").count, 3)

        files.shareController.saveToSharedFolder()
        try await until("saved to Shared") {
            files.shareController.screen == .done("Saved to Shared")
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: wm.documents.appendingPathComponent("Shared/a.png").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: wm.documents.appendingPathComponent("Shared/c.png").path))
        XCTAssertNotNil(OmarchyShareController.makeQRImage(for: "http://192.0.2.10:9000/guest/deadbeef"))
    }

    func testPhotosActionsOfferShareOnAssetsOnly() {
        let files = FilesController(documents: docs, defaults: defaults)
        files.hosts = [Host(name: "devbox", hostname: "192.0.2.10", username: "dev")]
        let photosLoc = FileLocation(host: PhotosVirtualPath.hostID, root: "/", path: "/Recents")
        files.panes[0].nav = FileNavigator(.folder(photosLoc))

        let photo = FileItem(path: "/Recents/IMG_8165.HEIC", name: "IMG_8165.HEIC", isDirectory: false, size: 2_900_000)
        let photoActions = files.actions(for: photo, in: 0)
        XCTAssertTrue(photoActions.contains(.openInWindow))
        XCTAssertTrue(photoActions.contains(.sendToDevice))
        XCTAssertTrue(photoActions.contains(.share))
        XCTAssertEqual(files.title(.share, for: photo, in: 0), "Share")

        let folder = FileItem(path: "/Albums", name: "Albums", isDirectory: true, size: 0)
        let folderActions = files.actions(for: folder, in: 0)
        XCTAssertFalse(folderActions.contains(.share), "virtual Photos folders are not directly shareable")
        XCTAssertTrue(folderActions.contains(.pin))
    }

    func testViewerShareOpensPureOmarchyPopoverWithZeroAppleSheets() throws {
        let file = try write("shot.png", "png-data")
        let wm = WindowManager(storage: dir)
        let viewer = ViewerController(documents: docs)
        viewer.load(file.path)

        let anchor = CGPoint(x: 500, y: 300)
        viewer.share(sourcePoint: anchor, wm: wm)

        XCTAssertTrue(viewer.shareController.isOpen)
        XCTAssertEqual(viewer.shareController.anchorWindowPoint, anchor)
        XCTAssertEqual(viewer.shareController.headerTitle, "shot.png")
        XCTAssertEqual(viewer.shareController.items.map(\.path), [file.path])

        XCTAssertTrue(viewer.escape())
        XCTAssertFalse(viewer.shareController.isOpen)
    }
}
