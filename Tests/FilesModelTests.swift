import XCTest

final class FilesModelTests: XCTestCase {
    private var temp: URL!

    override func setUpWithError() throws {
        temp = FileManager.default.temporaryDirectory.appendingPathComponent("files-tests-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: temp) }

    private func write(_ name: String, _ text: String = "x", in folder: URL? = nil) throws -> URL {
        let url = (folder ?? temp).appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
        return url
    }

    // MARK: Naming

    func testCollisionNamingNeverOverwrites() {
        XCTAssertEqual(FileNaming.unique("a.png", taken: []), "a.png")
        XCTAssertEqual(FileNaming.unique("a.png", taken: ["a.png"]), "a (2).png")
        XCTAssertEqual(FileNaming.unique("a.png", taken: ["a.png", "a (2).png"]), "a (3).png")
        XCTAssertEqual(FileNaming.unique("a (2).png", taken: ["a (2).png"]), "a (3).png")
        XCTAssertEqual(FileNaming.unique("notes", taken: ["notes"]), "notes (2)")
        XCTAssertEqual(FileNaming.unique("pack.tar.gz", taken: ["pack.tar.gz"]), "pack (2).tar.gz")
        XCTAssertEqual(FileNaming.unique(".env", taken: [".env"]), ".env (2)")
        XCTAssertEqual(FileNaming.newFolder(taken: ["New Folder"]), "New Folder (2)")
    }

    func testNameValidity() {
        XCTAssertTrue(FileNaming.isValid("report.md"))
        for bad in ["", "  ", ".", "..", "a/b", String(repeating: "x", count: 256)] { XCTAssertFalse(FileNaming.isValid(bad), bad) }
    }

    // MARK: Paths and navigation

    func testPathsAndChain() {
        XCTAssertEqual(FilePath.normalized("/a//b/./c/"), "/a/b/c")
        XCTAssertEqual(FilePath.parent("/a/b"), "/a")
        XCTAssertEqual(FilePath.name("/a/b.txt"), "b.txt")
        XCTAssertTrue(FilePath.contains("/a", "/a/b"))
        XCTAssertFalse(FilePath.contains("/a", "/ab"))
        XCTAssertEqual(FilePath.chain(root: "/docs", to: "/docs/x/y"), ["/docs", "/docs/x", "/docs/x/y"])
        XCTAssertEqual(FilePath.chain(root: "/", to: "/etc"), ["/", "/etc"])
        XCTAssertEqual(FilePath.resolve("~/n", from: "/docs/x", root: "/docs"), "/docs/n")
        XCTAssertEqual(FilePath.resolve("sub", from: "/docs/x", root: "/docs"), "/docs/x/sub")
        XCTAssertEqual(FilePath.resolve("/etc", from: "/docs/x", root: "/docs"), "/etc")
    }

    func testBackForwardUp() {
        let root = FileLocation(root: "/docs")
        var nav = FileNavigator(.folder(root))
        XCTAssertFalse(nav.goUp(), "Up stops at the root")
        nav.go(.folder(root.child("a")))
        nav.go(.folder(root.child("a").child("b")))
        XCTAssertTrue(nav.goBack())
        XCTAssertEqual(nav.current.location?.path, "/docs/a")
        XCTAssertTrue(nav.canGoForward)
        XCTAssertTrue(nav.goForward())
        XCTAssertEqual(nav.current.location?.path, "/docs/a/b")
        XCTAssertTrue(nav.goUp())
        XCTAssertEqual(nav.current.location?.path, "/docs/a")
        XCTAssertFalse(nav.canGoForward, "a new step clears Forward")
        nav.go(.trash)
        XCTAssertEqual(nav.current, .trash)
        for i in 0..<150 { nav.go(.folder(root.child("f\(i)"))) }
        XCTAssertEqual(nav.back.count, FileNavigator.limit)
    }

    // MARK: Tree, search, columns

    func testTreeRowsAndCollapse() {
        let a = FileItem(path: "/d/a", name: "a", isDirectory: true), b = FileItem(path: "/d/a/b", name: "b", isDirectory: true)
        let c = FileItem(path: "/d/a/b/c.txt", name: "c.txt", isDirectory: false), z = FileItem(path: "/d/z.txt", name: "z.txt", isDirectory: false)
        var tree = FileTree()
        let kids = ["/d/a": [b], "/d/a/b": [c]]
        XCTAssertEqual(tree.rows([a, z], children: kids).map(\.item.name), ["a", "z.txt"])
        tree.toggle("/d/a"); tree.toggle("/d/a/b")
        XCTAssertEqual(tree.rows([a, z], children: kids).map { "\($0.depth)\($0.item.name)" }, ["0a", "1b", "2c.txt", "0z.txt"])
        tree.toggle("/d/a")
        XCTAssertTrue(tree.expanded.isEmpty, "closing a folder closes what is inside it")
    }

    func testSearchMatchesAndSorting() {
        XCTAssertTrue(FileSearch.matches("Quarterly Report.pdf", query: "report"))
        XCTAssertFalse(FileSearch.matches("notes.md", query: "report"))
        let items = FileItem.sorted([FileItem(path: "/f10", name: "f10", isDirectory: false), FileItem(path: "/f2", name: "f2", isDirectory: false),
                                     FileItem(path: "/z", name: "z", isDirectory: true)])
        XCTAssertEqual(items.map(\.name), ["z", "f2", "f10"])
    }

    func testDeepSearchOnLocalBackend() async throws {
        _ = try write("a/b/deep-report.txt")
        _ = try write("top-report.md")
        _ = try write("other.txt")
        let found = try await LocalFilesBackend().search("report", in: temp.path)
        XCTAssertEqual(Set(found.map(\.name)), ["deep-report.txt", "top-report.md"])
    }

    func testViewModesAndKeys() {
        XCTAssertEqual(FilesViewMode(number: 1), .columns)
        XCTAssertEqual(FilesViewMode(number: 3), .grid)
        XCTAssertNil(FilesViewMode(number: 4))
        func cmd(_ k: FilesKey.Key, _ m: FilesKey.Modifiers = []) -> FilesCommand? { FilesKey(key: k, modifiers: m).command }
        XCTAssertEqual(cmd(.char("2"), .command), .view(.list))
        XCTAssertEqual(cmd(.char("3"), .control), .view(.grid))
        XCTAssertEqual(cmd(.char("\\"), [.control, .option]), .split)
        XCTAssertNil(cmd(.char("n"), [.control, .option]))
        XCTAssertEqual(cmd(.char("N"), [.command, .shift]), .newFolder)
        XCTAssertEqual(cmd(.char("l"), .command), .pathBar)
        XCTAssertEqual(cmd(.char("l"), .control), .pathBar)
        XCTAssertEqual(cmd(.char("/")), .search)
        XCTAssertEqual(cmd(.char("?"), .shift), .shortcuts)
        XCTAssertEqual(cmd(.char("c"), .command), .copy)
        XCTAssertEqual(cmd(.char("x"), .command), .cut)
        XCTAssertEqual(cmd(.char("v"), .command), .paste)
        XCTAssertEqual(cmd(.char("p"), .command), .pin)
        XCTAssertEqual(cmd(.f2), .rename)
        XCTAssertEqual(cmd(.delete), .trash)
        XCTAssertEqual(cmd(.backspace), .goUp)
        XCTAssertEqual(cmd(.left, .option), .back)
        XCTAssertEqual(cmd(.right, .option), .forward)
        XCTAssertEqual(cmd(.enter), .open)
        XCTAssertEqual(cmd(.enter, .option), .openMenu)
        XCTAssertEqual(cmd(.space), .preview)
        XCTAssertEqual(cmd(.tab), .nextFocus)
        XCTAssertNil(cmd(.char("q")))
        XCTAssertEqual(FileSelection.step(nil, count: 3, by: 1), 0)
        XCTAssertEqual(FileSelection.step(2, count: 3, by: 1), 2)
        XCTAssertEqual(FileSelection.step(1, count: 3, by: -3), 0)
        XCTAssertNil(FileSelection.step(0, count: 0, by: 1))
    }

    // MARK: Pins and recents

    func testPinsAndRecentsPersist() {
        let defaults = UserDefaults(suiteName: "files-tests-" + UUID().uuidString)!
        let a = FileLocation(root: "/docs", path: "/docs/a"), host = FileLocation(host: "box", root: "/", path: "/srv")
        var pins = PinnedFolders.toggle(a, in: [])
        pins = PinnedFolders.toggle(host, in: pins)
        PinnedFolders.save(pins, defaults)
        XCTAssertEqual(PinnedFolders.load(defaults), [a, host])
        XCTAssertEqual(PinnedFolders.toggle(a, in: pins), [host], "pinning again unpins")
        FileRecents.record("/docs/1", defaults); FileRecents.record("/docs/2", defaults); FileRecents.record("/docs/1", defaults)
        XCTAssertEqual(FileRecents.load(defaults), ["/docs/1", "/docs/2"])
        var list: [String] = []
        for i in 0..<60 { list = FileRecents.add("/\(i)", to: list) }
        XCTAssertEqual(list.count, FileRecents.limit)
    }

    // MARK: Trash

    func testTrashAndRestore() throws {
        let trash = FileTrash(documents: temp)
        let file = try write("work/plan.md", "plan")
        let entry = try trash.trash(file.path, now: Date(timeIntervalSince1970: 10))
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        XCTAssertEqual(trash.entries().map(\.name), ["plan.md"])
        XCTAssertTrue(trash.holds(trash.path(of: entry)))
        // A second item with the same name keeps both.
        let again = try write("work/plan.md", "plan 2")
        try trash.trash(again.path, now: Date(timeIntervalSince1970: 20))
        XCTAssertEqual(trash.entries().map(\.name), ["plan (2).md", "plan.md"], "newest first")
        // Restore recreates the folder that was removed meanwhile.
        try FileManager.default.removeItem(at: temp.appendingPathComponent("work"))
        let back = try trash.restore("plan.md")
        XCTAssertEqual(back, FilePath.normalized(file.path))
        XCTAssertEqual(try String(contentsOfFile: back, encoding: .utf8), "plan")
        // Restoring onto a taken name never overwrites.
        let second = try trash.restore("plan (2).md")
        XCTAssertEqual(FilePath.name(second), "plan (2).md")
        XCTAssertEqual(try String(contentsOfFile: back, encoding: .utf8), "plan")
        XCTAssertTrue(trash.entries().isEmpty)
        try trash.trash(try write("gone.txt").path)
        try trash.empty()
        XCTAssertTrue(trash.entries().isEmpty)
    }

    // MARK: Backend operations

    func testLocalBackendCreateRenameDuplicateNeverOverwrite() async throws {
        let backend = LocalFilesBackend()
        let made = try await backend.createFolder(in: temp.path)
        XCTAssertEqual(FilePath.name(made), "New Folder")
        let second = try await backend.createFolder(in: temp.path)
        XCTAssertEqual(FilePath.name(second), "New Folder (2)")
        let renamed = try await backend.rename(made, to: "Projects")
        XCTAssertEqual(FilePath.name(renamed), "Projects")
        do { _ = try await backend.rename(second, to: "Projects"); XCTFail("rename onto a taken name") } catch let error as FilesError {
            XCTAssertEqual(error, .exists("Projects"))
        }
        do { _ = try await backend.rename(second, to: "a/b"); XCTFail("invalid name") } catch let error as FilesError {
            XCTAssertEqual(error, .invalidName("a/b"))
        }
        let file = try write("Projects/a.txt", "one")
        let copy = try await backend.duplicate(file.path)
        XCTAssertEqual(FilePath.name(copy), "a (2).txt")
        XCTAssertEqual(try String(contentsOfFile: file.path, encoding: .utf8), "one")
    }

    func testPasteUniqueNamesAndIntoItself() async throws {
        let backend = LocalFilesBackend()
        let src = try write("src/a.txt", "a")
        _ = try write("dst/a.txt", "old")
        let dst = temp.appendingPathComponent("dst").path
        let item = FileItem(path: src.path, name: "a.txt", isDirectory: false)
        let made = try await FilesTransfer.paste([item], from: backend, to: backend, into: dst, move: false)
        XCTAssertEqual(made.map(FilePath.name), ["a (2).txt"])
        XCTAssertEqual(try String(contentsOfFile: dst + "/a.txt", encoding: .utf8), "old", "never overwrites")
        let folder = FileItem(path: temp.appendingPathComponent("src").path, name: "src", isDirectory: true)
        do { _ = try await FilesTransfer.paste([folder], from: backend, to: backend, into: folder.path, move: true); XCTFail() } catch let error as FilesError {
            XCTAssertEqual(error, .intoItself("src"))
        }
        // Cut and pasted back into its own folder does nothing.
        let same = try await FilesTransfer.paste([item], from: backend, to: backend, into: FilePath.parent(src.path), move: true)
        XCTAssertEqual(same, [FilePath.normalized(src.path)])
        XCTAssertTrue(FileManager.default.fileExists(atPath: src.path))
        let moved = try await FilesTransfer.paste([item], from: backend, to: backend, into: dst, move: true)
        XCTAssertEqual(moved.map(FilePath.name), ["a (3).txt"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: src.path))
    }

    // MARK: ZIP

    /// A stored (uncompressed) zip with the given entries, built by hand.
    private func zip(_ files: [(String, String)]) -> Data {
        var out = Data(), central = Data()
        func le16(_ v: Int) -> Data { Data([UInt8(v & 0xff), UInt8(v >> 8 & 0xff)]) }
        func le32(_ v: Int) -> Data { Data([UInt8(v & 0xff), UInt8(v >> 8 & 0xff), UInt8(v >> 16 & 0xff), UInt8(v >> 24 & 0xff)]) }
        for (name, body) in files {
            let offset = out.count, n = Data(name.utf8), b = Data(body.utf8)
            for part in [le32(0x04034b50), le16(20), le16(0), le16(0), le32(0), le32(0), le32(b.count), le32(b.count), le16(n.count), le16(0), n, b] {
                out.append(part)
            }
            for part in [le32(0x02014b50), le16(20), le16(20), le16(0), le16(0), le32(0), le32(0), le32(b.count), le32(b.count),
                         le16(n.count), le16(0), le16(0), le16(0), le16(0), le32(0), le32(offset), n] {
                central.append(part)
            }
        }
        let start = out.count
        out += central
        for part in [le32(0x06054b50), le16(0), le16(0), le16(files.count), le16(files.count), le32(central.count), le32(start), le16(0)] {
            out.append(part)
        }
        return out
    }

    func testZipListing() throws {
        let entries = try ZipListing.entries(zip([("docs/", ""), ("docs/readme.md", "hello"), ("a.txt", "abc")]))
        XCTAssertEqual(entries.map(\.name), ["docs/", "docs/readme.md", "a.txt"])
        XCTAssertEqual(entries.map(\.size), [0, 5, 3])
        XCTAssertTrue(entries[0].isDirectory)
        XCTAssertThrowsError(try ZipListing.entries(Data("not a zip at all, plain text here".utf8))) { XCTAssertEqual($0 as? ZipListing.Failure, .notZip) }
        var cut = zip([("a.txt", "abc")])
        let eocd = cut.suffix(22)
        cut = Data(cut.prefix(10)) + Data(eocd)
        XCTAssertThrowsError(try ZipListing.entries(cut)) { XCTAssertEqual($0 as? ZipListing.Failure, .truncated) }
    }

    func testPreviewKinds() {
        XCTAssertEqual(FilePreviewKind.of("a.PNG"), .image)
        XCTAssertEqual(FilePreviewKind.of("a.pdf"), .pdf)
        XCTAssertEqual(FilePreviewKind.of("a.mov"), .media)
        XCTAssertEqual(FilePreviewKind.of("a.zip"), .archive)
        XCTAssertEqual(FilePreviewKind.of("a.md"), .text)
        XCTAssertEqual(FilePreviewKind.of("a.bin"), .other)
        XCTAssertTrue(FilePreviewKind.opensInNotes("plan.md"))
        XCTAssertFalse(FilePreviewKind.opensInNotes("plan.json"))
    }

    func testUniversalSidebarBuildsThisIPadAndDevicesSectionsWithLiveBadges() {
        let linuxBox = Host(name: "dev-box", hostname: "192.168.1.42", username: "dev")
        let localLinux = Host(name: "Local Linux", hostname: "127.0.0.1", username: "root", port: 2222)
        let items = UniversalFilesSidebar.build(
            documentsPath: "/var/mobile/Documents",
            notesPath: "/var/mobile/Documents/Notes",
            sharedPath: "/var/mobile/Documents/Shared",
            mountedFolders: [("Projects", "/mnt/Projects")],
            pins: [FileLocation(host: linuxBox.id, root: "/", path: "/home/dev/code")],
            hosts: [linuxBox, localLinux],
            connectedHostIDs: [linuxBox.id],
            connectingHostIDs: []
        )

        let thisIPadTitles = items.filter { $0.section == .thisIPad }.map(\.title)
        XCTAssertTrue(thisIPadTitles.contains("Documents"))
        XCTAssertTrue(thisIPadTitles.contains("Notes"))
        XCTAssertTrue(thisIPadTitles.contains("Photos"))
        XCTAssertTrue(thisIPadTitles.contains("Projects"))
        XCTAssertTrue(thisIPadTitles.contains("Add Folder"))

        let pinned = items.filter { $0.section == .pinned }
        XCTAssertEqual(pinned.count, 1)
        XCTAssertEqual(pinned[0].title, "code · dev-box")

        let devices = items.filter { $0.section == .devices }
        XCTAssertEqual(devices.count, 2)
        XCTAssertEqual(devices[0].title, "dev-box")
        XCTAssertEqual(devices[0].badge, "LIVE")
        XCTAssertTrue(devices[0].isConnected)
        XCTAssertFalse(devices[0].isLocalLinux)

        XCTAssertEqual(devices[1].title, "Local Linux")
        XCTAssertEqual(devices[1].badge, "LOCAL")
        XCTAssertFalse(devices[1].isConnected)
        XCTAssertTrue(devices[1].isLocalLinux)
        XCTAssertEqual(devices[1].subtitle, "127.0.0.1:2222")

        // Empty hosts leaves Devices empty and exposes the /setup hint.
        let noDevices = UniversalFilesSidebar.build(
            documentsPath: "/var/mobile/Documents",
            notesPath: "/var/mobile/Documents/Notes",
            sharedPath: "/var/mobile/Documents/Shared",
            mountedFolders: [],
            pins: [],
            hosts: []
        )
        XCTAssertTrue(noDevices.filter { $0.section == .devices }.isEmpty)
        XCTAssertTrue(UniversalFilesSidebar.devicesEmptyHint.contains("/setup"))
    }

    func testUniversalCrossDeviceTransferPlanner() {
        // Local download prefers open local split-pane folder, falls back to Documents otherwise.
        XCTAssertEqual(
            UniversalFilesTransferPlan.localDownloadDirectory(
                documentsPath: "/docs",
                otherPaneLocation: FileLocation(root: "/docs", path: "/docs/Work")
            ),
            "/docs/Work"
        )
        XCTAssertEqual(
            UniversalFilesTransferPlan.localDownloadDirectory(
                documentsPath: "/docs",
                otherPaneLocation: FileLocation(host: "dev@host", root: "/", path: "/home/dev")
            ),
            "/docs"
        )
        XCTAssertEqual(
            UniversalFilesTransferPlan.localDownloadDirectory(
                documentsPath: "/docs",
                otherPaneLocation: PhotosVirtualPath.defaultLocation()
            ),
            "/docs"
        )

        // Remote upload prefers open split-pane on that host, otherwise ~/Downloads.
        let sameHost = UniversalFilesTransferPlan.remoteUploadDirectory(
            hostID: "dev@host",
            otherPaneLocation: FileLocation(host: "dev@host", root: "/", path: "/home/dev/projects"),
            remoteHome: "/home/dev"
        )
        XCTAssertEqual(sameHost.directory, "/home/dev/projects")
        XCTAssertFalse(sameHost.createIfMissing)

        let defaultDownloads = UniversalFilesTransferPlan.remoteUploadDirectory(
            hostID: "dev@host",
            otherPaneLocation: nil,
            remoteHome: "/home/dev"
        )
        XCTAssertEqual(defaultDownloads.directory, "/home/dev/Downloads")
        XCTAssertTrue(defaultDownloads.createIfMissing)
    }
}
