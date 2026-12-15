import Foundation
import SwiftUI
import UIKit
import QuickLookThumbnailing
import ImageIO

/// One pane of the Files tile: where it is, what it lists, what is selected and how it shows it.
struct FilesPaneState {
    var nav: FileNavigator
    var mode: FilesViewMode
    var items: [FileItem] = []
    /// Folder listings already read (Miller columns and open tree folders); a folder is read once when it is shown.
    var listing: [String: [FileItem]] = [:]
    var tree = FileTree()
    var selection: String?
    /// Multi-file selection paths (always includes `selection` when non-nil during normal interaction).
    var selectedPaths: Set<String> = []
    /// `/` search results under the current folder, nil when not searching.
    var results: [FileItem]?
    var loading = false
    var error: String?
    /// The place `items` were read from: rows of the folder just left are never shown (or acted on) under a new one.
    var shown: FilePlace?

    init(_ place: FilePlace, mode: FilesViewMode) { nav = FileNavigator(place); self.mode = mode }

    var location: FileLocation? { nav.current.location }
    /// The rows the selection moves over, in order.
    var rows: [FileItem] {
        if let results { return results }
        return mode == .list ? tree.rows(items, children: listing).map(\.item) : items
    }
    var selected: FileItem? { selection.flatMap { s in rows.first { $0.path == s } } }

    func isSelected(_ path: String) -> Bool {
        selection == path || selectedPaths.contains(path)
    }

    var selectedItems: [FileItem] {
        var set = selectedPaths
        if let selection { set.insert(selection) }
        guard !set.isEmpty else { return [] }
        return rows.filter { set.contains($0.path) }
    }
}

/// The right-click / long-press / Alt+Enter actions.
enum FileAction: String, CaseIterable, Identifiable {
    case open, openInWindow, openInNotes, openInTerminal, downloadToIPad, sendToDevice, rename, duplicate, pin, share, delete, restore
    var id: String { rawValue }
}

/// What Space shows.
enum FilePreviewContent {
    case loading, image(UIImage), pdf(URL), media(URL), text(String), archive([ZipListing.Entry]), info(String)
}

struct FilePreviewState: Identifiable {
    let item: FileItem
    var content: FilePreviewContent = .loading
    var temporary: URL?
    var id: String { item.path }
}

struct MountedFolder: Identifiable, Equatable { let name: String; let path: String; var id: String { path } }

/// The unified Universal File Explorer sidebar: This iPad, Pinned, and Devices (paired SSH / Local Linux over SFTP).
struct FilesSidebarEntry: Identifiable, Equatable {
    enum Target: Equatable { case place(FilePlace), host(String), addFolder }
    let section: String
    let title: String
    let glyph: String
    let target: Target
    let badge: String?
    let isConnected: Bool
    let isLocalLinux: Bool
    init(
        section: String,
        title: String,
        glyph: String,
        target: Target,
        badge: String? = nil,
        isConnected: Bool = false,
        isLocalLinux: Bool = false
    ) {
        self.section = section
        self.title = title
        self.glyph = glyph
        self.target = target
        self.badge = badge
        self.isConnected = isConnected
        self.isLocalLinux = isLocalLinux
    }
    var id: String { section + "/" + title + "/" + String(describing: target) }
}

/// State for an open Omarchy context menu on a sidebar entry (Pinned folder or Trash).
struct FilesSidebarContextMenu: Equatable {
    let entry: FilesSidebarEntry
    let windowPoint: CGPoint
}

@MainActor final class FilesController: ObservableObject {
    /// Each Files tile's controller while its view lives, by tile id (read by the control API).
    static let live = NSMapTable<NSUUID, FilesController>.strongToWeakObjects()
    /// Where a Files tile opened by the control API starts, taken once when its view appears.
    static var startPaths: [UUID: String] = [:]

    enum Focus: Equatable { case sidebar, pane(Int) }
    enum Field: Equatable { case path, search, rename(String) }

    /// Pure Omarchy anchored Share popover controller (Option A — zero Apple sheets).
    let shareController = OmarchyShareController()

    @Published var panes: [FilesPaneState]
    @Published var active = 0
    @Published var focus: Focus = .pane(0)
    @Published var sidebarIndex = 0
    @Published var field: Field?
    @Published var fieldText = ""
    /// Bumped to put the keyboard in the open field.
    @Published var fieldFocus = 0
    @Published var menu: FileItem?
    @Published var menuPane = 0
    @Published var menuWindowPoint: CGPoint?
    @Published var menuIndex = 0
    @Published var sidebarMenu: FilesSidebarContextMenu?
    @Published var preview: FilePreviewState?
    @Published var shortcuts = false
    @Published var confirmMessage: String?
    private var confirmAction: (() -> Void)?
    @Published var status = ""
    @Published var clipboard = FilesClipboard()
    @Published var pins: [FileLocation]
    @Published var showHidden = false
    @Published var mounted: [MountedFolder] = []
    @Published var connectingHosts: Set<String> = []
    @Published var hosts: [Host] = []
    /// Bumped when the key catcher should take the keyboard back (a field or overlay closed).
    @Published var keyToken = 0
    var gridColumns = 4

    let documents: URL
    let defaults: UserDefaults
    let local = LocalFilesBackend()
    var trash: FileTrash
    private var remotes: [String: SFTPFilesBackend] = [:]
    let photos = PhotosFilesBackend()
    weak var wm: WindowManager?
    private var searchTask: Task<Void, Never>?
    private let thumbs = NSCache<NSString, UIImage>()

    init(documents: URL? = nil, defaults: UserDefaults = .standard) {
        let documents = documents ?? FileServerController.documents
        self.documents = documents
        self.defaults = defaults
        trash = FileTrash(documents: documents)
        pins = PinnedFolders.load(defaults)
        panes = [FilesPaneState(.folder(FileLocation(root: documents.path)), mode: .columns)]
    }

    // MARK: Wiring

    func attach(_ wm: WindowManager) {
        guard self.wm == nil else { return }
        self.wm = wm
        hosts = wm.config.hosts ?? []
        refreshMounted()
        reload(0)
    }

    func detach() {
        searchTask?.cancel()
        closePreview()
        for remote in remotes.values { remote.close() }
        remotes.removeAll()
    }

    func refreshMounted() {
        guard let wm else { return }
        mounted = wm.fileServer.roots().dropFirst().map { MountedFolder(name: $0.name, path: FilePath.normalized($0.url.path)) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    var documentsLocation: FileLocation { FileLocation(root: documents.path) }
    var sharedPath: String { documents.appendingPathComponent("Shared").path }
    var notesPath: String { NotesStore.directory(in: documents).path }

    private func connectedHostIDs() -> Set<String> {
        var ids = Set<String>()
        for (id, backend) in remotes where backend.isConnected {
            ids.insert(id)
        }
        if let wm {
            for space in [wm.remote, wm.displays?.peer(of: wm)?.remote].compactMap({ $0 }) {
                for session in space.sessions.values where session.connected {
                    if let id = session.host?.id { ids.insert(id) }
                }
            }
        }
        return ids
    }

    var sidebar: [FilesSidebarEntry] {
        let modelItems = UniversalFilesSidebar.build(
            documentsPath: documents.path,
            notesPath: notesPath,
            sharedPath: sharedPath,
            mountedFolders: mounted.map { ($0.name, $0.path) },
            pins: pins,
            hosts: hosts,
            connectedHostIDs: connectedHostIDs(),
            connectingHostIDs: connectingHosts
        )
        return modelItems.map { item in
            let glyph: String
            let target: FilesSidebarEntry.Target
            switch item.target {
            case .place(let place):
                target = .place(place)
                switch item.section {
                case .pinned:
                    glyph = BarGlyph.g(0xF0403)
                case .thisIPad:
                    switch item.title {
                    case "Documents": glyph = BarGlyph.g(0xF0770)
                    case "Notes":     glyph = BarGlyph.g(0xF082E)
                    case "Photos":    glyph = BarGlyph.g(0xF02E9)
                    case "Recents":   glyph = BarGlyph.g(0xF02DA)
                    case "Trash":     glyph = BarGlyph.g(0xF0A7A)
                    default:          glyph = BarGlyph.g(0xF024B)
                    }
                case .devices:
                    glyph = BarGlyph.server
                }
            case .addFolder:
                target = .addFolder
                glyph = BarGlyph.g(0xF0415)
            case .host(let id):
                target = .host(id)
                glyph = item.isLocalLinux ? BarGlyph.g(0xF018D) : BarGlyph.server
            }
            return FilesSidebarEntry(
                section: item.section.rawValue,
                title: item.title,
                glyph: glyph,
                target: target,
                badge: item.badge,
                isConnected: item.isConnected,
                isLocalLinux: item.isLocalLinux
            )
        }
    }

    func backend(_ location: FileLocation?) -> FilesBackend {
        if PhotosVirtualPath.isPhotos(location) { return photos }
        guard let id = location?.host, let wm, let host = hosts.first(where: { $0.id == id }) else { return local }
        if let made = remotes[id] { return made }
        let made = SFTPFilesBackend(host: host, wm: wm)
        remotes[id] = made
        return made
    }

    func hostName(_ location: FileLocation?) -> String? {
        if PhotosVirtualPath.isPhotos(location) { return PhotosVirtualPath.displayName }
        return location?.host.flatMap { id in hosts.first { $0.id == id }?.name }
    }

    /// A path as people read it: "~/…" under Documents, "host:/…" on a machine.
    func friendlyPath(_ path: String, host: String? = nil) -> String {
        let name: String?
        if host == PhotosVirtualPath.hostID {
            name = PhotosVirtualPath.displayName
        } else {
            name = host.flatMap { id in hosts.first { $0.id == id }?.name }
        }
        return FilesPathText.friendly(path, documents: documents.path, hostName: name)
    }

    /// The path bar and split-pane header text for a place.
    func placeLabel(_ place: FilePlace) -> String {
        switch place {
        case .recents: return "Recents"
        case .trash: return "Trash"
        case .folder(let loc): return friendlyPath(loc.path, host: loc.host)
        }
    }

    static func itemCount(_ n: Int) -> String { FilesPathText.itemCount(n) }

    /// The folders the Columns view shows besides the current one: its ancestors and the selected folder.
    func columnPaths(_ i: Int) -> Set<String> {
        guard panes.indices.contains(i), panes[i].mode == .columns, let loc = panes[i].location else { return [] }
        var paths = Set(FilePath.chain(root: loc.root, to: loc.path))
        if let s = panes[i].selected, s.isDirectory { paths.insert(s.path) }
        paths.remove(loc.path)
        return paths
    }

    // MARK: Loading

    func reload(_ i: Int, select: String? = nil) {
        guard panes.indices.contains(i) else { return }
        let place = panes[i].nav.current
        panes[i].loading = true
        panes[i].error = nil
        if panes[i].shown != place {
            panes[i].items = place.location.flatMap { panes[i].listing[$0.path] } ?? []
            panes[i].shown = place
        }
        if place.location?.path == sharedPath, place.location?.host == nil {
            try? FileManager.default.createDirectory(atPath: sharedPath, withIntermediateDirectories: true)
        }
        Task {
            var items: [FileItem] = []
            var failure: String?
            switch place {
            case .folder(let loc):
                do { items = try await backend(loc).list(loc.path, hidden: showHidden) } catch { failure = Self.message(error) }
            case .recents:
                items = FileRecents.load(defaults).compactMap { localItem($0) }
            case .trash:
                items = trash.entries().compactMap { localItem(trash.path(of: $0)) }
            }
            guard panes.indices.contains(i), panes[i].nav.current == place else { return }
            panes[i].items = items
            panes[i].error = failure
            panes[i].loading = false
            if let loc = place.location { panes[i].listing[loc.path] = items }
            // Open tree folders and columns read again with the folder, so nothing shown is stale. A column on screen
            // keeps its rows while it reads again: its view does not ask a second time for a path it already showed.
            let shown = columnPaths(i)
            for path in panes[i].listing.keys where path != place.location?.path {
                if shown.contains(path) { refreshListing(i, path) } else { panes[i].listing[path] = nil }
            }
            for path in shown where panes[i].listing[path] == nil { ensureListing(i, path) }
            if panes[i].mode == .list { for path in panes[i].tree.expanded { ensureListing(i, path) } }
            if let select { panes[i].selection = select }
            if let s = panes[i].selection, !panes[i].rows.contains(where: { $0.path == s }) { panes[i].selection = nil }
            if panes[i].selection == nil, focus == .pane(i) { panes[i].selection = panes[i].rows.first?.path }
        }
    }

    func localItem(_ path: String) -> FileItem? {
        guard let a = try? FileManager.default.attributesOfItem(atPath: path) else { return nil }
        let dir = (a[.type] as? FileAttributeType) == .typeDirectory
        return FileItem(path: path, name: FilePath.name(path), isDirectory: dir,
                        size: dir ? nil : (a[.size] as? NSNumber)?.int64Value, modified: a[.modificationDate] as? Date)
    }

    /// Reads a folder for a column or an open tree row, once.
    func ensureListing(_ i: Int, _ path: String) {
        guard panes.indices.contains(i), panes[i].listing[path] == nil, let loc = panes[i].location else { return }
        panes[i].listing[path] = []
        Task {
            let items = (try? await backend(loc).list(path, hidden: showHidden)) ?? []
            guard panes.indices.contains(i), panes[i].location?.host == loc.host else { return }
            panes[i].listing[path] = items
        }
    }

    /// Reads a folder again in place (the old rows stay until the new ones arrive).
    func refreshListing(_ i: Int, _ path: String) {
        guard panes.indices.contains(i), let loc = panes[i].location else { return }
        Task {
            guard let items = try? await backend(loc).list(path, hidden: showHidden) else { return }
            guard panes.indices.contains(i), panes[i].location?.host == loc.host else { return }
            panes[i].listing[path] = items
        }
    }

    func reloadAll() { for i in panes.indices { reload(i) } }

    static func message(_ error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }

    // MARK: Navigation

    func go(_ i: Int, _ place: FilePlace, select: String? = nil) {
        guard panes.indices.contains(i) else { return }
        if panes[i].location?.host != place.location?.host { panes[i].listing.removeAll(); panes[i].tree = FileTree() }
        cancelSearch(i)
        panes[i].nav.go(place)
        panes[i].selection = select
        panes[i].selectedPaths = select.map { [$0] } ?? []
        if panes[i].location.map({ !$0.isRemote }) == true || place.location == nil { panes[i].tree = FileTree() }
        reload(i, select: select)
    }

    func back(_ i: Int) { cancelSearch(i); if panes[i].nav.goBack() { panes[i].selection = nil; reload(i) } }
    func forward(_ i: Int) { cancelSearch(i); if panes[i].nav.goForward() { panes[i].selection = nil; reload(i) } }
    func up(_ i: Int) {
        let from = panes[i].location?.path
        cancelSearch(i)
        if panes[i].nav.goUp() { panes[i].selection = from; reload(i, select: from) }
    }

    func choose(_ entry: FilesSidebarEntry) {
        let i = active
        switch entry.target {
        case .place(let place):
            if PhotosVirtualPath.isPhotos(place.location), panes.indices.contains(i) { panes[i].mode = .grid }
            go(i, place)
        case .addFolder:
            FolderPicker.present { [weak self] url in
                Task { @MainActor in
                    guard let self, let wm = self.wm else { return }
                    wm.fileServer.addFolder(url)
                    self.refreshMounted()
                    self.go(self.active, .folder(FileLocation(root: url.path)))
                }
            }
        case .host(let id):
            guard let remote = backend(FileLocation(host: id, root: "/")) as? SFTPFilesBackend else { return }
            connectingHosts.insert(id)
            status = "Connecting to \(remote.host.name)…"
            Task {
                defer { connectingHosts.remove(id) }
                do {
                    let home = try await remote.connect()
                    status = ""
                    go(i, .folder(FileLocation(host: id, root: "/", path: home)))
                } catch { status = "\(remote.host.name): \(Self.message(error))" }
            }
        }
        focus = .pane(i)
    }

    func submitPath() {
        guard let loc = panes[active].location else { closeField(); return }
        let i = active
        let target = FilePath.resolve(fieldText, from: loc.path, root: loc.root)
        closeField()
        // Local iPad panes stay inside their root (Documents or a mounted folder): never walk out into the app container or `/`.
        if !loc.isRemote, !FilePath.contains(loc.root, target) {
            status = "Path must stay inside “\(FilePath.name(loc.root))”"
            return
        }
        Task {
            let b = backend(loc)
            if target != loc.root,
               let item = try? await b.list(FilePath.parent(target), hidden: true).first(where: { $0.path == target }),
               !item.isDirectory {
                let parent = FilePath.parent(target)
                let nextRoot = FilePath.contains(loc.root, parent) ? loc.root : "/"
                go(i, .folder(FileLocation(host: loc.host, root: nextRoot, path: parent)), select: target)
            } else if await b.exists(target) {
                let nextRoot = FilePath.contains(loc.root, target) ? loc.root : "/"
                go(i, .folder(FileLocation(host: loc.host, root: nextRoot, path: target)))
            } else { status = "No folder “\(target)”" }
        }
    }

    // MARK: Search

    func startSearch() { field = .search; fieldText = ""; fieldFocus += 1 }

    func searchChanged() {
        let i = active
        searchTask?.cancel()
        let query = fieldText
        guard let loc = panes[i].location, !query.trimmingCharacters(in: .whitespaces).isEmpty else { panes[i].results = nil; return }
        searchTask = Task {
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            let found = (try? await backend(loc).search(query, in: loc.path, hidden: showHidden)) ?? []
            guard !Task.isCancelled, panes.indices.contains(i), panes[i].location == loc else { return }
            panes[i].results = found
            panes[i].selection = found.first?.path
        }
    }

    func cancelSearch(_ i: Int) {
        searchTask?.cancel()
        if panes.indices.contains(i) { panes[i].results = nil }
        if field == .search { field = nil }
    }

    func closeField() {
        field = nil
        keyToken += 1
    }

    // MARK: Selection and opening

    func select(_ i: Int, _ path: String?, toggle: Bool = false, range: Bool = false) {
        guard panes.indices.contains(i) else { return }
        active = i
        focus = .pane(i)
        guard let path else {
            panes[i].selection = nil
            panes[i].selectedPaths = []
            return
        }
        if toggle {
            var set = panes[i].selectedPaths
            if let existing = panes[i].selection { set.insert(existing) }
            if set.contains(path) {
                set.remove(path)
                panes[i].selectedPaths = set
                panes[i].selection = panes[i].rows.first(where: { set.contains($0.path) })?.path
            } else {
                set.insert(path)
                panes[i].selectedPaths = set
                panes[i].selection = path
            }
            return
        }
        if range, let anchorPath = panes[i].selection {
            let rows = panes[i].rows
            if let from = rows.firstIndex(where: { $0.path == anchorPath }),
               let to = rows.firstIndex(where: { $0.path == path }) {
                let lo = min(from, to), hi = max(from, to)
                panes[i].selectedPaths = Set(rows[lo...hi].map(\.path))
                panes[i].selection = path
                return
            }
        }
        panes[i].selection = path
        panes[i].selectedPaths = [path]
    }

    func selectAll() {
        let i = active
        guard panes.indices.contains(i) else { return }
        let rows = panes[i].rows
        panes[i].selectedPaths = Set(rows.map(\.path))
        if panes[i].selection == nil { panes[i].selection = rows.first?.path }
    }

    func extendSelection(_ delta: Int) {
        let i = active
        let rows = panes[i].rows
        let index = panes[i].selection.flatMap { s in rows.firstIndex { $0.path == s } }
        guard let next = FileSelection.step(index, count: rows.count, by: delta) else { return }
        var set = panes[i].selectedPaths
        if let current = panes[i].selection { set.insert(current) }
        set.insert(rows[next].path)
        panes[i].selectedPaths = set
        panes[i].selection = rows[next].path
    }

    func move(_ delta: Int) {
        let i = active
        let rows = panes[i].rows
        let index = panes[i].selection.flatMap { s in rows.firstIndex { $0.path == s } }
        if let next = FileSelection.step(index, count: rows.count, by: delta) {
            panes[i].selection = rows[next].path
            panes[i].selectedPaths = [rows[next].path]
        }
        if preview != nil, let item = panes[i].selected { showPreview(item) }
    }

    func moveLeft() {
        let i = active
        switch panes[i].mode {
        case .grid: move(-1)
        case .columns: if panes[i].results == nil { up(i) }
        case .list:
            guard let item = panes[i].selected else { return }
            if item.isDirectory, panes[i].tree.expanded.contains(item.path) { panes[i].tree.collapse(item.path) }
            else if panes[i].rows.contains(where: { $0.path == FilePath.parent(item.path) }) { panes[i].selection = FilePath.parent(item.path) }
        }
    }

    func moveRight() {
        let i = active
        switch panes[i].mode {
        case .grid: move(1)
        case .columns:
            if let item = panes[i].selected, item.isDirectory, let loc = panes[i].location {
                let first = panes[i].listing[item.path]?.first?.path
                go(i, .folder(loc.at(item.path)), select: first)
            }
        case .list:
            if let item = panes[i].selected, item.isDirectory { toggleTree(i, item.path, open: true) }
        }
    }

    func toggleTree(_ i: Int, _ path: String, open: Bool? = nil) {
        if open == true, panes[i].tree.expanded.contains(path) { return }
        panes[i].tree.toggle(path)
        if panes[i].tree.expanded.contains(path) { ensureListing(i, path) }
    }

    func open(_ item: FileItem, in i: Int) {
        active = i
        if item.isDirectory {
            let loc = panes[i].location ?? documentsLocation
            let root = FilePath.contains(loc.root, item.path) ? loc.root : FilePath.parent(item.path)
            go(i, .folder(FileLocation(host: loc.host, root: root, path: item.path)))
            return
        }
        if panes[i].location?.isRemote != true { FileRecents.record(item.path, defaults) }
        // A Game Vibes game (Documents/Games/vibes/<slug>/index.html) plays offline in a Browser tile, themed.
        if panes[i].location?.isRemote != true,
           let page = GameVibes.playableURL(URL(fileURLWithPath: item.path).absoluteString, documents: documents) {
            let slug = page.deletingLastPathComponent().lastPathComponent
            if wm?.openGame(slug) == nil { wm?.open(.web, page.absoluteString) }
            return
        }
        if FilePreviewKind.opensInNotes(item.name) { openInNotes(item, in: i) }
        else if ViewerMedia.opensInViewer(item.name) { openInWindow(item, in: i) }
        else { showPreview(item) }
    }

    /// Images, video, audio and PDFs in their own Viewer window. A file on a host is fetched first.
    func openInWindow(_ item: FileItem, in i: Int) {
        guard !item.isDirectory, ViewerMedia.opensInViewer(item.name) else { showPreview(item); return }
        let loc = panes[i].location
        if loc?.isRemote != true { wm?.openViewer(path: item.path); return }
        status = "Fetching “\(item.name)”…"
        Task {
            do {
                let exported = try await backend(loc).exportItem(item.path)
                wm?.openViewer(path: exported.url.path)
                status = ""
            } catch { status = Self.message(error) }
        }
    }

    /// Return on .md / .txt: Notes edits files in its own folder, so a note there opens as itself and any other text file
    /// is copied in as a new note (the original stays where it is).
    func openInNotes(_ item: FileItem, in i: Int) {
        let loc = panes[i].location
        if loc?.isRemote != true, FilePath.parent(item.path) == FilePath.normalized(notesPath),
           FileNaming.split(item.name).ext.lowercased() == "md" {
            wm?.open(.notes, FileNaming.split(item.name).stem)
            return
        }
        Task {
            do {
                let data = try await backend(loc).read(item.path, limit: 2 * 1024 * 1024)
                let doc = try NotesStore.createNew(in: documents, stem: FileNaming.split(item.name).stem,
                                                   initialContent: String(decoding: data, as: UTF8.self))
                wm?.open(.notes, doc.id)
                status = "Copied “\(item.name)” into Notes as \(doc.id).md"
            } catch { status = Self.message(error) }
        }
    }

    /// Opens a Terminal on the host, in this folder.
    func openInTerminal(_ item: FileItem, in i: Int) {
        guard let loc = panes[i].location, let id = loc.host, let wm else {
            status = "Terminals run on a host: open a folder under Machines first"
            return
        }
        let folder = item.isDirectory ? item.path : FilePath.parent(item.path)
        let command = "cd " + RemoteDisplayCommandBuilder.shellQuote(folder) + " && exec \"${SHELL:-/bin/sh}\" -l"
        let tile = Tile(kind: .terminal, address: id, tuiCommand: command, tuiAppID: "files-terminal", tuiTitle: FilePath.name(folder))
        wm.place(tile, overflow: true)
    }

    // MARK: Preview

    func togglePreview() {
        if preview != nil { closePreview(); return }
        if let item = panes[active].selected, !item.isDirectory { showPreview(item) }
    }

    func showPreview(_ item: FileItem) {
        guard !item.isDirectory else { return }
        let loc = panes[active].location
        closePreview(keepKeys: true)
        preview = FilePreviewState(item: item)
        Task {
            let b = backend(loc)
            var state = FilePreviewState(item: item)
            do {
                switch FilePreviewKind.of(item.name) {
                case .image:
                    let data = try await b.read(item.path, limit: 40 * 1024 * 1024)
                    state.content = UIImage(data: data).map { .image($0) } ?? .info("Can’t read this image")
                case .pdf, .media:
                    let exported = try await b.exportItem(item.path)
                    if exported.temporary { state.temporary = exported.url.deletingLastPathComponent() }
                    state.content = FilePreviewKind.of(item.name) == .pdf ? .pdf(exported.url) : .media(exported.url)
                case .text:
                    let data = try await b.read(item.path, limit: 512 * 1024)
                    state.content = .text(String(decoding: data, as: UTF8.self))
                case .archive:
                    let data = try await b.read(item.path, limit: 128 * 1024 * 1024)
                    state.content = .archive(try ZipListing.entries(data))
                case .other:
                    let data = try await b.read(item.path, limit: 64 * 1024)
                    let printable = !data.isEmpty && !data.contains(0)
                    state.content = printable ? .text(String(decoding: data, as: UTF8.self))
                        : .info("\(item.name)\n\(FileSizeText.text(item.size)) · \(FileSizeText.date(item.modified))")
                }
            } catch { state.content = .info(Self.message(error)) }
            guard preview?.item.path == item.path else {
                if let t = state.temporary { try? FileManager.default.removeItem(at: t) }
                return
            }
            preview = state
        }
    }

    func closePreview(keepKeys: Bool = false) {
        if let t = preview?.temporary { try? FileManager.default.removeItem(at: t) }
        preview = nil
        if !keepKeys { keyToken += 1 }
    }

    // MARK: Thumbnails (Grid only, for cells on screen, local files only)

    func thumbnail(_ path: String, photos isPhotos: Bool = false) async -> UIImage? {
        let key = (isPhotos ? "photos:" : "") + path
        if let hit = thumbs.object(forKey: key as NSString) { return hit }
        if isPhotos {
            let image = await photos.thumbnail(for: path)
            if let image { thumbs.setObject(image, forKey: key as NSString) }
            return image
        }
        let url = URL(fileURLWithPath: path)
        let request = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: 72, height: 72), scale: 2,
                                                   representationTypes: .thumbnail)
        var image = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request).uiImage
        if image == nil, let source = CGImageSourceCreateWithURL(url as CFURL, nil) {
            let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 144,
                                            kCGImageSourceCreateThumbnailWithTransform: true]
            image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary).map { UIImage(cgImage: $0) }
        }
        if let image { thumbs.setObject(image, forKey: key as NSString) }
        return image
    }

    // MARK: Actions

    func actions(for item: FileItem, in i: Int) -> [FileAction] {
        // A closed split pane's rows can be drawn once more before they go: no pane, no actions.
        guard panes.indices.contains(i) else { return [] }
        let place = panes[i].nav.current
        if place == .trash { return [.restore, .share, .delete] }
        if PhotosVirtualPath.isPhotos(panes[i].location) {
            var out: [FileAction] = [!item.isDirectory && ViewerMedia.opensInViewer(item.name) ? .openInWindow : .open]
            if !item.isDirectory, !hosts.isEmpty { out.append(.sendToDevice) }
            if item.isDirectory { out.append(.pin) }
            if !item.isDirectory { out.append(.share) }
            return out
        }
        // Return on an image, video, audio file or PDF opens it in a Viewer window: the menu names it so.
        var out: [FileAction] = [!item.isDirectory && ViewerMedia.opensInViewer(item.name) ? .openInWindow : .open]
        if !item.isDirectory, FilePreviewKind.of(item.name) == .text || FilePreviewKind.opensInNotes(item.name) { out.append(.openInNotes) }
        let isRemoteSFTP = panes[i].location?.isRemote == true && !PhotosVirtualPath.isPhotos(panes[i].location)
        if isRemoteSFTP {
            out.append(.openInTerminal)
            out.append(.downloadToIPad)
        } else if !hosts.isEmpty, place != .recents, panes[i].location != nil {
            out.append(.sendToDevice)
        }
        if place != .recents { out += [.rename, .duplicate] }
        if item.isDirectory, place != .recents { out.append(.pin) }
        out += [.share, .delete]
        return out
    }

    func title(_ action: FileAction, for item: FileItem, in i: Int) -> String {
        switch action {
        case .open: return item.isDirectory || FilePreviewKind.opensInNotes(item.name) ? "Open" : "Preview"
        case .openInWindow: return "Open in Window"
        case .openInNotes: return "Open in Notes"
        case .openInTerminal: return "Open in Terminal"
        case .downloadToIPad: return "Download to iPad"
        case .sendToDevice:
            if let host = preferredUploadHost(from: i) { return "Send to \(host.name)" }
            return "Send to Device"
        case .rename: return "Rename"
        case .duplicate: return "Duplicate"
        case .pin: return pins.contains(pinTarget(item, in: i) ?? documentsLocation) ? "Unpin" : "Pin"
        case .share: return "Share"
        case .delete:
            if panes[i].nav.current == .trash || panes[i].location?.isRemote == true { return "Delete for Good" }
            return "Move to Trash"
        case .restore: return "Restore"
        }
    }

    func menuItems(for item: FileItem, in i: Int) -> [FileItem] {
        guard panes.indices.contains(i) else { return [item] }
        if panes[i].isSelected(item.path) {
            let multi = panes[i].selectedItems
            if multi.count > 1 { return multi }
        }
        return [item]
    }

    func perform(_ action: FileAction, on item: FileItem, in i: Int, sourcePoint: CGPoint? = nil) {
        guard panes.indices.contains(i) else { return }
        let anchor = sourcePoint ?? menuWindowPoint
        let targets = menuItems(for: item, in: i)
        menu = nil
        menuWindowPoint = nil
        sidebarMenu = nil
        keyToken += 1
        active = i
        if targets.count == 1, panes[i].rows.contains(where: { $0.path == item.path }) {
            panes[i].selection = item.path
            panes[i].selectedPaths = [item.path]
        }
        switch action {
        case .open: open(item, in: i)
        case .openInWindow: openInWindow(item, in: i)
        case .openInNotes: openInNotes(item, in: i)
        case .openInTerminal: openInTerminal(item, in: i)
        case .downloadToIPad: downloadToIPad(item, from: i)
        case .sendToDevice:
            if let host = preferredUploadHost(from: i) {
                sendToDevice(item, from: i, hostID: host.id)
            }
        case .rename: startRename(item)
        case .duplicate: duplicate(item, in: i)
        case .pin: togglePin(item, in: i)
        case .share: share(targets, in: i, sourcePoint: anchor)
        case .delete: delete(item, in: i)
        case .restore: restore(item, in: i)
        }
    }

    func openMenu() {
        guard let item = panes[active].selected else { return }
        openMenu(for: item, in: active, windowPoint: nil)
    }

    func openMenu(for item: FileItem, in pane: Int, windowPoint: CGPoint?) {
        guard panes.indices.contains(pane) else { return }
        sidebarMenu = nil
        shareController.dismiss()
        active = pane
        focus = .pane(pane)
        if panes[pane].rows.contains(where: { $0.path == item.path }) {
            if !panes[pane].selectedPaths.contains(item.path) {
                panes[pane].selection = item.path
                panes[pane].selectedPaths = [item.path]
            } else {
                panes[pane].selection = item.path
            }
        }
        menu = item
        menuPane = pane
        menuWindowPoint = windowPoint
        menuIndex = 0
    }

    func sidebarHasMenu(_ entry: FilesSidebarEntry) -> Bool {
        if case .place(.folder) = entry.target, entry.section == "Pinned" { return true }
        if case .place(.trash) = entry.target { return true }
        return false
    }

    func openSidebarMenu(for entry: FilesSidebarEntry, windowPoint: CGPoint) {
        guard sidebarHasMenu(entry) else { return }
        menu = nil
        menuWindowPoint = nil
        sidebarMenu = FilesSidebarContextMenu(entry: entry, windowPoint: windowPoint)
    }

    func dismissMenus() {
        menu = nil
        menuWindowPoint = nil
        sidebarMenu = nil
        keyToken += 1
    }

    func canShare(_ item: FileItem?, in pane: Int) -> Bool {
        guard let item, panes.indices.contains(pane) else { return false }
        return actions(for: item, in: pane).contains(.share)
    }

    func startRename(_ item: FileItem) {
        field = .rename(item.path)
        fieldText = item.name
        fieldFocus += 1
    }

    func submitRename() {
        guard case .rename(let path) = field else { return }
        let i = active, name = fieldText, loc = panes[i].location
        closeField()
        Task {
            do {
                let made = try await backend(loc).rename(path, to: name)
                reload(i, select: made)
                if trash.holds(path) == false { status = "Renamed to “\(FilePath.name(made))”" }
            } catch { status = Self.message(error) }
        }
    }

    func newFolder() {
        let i = active
        guard let loc = panes[i].location else { status = "Open a folder first"; return }
        Task {
            do {
                let made = try await backend(loc).createFolder(in: loc.path)
                reload(i, select: made)
                startRename(FileItem(path: made, name: FilePath.name(made), isDirectory: true))
            } catch { status = Self.message(error) }
        }
    }

    func duplicate(_ item: FileItem, in i: Int) {
        let loc = panes[i].location
        Task {
            do { let made = try await backend(loc).duplicate(item.path); reload(i, select: made); status = "Duplicated as “\(FilePath.name(made))”" }
            catch { status = Self.message(error) }
        }
    }

    func pinTarget(_ item: FileItem?, in i: Int) -> FileLocation? {
        guard let loc = panes[i].location else { return nil }
        if let item, item.isDirectory {
            return FileLocation(host: loc.host, root: FilePath.contains(loc.root, item.path) ? loc.root : "/", path: item.path)
        }
        return loc
    }

    func togglePin(_ item: FileItem?, in i: Int) {
        guard let target = pinTarget(item, in: i) else { return }
        let had = pins.contains(target)
        pins = PinnedFolders.toggle(target, in: pins)
        PinnedFolders.save(pins, defaults)
        status = had ? "Unpinned “\(target.name)”" : "Pinned “\(target.name)”"
    }


    // MARK: - Cross-Device Transfers (This iPad <-> Paired SSH Devices)

    private func otherPaneLocation(excluding i: Int) -> FileLocation? {
        for idx in panes.indices where idx != i {
            if let loc = panes[idx].location { return loc }
        }
        return nil
    }

    func preferredUploadHost(from i: Int) -> Host? {
        if let otherHostID = otherPaneLocation(excluding: i)?.host,
           let matched = hosts.first(where: { $0.id == otherHostID }) {
            return matched
        }
        return hosts.first
    }

    func downloadToIPad(_ item: FileItem, from i: Int) {
        guard panes.indices.contains(i), let sourceLoc = panes[i].location, sourceLoc.isRemote else { return }
        let destDir = UniversalFilesTransferPlan.localDownloadDirectory(
            documentsPath: documents.path,
            otherPaneLocation: otherPaneLocation(excluding: i)
        )
        let destLabel = friendlyPath(destDir, host: nil)
        status = "Downloading “\(item.name)” to \(destLabel)…"
        Task {
            do {
                let made = try await FilesTransfer.paste([item], from: backend(sourceLoc), to: local, into: destDir, move: false)
                let saved = made.last.map(FilePath.name) ?? item.name
                status = "Downloaded “\(saved)” to \(destLabel)"
                for idx in panes.indices where panes[idx].location?.isRemote == false { reload(idx) }
            } catch {
                status = "Download failed: \(Self.message(error))"
            }
        }
    }

    func sendToDevice(_ item: FileItem, from i: Int, hostID: String) {
        guard panes.indices.contains(i),
              let sourceLoc = panes[i].location,
              let remote = backend(FileLocation(host: hostID, root: "/")) as? SFTPFilesBackend else { return }
        let hostName = remote.host.name
        let otherLoc = otherPaneLocation(excluding: i)
        status = "Sending “\(item.name)” to \(hostName)…"
        Task {
            do {
                let home = try await remote.connect()
                let plan = UniversalFilesTransferPlan.remoteUploadDirectory(
                    hostID: hostID,
                    otherPaneLocation: otherLoc,
                    remoteHome: home
                )
                var targetDir = plan.directory
                if plan.createIfMissing {
                    if (try? await remote.list(targetDir, hidden: true)) == nil {
                        if (try? await remote.makeFolder(targetDir)) == nil {
                            targetDir = home
                        }
                    }
                }
                let made = try await FilesTransfer.paste([item], from: backend(sourceLoc), to: remote, into: targetDir, move: false)
                let saved = made.last.map(FilePath.name) ?? item.name
                status = "Sent “\(saved)” to \(hostName):\(FilePath.name(targetDir))"
                for idx in panes.indices where panes[idx].location?.host == hostID { reload(idx) }
            } catch {
                status = "Send to \(hostName) failed: \(Self.message(error))"
            }
        }
    }

    func copy(cut: Bool) {
        let i = active
        let targets = panes[i].selectedItems
        guard !targets.isEmpty else { return }
        guard panes[i].nav.current != .trash || !cut else { status = "Restore it first"; return }
        clipboard = FilesClipboard(items: targets, source: panes[i].location ?? documentsLocation, cut: cut)
        if targets.count == 1 {
            status = (cut ? "Cut “" : "Copied “") + targets[0].name + "”"
        } else {
            status = (cut ? "Cut " : "Copied ") + "\(targets.count) items"
        }
    }

    func paste() {
        let i = active
        guard let loc = panes[i].location else { status = "Open a folder to paste into"; return }
        guard !clipboard.items.isEmpty, let source = clipboard.source else { return }
        let board = clipboard
        status = board.cut ? "Moving…" : "Copying…"
        Task {
            do {
                let made = try await FilesTransfer.paste(board.items, from: backend(source), to: backend(loc), into: loc.path, move: board.cut)
                if board.cut { clipboard = FilesClipboard() }
                status = (board.cut ? "Moved " : "Pasted ") + made.map { "“\(FilePath.name($0))”" }.joined(separator: ", ")
                for p in panes.indices where p != i { reload(p) }
                reload(i, select: made.last)
            } catch { status = Self.message(error) }
        }
    }

    func delete(_ item: FileItem, in i: Int) {
        let place = panes[i].nav.current
        let loc = panes[i].location
        if place == .trash {
            ask("Delete “\(item.name)” for good?") { [weak self] in
                guard let self else { return }
                do { try self.trash.delete(item.name); self.status = "Deleted “\(item.name)”" } catch { self.status = Self.message(error) }
                self.reload(i)
            }
        } else if loc?.isRemote == true {
            ask("Delete “\(item.name)” on \(hostName(loc) ?? "the host") for good?") { [weak self] in
                guard let self else { return }
                Task {
                    do { try await self.backend(loc).removeItem(item.path); self.status = "Deleted “\(item.name)”" }
                    catch { self.status = Self.message(error) }
                    self.reload(i)
                }
            }
        } else {
            do {
                try trash.trash(item.path)
                status = "Moved “\(item.name)” to Trash"
                let rows = panes[i].rows
                let at = rows.firstIndex { $0.path == item.path } ?? 0
                let next = rows.indices.contains(at + 1) ? rows[at + 1].path : (at > 0 ? rows[at - 1].path : nil)
                for p in panes.indices where p != i { reload(p) }
                reload(i, select: next)
            } catch { status = Self.message(error) }
        }
    }

    func restore(_ item: FileItem, in i: Int) {
        do {
            let back = try trash.restore(item.name)
            status = "Restored to \(back)"
            reloadAll()
        } catch { status = Self.message(error) }
    }

    func emptyTrash() {
        ask("Empty the Trash? Everything in it is deleted for good.") { [weak self] in
            try? self?.trash.empty()
            self?.status = "Trash emptied"
            self?.reloadAll()
        }
    }

    func share(_ item: FileItem, in i: Int, sourcePoint: CGPoint? = nil) {
        share([item], in: i, sourcePoint: sourcePoint)
    }

    /// Opens OPad's pure Omarchy anchored Share popover for 1 or N selected items (zero Apple sheets).
    func share(_ items: [FileItem], in i: Int, sourcePoint: CGPoint? = nil) {
        guard panes.indices.contains(i) else { return }
        let shareable = items.filter { canShare($0, in: i) }
        guard !shareable.isEmpty else { return }
        let loc = panes[i].location
        let sourceBackend = backend(loc)
        let payloads: [ShareSourceItem] = shareable.map { item in
            ShareSourceItem(
                id: item.path,
                name: item.name,
                path: item.path,
                isDirectory: item.isDirectory,
                size: item.size,
                isImage: !item.isDirectory && FilePreviewKind.of(item.name) == .image,
                export: { try await sourceBackend.exportItem(item.path) }
            )
        }
        shareController.onCopyToFilesClipboard = { [weak self] in
            guard let self else { return }
            self.clipboard = FilesClipboard(items: shareable, source: loc ?? self.documentsLocation, cut: false)
        }
        shareController.onSavedToShared = { [weak self] in
            guard let self else { return }
            for idx in self.panes.indices where self.panes[idx].location?.isRemote == false {
                self.reload(idx)
            }
        }
        shareController.onSendViaSFTP = { [weak self] hostID, _ in
            guard let self else { throw FilesError.unsupported("Files controller closed") }
            return try await self.sendItemsOverSFTP(shareable, from: i, hostID: hostID)
        }
        shareController.open(items: payloads, anchorWindowPoint: sourcePoint, wm: wm)
    }

    private func sendItemsOverSFTP(_ items: [FileItem], from i: Int, hostID: String) async throws -> String {
        guard panes.indices.contains(i),
              let sourceLoc = panes[i].location,
              let remote = backend(FileLocation(host: hostID, root: "/")) as? SFTPFilesBackend else {
            throw FilesError.unsupported("Host is unavailable")
        }
        let home = try await remote.connect()
        let plan = UniversalFilesTransferPlan.remoteUploadDirectory(
            hostID: hostID,
            otherPaneLocation: otherPaneLocation(excluding: i),
            remoteHome: home
        )
        var targetDir = plan.directory
        if plan.createIfMissing {
            if (try? await remote.list(targetDir, hidden: true)) == nil {
                if (try? await remote.makeFolder(targetDir)) == nil {
                    targetDir = home
                }
            }
        }
        let made = try await FilesTransfer.paste(items, from: backend(sourceLoc), to: remote, into: targetDir, move: false)
        for idx in panes.indices where panes[idx].location?.host == hostID { reload(idx) }
        return made.last.map(FilePath.name) ?? (items.first?.name ?? "")
    }

    func ask(_ message: String, _ action: @escaping () -> Void) {
        confirmMessage = message
        confirmAction = action
    }

    func answer(_ yes: Bool) {
        let action = confirmAction
        confirmMessage = nil
        confirmAction = nil
        keyToken += 1
        if yes { action?() }
    }

    func setMode(_ mode: FilesViewMode) {
        panes[active].mode = mode
        if mode == .list { for path in panes[active].tree.expanded { ensureListing(active, path) } }
    }

    func toggleSplit() {
        if panes.count == 2 {
            panes.removeLast()
            active = 0
            focus = .pane(0)
        } else {
            var second = FilesPaneState(panes[0].nav.current, mode: panes[0].mode)
            second.items = panes[0].items; second.shown = panes[0].shown; second.listing = panes[0].listing
            panes.append(second)
            active = 1
            focus = .pane(1)
            reload(1)
        }
    }

    func cycleFocus(_ forward: Bool) {
        let order: [Focus] = [.sidebar] + panes.indices.map { .pane($0) }
        let at = order.firstIndex(of: focus) ?? 0
        focus = order[(at + (forward ? 1 : order.count - 1)) % order.count]
        if case .pane(let p) = focus {
            active = p
            if panes[p].selection == nil { panes[p].selection = panes[p].rows.first?.path }
        } else {
            sidebarIndex = sidebar.firstIndex { $0.target == .place(panes[active].nav.current) } ?? 0
        }
    }

    // MARK: Keys

    /// One key press inside the tile. Returns false when the tile has no use for it (the shell may).
    func handle(_ key: FilesKey) -> Bool {
        if confirmMessage != nil {
            switch key.key {
            case .enter: answer(true); return true
            case .escape: answer(false); return true
            default: return true
            }
        }
        if shareController.isOpen {
            if key.key == .escape {
                if shareController.screen == .main {
                    shareController.dismiss()
                    keyToken += 1
                } else {
                    shareController.backToMain()
                }
            }
            return true
        }
        if let item = menu {
            let pane = panes.indices.contains(menuPane) ? menuPane : active
            let list = actions(for: item, in: pane)
            switch key.key {
            case .up: menuIndex = max(0, menuIndex - 1)
            case .down: menuIndex = min(list.count - 1, menuIndex + 1)
            case .enter: if list.indices.contains(menuIndex) { perform(list[menuIndex], on: item, in: pane) }
            case .escape: dismissMenus()
            default: break
            }
            return true
        }
        if sidebarMenu != nil {
            if key.key == .escape { dismissMenus() }
            return true
        }
        if shortcuts {
            if key.key == .escape || key.command == .shortcuts || key.key == .enter { shortcuts = false; keyToken += 1 }
            return true
        }
        guard let command = key.command else { return false }
        if preview != nil {
            switch command {
            case .preview, .escape: closePreview(); return true
            case .moveUp: move(-1); return true
            case .moveDown: move(1); return true
            case .moveLeft: move(-1); return true
            case .moveRight: move(1); return true
            default: closePreview()
            }
        }
        if focus == .sidebar {
            let entries = sidebar
            switch command {
            case .moveUp: sidebarIndex = max(0, sidebarIndex - 1); return true
            case .moveDown: sidebarIndex = min(entries.count - 1, sidebarIndex + 1); return true
            case .open, .moveRight: if entries.indices.contains(sidebarIndex) { choose(entries[sidebarIndex]) }; return true
            default: break
            }
        }
        run(command)
        return true
    }

    func run(_ command: FilesCommand) {
        let i = active
        switch command {
        case .moveUp: move(panes[i].mode == .grid ? -gridColumns : -1)
        case .moveDown: move(panes[i].mode == .grid ? gridColumns : 1)
        case .moveLeft: moveLeft()
        case .moveRight: moveRight()
        case .extendUp: extendSelection(panes[i].mode == .grid ? -gridColumns : -1)
        case .extendDown: extendSelection(panes[i].mode == .grid ? gridColumns : 1)
        case .selectAll: selectAll()
        case .open: if let item = panes[i].selected { open(item, in: i) }
        case .openMenu: openMenu()
        case .goUp: up(i)
        case .back: back(i)
        case .forward: forward(i)
        case .pathBar:
            guard let loc = panes[i].location else { return }
            field = .path
            fieldText = loc.path
            fieldFocus += 1
        case .search: startSearch()
        case .escape:
            if panes[i].results != nil { cancelSearch(i) }
            else if clipboard.cut { clipboard = FilesClipboard(); status = "" }
        case .copy: copy(cut: false)
        case .cut: copy(cut: true)
        case .paste: paste()
        case .rename: if let item = panes[i].selected, panes[i].nav.current != .trash, panes[i].nav.current != .recents { startRename(item) }
        case .trash: if let item = panes[i].selected { delete(item, in: i) }
        case .newFolder: newFolder()
        case .pin: togglePin(panes[i].selected, in: i)
        case .view(let mode): setMode(mode)
        case .split: toggleSplit()
        case .preview: togglePreview()
        case .nextFocus: cycleFocus(true)
        case .previousFocus: cycleFocus(false)
        case .shortcuts: shortcuts = true
        case .toggleHidden:
            showHidden.toggle()
            status = showHidden ? "Showing hidden files" : "Hiding hidden files"
            for p in panes.indices { panes[p].listing.removeAll(); reload(p) }
        }
    }

    /// The `?` overlay.
    static let shortcutList: [(String, String)] = [
        ("↑ ↓ ← →", "Move"), ("Return", "Open (.md / .txt in Notes)"), ("Space", "Preview"), ("Backspace", "Up a folder"),
        ("⌥← / ⌥→", "Back / Forward"), ("⌘L / ⌃L", "Edit the path"), ("/", "Search this folder and below"),
        ("⌘1 2 3 / ⌃1 2 3", "Columns · List · Grid"), ("⌃⌥\\", "Split pane"), ("Tab / ⇧Tab", "Sidebar and panes"),
        ("⌘C ⌘X ⌘V", "Copy · Cut · Paste (never overwrites)"), ("F2", "Rename"), ("Delete / ⌘Backspace", "Move to Trash"),
        ("⌘⇧N", "New folder"), ("⌘P", "Pin folder"), ("⌥Return", "Actions"), ("⌘⇧.", "Hidden files"), ("?", "This list"),
    ]
}
