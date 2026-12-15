import Foundation

// The Files tile, after Omarchy's Folio: one quiet window over local folders and the configured SSH hosts, with
// Columns / List / Grid views, a split pane, a Space preview and Folio's keys. Everything here is pure, so the tile's
// rules (naming, navigation, the tree, search, pins, trash, archives, keys) are tested without a window.

/// One entry in a folder.
struct FileItem: Equatable, Hashable, Identifiable, Sendable {
    var path: String
    var name: String
    var isDirectory: Bool
    var size: Int64?
    var modified: Date?
    var id: String { path }

    /// Folders first, then names as Finder sorts them ("file 2" before "file 10").
    static func sorted(_ items: [FileItem]) -> [FileItem] {
        items.sorted {
            if $0.isDirectory != $1.isDirectory { return $0.isDirectory }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }
}

/// A folder somewhere: on this iPad (`host == nil`) or on a configured host. `root` bounds Up: a mounted folder or
/// Documents never walks out into the app's container, a host's root is `/`.
struct FileLocation: Hashable, Codable, Sendable {
    var host: String?
    var root: String
    var path: String

    init(host: String? = nil, root: String, path: String? = nil) {
        self.host = host
        self.root = FilePath.normalized(root)
        self.path = FilePath.normalized(path ?? root)
    }

    var isRemote: Bool { host != nil }
    var name: String { FilePath.name(path) }
    var parent: FileLocation? {
        guard path != root, FilePath.contains(root, path) else { return nil }
        return FileLocation(host: host, root: root, path: FilePath.parent(path))
    }
    func child(_ name: String) -> FileLocation { FileLocation(host: host, root: root, path: FilePath.join(path, name)) }
    func at(_ path: String) -> FileLocation { FileLocation(host: host, root: root, path: path) }
    /// Same backend (the same iPad, or the same host): a copy or move is done in place, not streamed.
    func sameBackend(_ other: FileLocation) -> Bool { host == other.host }
}

/// What a pane shows: a folder, or one of the sidebar's lists.
enum FilePlace: Hashable, Codable, Sendable {
    case folder(FileLocation)
    case recents
    case trash

    var location: FileLocation? { if case .folder(let l) = self { return l }; return nil }
}

/// Slash paths, the same rules for local and remote.
enum FilePath {
    static func normalized(_ path: String) -> String {
        var parts: [String] = []
        for part in path.split(separator: "/", omittingEmptySubsequences: true) {
            if part == "." { continue }
            if part == ".." { if !parts.isEmpty { parts.removeLast() }; continue }
            parts.append(String(part))
        }
        return "/" + parts.joined(separator: "/")
    }
    static func name(_ path: String) -> String {
        let n = normalized(path)
        return n == "/" ? "/" : String(n.split(separator: "/").last ?? "")
    }
    static func parent(_ path: String) -> String {
        let n = normalized(path)
        guard let slash = n.lastIndex(of: "/"), n != "/" else { return "/" }
        return slash == n.startIndex ? "/" : String(n[..<slash])
    }
    static func join(_ folder: String, _ name: String) -> String { normalized(folder + "/" + name) }
    /// `path` is `root` or inside it.
    static func contains(_ root: String, _ path: String) -> Bool {
        let r = normalized(root), p = normalized(path)
        return p == r || r == "/" || p.hasPrefix(r + "/")
    }
    /// Each folder from `root` down to `path` (Miller columns), or just `root` when `path` is outside it.
    static func chain(root: String, to path: String) -> [String] {
        let r = normalized(root), p = normalized(path)
        guard contains(r, p) else { return [r] }
        var out = [r]
        let rest = p == r ? "" : String(p.dropFirst(r == "/" ? 1 : r.count + 1))
        for part in rest.split(separator: "/") { out.append(join(out.last!, String(part))) }
        return out
    }
    /// The path a typed path bar entry means: absolute as typed, `~` for the root, anything else under the folder.
    static func resolve(_ typed: String, from current: String, root: String) -> String {
        let t = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { return normalized(current) }
        if t == "~" { return normalized(root) }
        if t.hasPrefix("~/") { return join(root, String(t.dropFirst(2))) }
        if t.hasPrefix("/") { return normalized(t) }
        return join(current, t)
    }
}

/// Names: never overwrite. A taken name gets Folio's " (2)", " (3)" before its extension.
enum FileNaming {
    static func isValid(_ name: String) -> Bool {
        let t = name.trimmingCharacters(in: .whitespaces)
        return !t.isEmpty && t != "." && t != ".." && !t.contains("/") && !t.contains("\0") && t.utf8.count <= 255
    }
    static func split(_ name: String) -> (stem: String, ext: String) {
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return (name, "") }
        let ext = String(name[name.index(after: dot)...])
        guard !ext.isEmpty, !ext.contains(" ") else { return (name, "") }
        // "archive.tar.gz" keeps both parts together.
        let stem = String(name[..<dot])
        if stem.hasSuffix(".tar") { return (String(stem.dropLast(4)), "tar." + ext) }
        return (stem, ext)
    }
    static func unique(_ name: String, taken: Set<String>) -> String {
        guard taken.contains(name) else { return name }
        var (stem, ext) = split(name)
        // "photo (2).png" copied again is "photo (3).png", not "photo (2) (2).png".
        if let open = stem.range(of: " (", options: .backwards), stem.hasSuffix(")"),
           Int(stem[open.upperBound..<stem.index(before: stem.endIndex)]) != nil { stem = String(stem[..<open.lowerBound]) }
        var n = 2
        while true {
            let candidate = "\(stem) (\(n))" + (ext.isEmpty ? "" : "." + ext)
            if !taken.contains(candidate) { return candidate }
            n += 1
        }
    }
    /// A new folder's name: "New Folder", then "New Folder (2)".
    static func newFolder(taken: Set<String>) -> String { unique("New Folder", taken: taken) }
}

/// Back / Forward / Up, as a browser keeps them.
struct FileNavigator: Equatable, Sendable {
    private(set) var current: FilePlace
    private(set) var back: [FilePlace] = []
    private(set) var forward: [FilePlace] = []
    static let limit = 100

    init(_ start: FilePlace) { current = start }

    var canGoBack: Bool { !back.isEmpty }
    var canGoForward: Bool { !forward.isEmpty }

    mutating func go(_ place: FilePlace) {
        guard place != current else { return }
        back.append(current)
        if back.count > Self.limit { back.removeFirst(back.count - Self.limit) }
        forward.removeAll()
        current = place
    }
    @discardableResult mutating func goBack() -> Bool {
        guard let last = back.popLast() else { return false }
        forward.append(current); current = last; return true
    }
    @discardableResult mutating func goForward() -> Bool {
        guard let next = forward.popLast() else { return false }
        back.append(current); current = next; return true
    }
    @discardableResult mutating func goUp() -> Bool {
        guard let parent = current.location?.parent else { return false }
        go(.folder(parent)); return true
    }
}

enum FilesViewMode: String, CaseIterable, Codable, Sendable {
    case columns, list, grid
    /// Cmd+1 / 2 / 3.
    init?(number: Int) {
        guard (1...3).contains(number) else { return nil }
        self = Self.allCases[number - 1]
    }
    var title: String { rawValue.capitalized }
}

/// The List view's tree: which folders are open, flattened into rows with their depth.
struct FileTree: Equatable, Sendable {
    var expanded: Set<String> = []

    struct Row: Equatable, Identifiable { let item: FileItem; let depth: Int; var id: String { item.path } }

    mutating func toggle(_ path: String) { if expanded.contains(path) { collapse(path) } else { expanded.insert(path) } }
    /// Closing a folder closes everything inside it too.
    mutating func collapse(_ path: String) { expanded = expanded.filter { $0 != path && !$0.hasPrefix(path + "/") } }

    func rows(_ top: [FileItem], children: [String: [FileItem]]) -> [Row] {
        var out: [Row] = []
        func add(_ items: [FileItem], depth: Int) {
            for item in items {
                out.append(Row(item: item, depth: depth))
                if item.isDirectory, expanded.contains(item.path), let kids = children[item.path], depth < 32 { add(kids, depth: depth + 1) }
            }
        }
        add(top, depth: 0)
        return out
    }
}

/// `/` search: every word must be in the name, in any case.
enum FileSearch {
    static func matches(_ name: String, query: String) -> Bool {
        let words = query.lowercased().split(whereSeparator: \.isWhitespace)
        guard !words.isEmpty else { return true }
        let n = name.lowercased()
        return words.allSatisfy { n.contains($0) }
    }
    static func filter(_ items: [FileItem], query: String) -> [FileItem] { items.filter { matches($0.name, query: query) } }
}

/// Folders pinned with Cmd+P, kept in order.
enum PinnedFolders {
    static let key = "files.pinned"
    static func toggle(_ location: FileLocation, in pins: [FileLocation]) -> [FileLocation] {
        pins.contains(location) ? pins.filter { $0 != location } : pins + [location]
    }
    static func load(_ defaults: UserDefaults = .standard) -> [FileLocation] {
        (defaults.data(forKey: key)).flatMap { try? JSONDecoder().decode([FileLocation].self, from: $0) } ?? []
    }
    static func save(_ pins: [FileLocation], _ defaults: UserDefaults = .standard) {
        defaults.set(try? JSONEncoder().encode(pins), forKey: key)
    }
}

/// Files opened or previewed here, newest first.
enum FileRecents {
    static let key = "files.recents", limit = 40
    static func add(_ path: String, to list: [String]) -> [String] { Array(([path] + list.filter { $0 != path }).prefix(limit)) }
    static func load(_ defaults: UserDefaults = .standard) -> [String] { defaults.stringArray(forKey: key) ?? [] }
    static func record(_ path: String, _ defaults: UserDefaults = .standard) { defaults.set(add(path, to: load(defaults)), forKey: key) }
}

/// How Space previews a file.
enum FilePreviewKind: Equatable, Sendable {
    case image, pdf, media, text, archive, other

    static func of(_ name: String) -> FilePreviewKind {
        let ext = FileNaming.split(name.lowercased()).ext
        switch ext {
        case "png", "jpg", "jpeg", "gif", "heic", "heif", "webp", "bmp", "tif", "tiff": return .image
        case "pdf": return .pdf
        case "mp4", "mov", "m4v", "mp3", "m4a", "aac", "wav", "flac", "aiff", "caf", "ogg", "opus": return .media
        case "zip": return .archive
        case "md", "markdown", "txt", "text", "log", "json", "jsonc", "toml", "yaml", "yml", "ini", "conf", "cfg", "csv", "tsv",
             "sh", "bash", "zsh", "fish", "lua", "py", "rb", "js", "ts", "tsx", "jsx", "swift", "c", "h", "cpp", "hpp", "rs", "go",
             "java", "kt", "css", "scss", "html", "xml", "sql", "env", "gitignore", "desktop", "service", "srt", "vtt":
            return .text
        case "": return ["makefile", "readme", "license", "dockerfile", "license", "changelog"].contains(name.lowercased()) || name.hasPrefix(".") ? .text : .other
        default: return .other
        }
    }
    /// Markdown and plain text open in Notes on Return.
    static func opensInNotes(_ name: String) -> Bool { ["md", "markdown", "txt", "text"].contains(FileNaming.split(name.lowercased()).ext) }
    /// Grid thumbnails are drawn for these only.
    static func hasThumbnail(_ name: String) -> Bool { [.image, .pdf].contains(of(name)) || isVideo(name) }
    static func isVideo(_ name: String) -> Bool { ["mp4", "mov", "m4v"].contains(FileNaming.split(name.lowercased()).ext) }
}

/// "1.2 MB", as Folio's size column shows it.
enum FileSizeText {
    static func text(_ bytes: Int64?) -> String {
        guard let bytes else { return "—" }
        if bytes < 1000 { return "\(bytes) B" }
        let units = ["KB", "MB", "GB", "TB"]
        var value = Double(bytes) / 1000, unit = 0
        while value >= 1000 && unit < units.count - 1 { value /= 1000; unit += 1 }
        return value < 10 ? String(format: "%.1f %@", value, units[unit]) : String(format: "%.0f %@", value, units[unit])
    }
    static func date(_ date: Date?, now: Date = Date(), timeZone: TimeZone = .autoupdatingCurrent) -> String {
        guard let date else { return "—" }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = timeZone
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = timeZone
        f.dateFormat = calendar.isDate(date, equalTo: now, toGranularity: .year) ? "d MMM HH:mm" : "d MMM yyyy"
        return f.string(from: date)
    }
}

/// The entries of a ZIP file, read from its central directory (no extraction).
enum ZipListing {
    struct Entry: Equatable, Sendable { let name: String; let size: UInt64; let compressed: UInt64; var isDirectory: Bool { name.hasSuffix("/") } }
    enum Failure: Error, Equatable { case notZip, truncated }
    static let maxEntries = 5000

    static func entries(_ data: Data) throws -> [Entry] {
        let bytes = [UInt8](data)
        func u16(_ i: Int) -> Int { Int(bytes[i]) | Int(bytes[i + 1]) << 8 }
        func u32(_ i: Int) -> UInt64 { UInt64(bytes[i]) | UInt64(bytes[i + 1]) << 8 | UInt64(bytes[i + 2]) << 16 | UInt64(bytes[i + 3]) << 24 }
        guard bytes.count >= 22 else { throw Failure.notZip }
        // End of central directory: signature 0x06054b50 within the last 64 KB + 22 bytes (after an optional comment).
        var eocd = -1
        var i = bytes.count - 22
        let floor = max(0, bytes.count - 22 - 0xFFFF)
        while i >= floor {
            if bytes[i] == 0x50, bytes[i + 1] == 0x4b, bytes[i + 2] == 0x05, bytes[i + 3] == 0x06 { eocd = i; break }
            i -= 1
        }
        guard eocd >= 0 else { throw Failure.notZip }
        let count = u16(eocd + 10)
        var at = Int(u32(eocd + 16))
        var out: [Entry] = []
        for _ in 0..<min(count, maxEntries) {
            guard at + 46 <= bytes.count, u32(at) == 0x02014b50 else { throw Failure.truncated }
            let nameLength = u16(at + 28), extra = u16(at + 30), comment = u16(at + 32)
            guard at + 46 + nameLength <= bytes.count else { throw Failure.truncated }
            let name = String(decoding: bytes[(at + 46)..<(at + 46 + nameLength)], as: UTF8.self)
            out.append(Entry(name: name, size: u32(at + 24), compressed: u32(at + 20)))
            at += 46 + nameLength + extra + comment
        }
        return out
    }
}

/// Folio's keys inside the Files tile, independent of UIKit: the tile maps a key press to one of these.
enum FilesCommand: Equatable, Sendable {
    case moveUp, moveDown, moveLeft, moveRight, extendUp, extendDown, selectAll, open, openMenu
    case goUp, back, forward
    case pathBar, search, escape
    case copy, cut, paste, rename, trash, newFolder, pin
    case view(FilesViewMode), split, preview, nextFocus, previousFocus, shortcuts, toggleHidden
}

struct FilesKey: Equatable, Sendable {
    struct Modifiers: OptionSet, Equatable, Sendable {
        let rawValue: Int
        static let command = Modifiers(rawValue: 1), control = Modifiers(rawValue: 2), option = Modifiers(rawValue: 4), shift = Modifiers(rawValue: 8)
    }
    enum Key: Equatable, Sendable { case up, down, left, right, enter, space, tab, escape, backspace, delete, f2, char(Character) }
    var key: Key
    var modifiers: Modifiers = []

    var command: FilesCommand? {
        let m = modifiers
        let cmdOrCtrl = m == .command || m == .control
        switch key {
        case .up: return m.isEmpty ? .moveUp : (m == .shift ? .extendUp : nil)
        case .down: return m.isEmpty ? .moveDown : (m == .shift ? .extendDown : nil)
        case .left: return m == .option ? .back : (m.isEmpty ? .moveLeft : (m == .command ? .back : nil))
        case .right: return m == .option ? .forward : (m.isEmpty ? .moveRight : (m == .command ? .forward : nil))
        case .enter: return m.isEmpty ? .open : (m == .option ? .openMenu : nil)
        case .space: return m.isEmpty ? .preview : nil
        case .tab: return m.isEmpty ? .nextFocus : (m == .shift ? .previousFocus : nil)
        case .escape: return .escape
        case .backspace: return m.isEmpty ? .goUp : (m == .command ? .trash : nil)
        case .delete: return m.isEmpty ? .trash : nil
        case .f2: return .rename
        case .char(let c):
            let lower = Character(c.lowercased())
            if m.isEmpty || m == .shift {
                if c == "/" { return .search }
                if c == "?" { return .shortcuts }
            }
            // v0.1.1: ⌃⌥N is the shell's Wi-Fi chord (Omarchy 4.6), so the split pane sits on ⌃⌥\.
            if m == [.control, .option] && c == "\\" { return .split }
            if m == [.command, .shift] && lower == "n" { return .newFolder }
            if m == [.command, .shift] && c == "." { return .toggleHidden }
            guard cmdOrCtrl else { return nil }
            switch lower {
            case "1", "2", "3": return FilesViewMode(number: Int(String(lower))!).map { .view($0) }
            case "a": return m == .command ? .selectAll : nil
            case "l": return .pathBar
            case "c": return m == .command ? .copy : nil
            case "x": return m == .command ? .cut : nil
            case "v": return m == .command ? .paste : nil
            case "p": return m == .command ? .pin : nil
            case "f": return .search
            default: return nil
            }
        }
    }
}

/// Moving the selection: by one in lists, by a row in the grid; it holds at the ends.
enum FileSelection {
    static func step(_ index: Int?, count: Int, by delta: Int) -> Int? {
        guard count > 0 else { return nil }
        guard let index else { return delta >= 0 ? 0 : count - 1 }
        return min(max(index + delta, 0), count - 1)
    }
}

/// The in-tile clipboard (Cmd+C / X / V). Kept out of the system pasteboard: files go by path.
struct FilesClipboard: Equatable, Sendable {
    var items: [FileItem] = []
    var source: FileLocation?
    var cut = false
}

/// How Files names a place for people: Documents as "~", a host's paths after its name, never the sandbox path.
enum FilesPathText {
    static func friendly(_ path: String, documents: String, hostName: String? = nil) -> String {
        if let hostName { return hostName + ":" + path }
        let docs = FilePath.normalized(documents)
        let p = FilePath.normalized(path)
        if p == docs { return "~" }
        if FilePath.contains(docs, p) { return "~" + String(p.dropFirst(docs.count)) }
        // Another folder in the app's sandbox (a temporary export): from the app's own folder down.
        if let range = p.range(of: "/Data/Application/"), let slash = p[range.upperBound...].firstIndex(of: "/") {
            return "…" + String(p[slash...])
        }
        return p
    }

    static func itemCount(_ n: Int) -> String { n == 1 ? "1 item" : "\(n) items" }
}

/// Columns view sizing: as many whole columns as fit, the newest kept, each at least `minimum` wide.
struct FilesColumnLayout: Equatable {
    static let preferred: CGFloat = 220
    static let minimum: CGFloat = 160
    static let rule: CGFloat = 1

    let visible: Int
    let width: CGFloat

    init(available: CGFloat, count: Int) {
        let count = max(1, count)
        let room = max(0, available)
        let fits = max(1, Int(room / (Self.minimum + Self.rule)))
        visible = min(count, fits)
        // Preferred width when everything shown fits at it; otherwise share the room so none is cut.
        let share = room / CGFloat(visible) - Self.rule
        width = max(1, min(Self.preferred, share))
    }
}


// MARK: - Universal Multi-Device Sidebar & Cross-Device Transfers

/// Pure model for Folio's unified Universal File Explorer sidebar:
/// - **This iPad**: Documents, Notes, Photos (Camera Roll), Shared, Recents, Trash, and bookmarked folders
/// - **Pinned**: user-pinned folders (when any exist)
/// - **Devices**: every paired SSH host over native SFTP (including Local Linux 127.0.0.1) with live status
enum UniversalFilesSidebar {
    static let devicesEmptyHint = "Pair any Mac/Linux/PC in /setup to browse over SFTP"

    enum Section: String, CaseIterable, Equatable, Sendable {
        case thisIPad = "This iPad"
        case pinned = "Pinned"
        case devices = "Devices"
    }

    enum DeviceKind: String, Equatable, Sendable {
        case localLinux
        case sshHost
    }

    enum ConnectionState: String, Equatable, Sendable {
        case idle
        case connecting
        case connected
    }

    enum Target: Equatable, Sendable {
        case place(FilePlace)
        case host(String)
        case addFolder
    }

    struct Item: Equatable, Sendable {
        let section: Section
        let title: String
        let subtitle: String?
        let badge: String?
        let deviceKind: DeviceKind?
        let connectionState: ConnectionState
        let target: Target

        var isConnected: Bool { connectionState == .connected }
        var isLocalLinux: Bool { deviceKind == .localLinux }
    }

    static func deviceKind(for host: Host) -> DeviceKind {
        LocalLinuxCompanion.isLocalhostAddress(host.hostname) ? .localLinux : .sshHost
    }

    static func deviceBadge(kind: DeviceKind, state: ConnectionState) -> String {
        switch state {
        case .connected:  return "LIVE"
        case .connecting: return "…"
        case .idle:       return kind == .localLinux ? "LOCAL" : "SFTP"
        }
    }

    static func build(
        documentsPath: String,
        notesPath: String,
        sharedPath: String,
        mountedFolders: [(name: String, path: String)],
        pins: [FileLocation],
        hosts: [Host],
        connectedHostIDs: Set<String> = [],
        connectingHostIDs: Set<String> = []
    ) -> [Item] {
        var out: [Item] = [
            Item(section: .thisIPad, title: "Documents", subtitle: nil, badge: nil, deviceKind: nil, connectionState: .idle,
                 target: .place(.folder(FileLocation(root: documentsPath)))),
            Item(section: .thisIPad, title: "Notes", subtitle: nil, badge: nil, deviceKind: nil, connectionState: .idle,
                 target: .place(.folder(FileLocation(root: documentsPath, path: notesPath)))),
            Item(section: .thisIPad, title: "Photos", subtitle: "Camera Roll", badge: nil, deviceKind: nil, connectionState: .idle,
                 target: .place(.folder(PhotosVirtualPath.defaultLocation()))),
            Item(section: .thisIPad, title: "Shared", subtitle: nil, badge: nil, deviceKind: nil, connectionState: .idle,
                 target: .place(.folder(FileLocation(root: documentsPath, path: sharedPath)))),
            Item(section: .thisIPad, title: "Recents", subtitle: nil, badge: nil, deviceKind: nil, connectionState: .idle,
                 target: .place(.recents)),
            Item(section: .thisIPad, title: "Trash", subtitle: nil, badge: nil, deviceKind: nil, connectionState: .idle,
                 target: .place(.trash)),
        ]
        for folder in mountedFolders {
            out.append(Item(section: .thisIPad, title: folder.name, subtitle: nil, badge: nil, deviceKind: nil, connectionState: .idle,
                            target: .place(.folder(FileLocation(root: folder.path)))))
        }
        out.append(Item(section: .thisIPad, title: "Add Folder", subtitle: nil, badge: nil, deviceKind: nil, connectionState: .idle,
                        target: .addFolder))

        for pin in pins {
            let hostName = pin.host.flatMap { id in hosts.first { $0.id == id }?.name }
            let label = hostName.map { "\(pin.name) · \($0)" } ?? pin.name
            out.append(Item(section: .pinned, title: label, subtitle: nil, badge: nil, deviceKind: nil, connectionState: .idle,
                            target: .place(.folder(pin))))
        }

        for host in hosts {
            let kind = deviceKind(for: host)
            let state: ConnectionState
            if connectedHostIDs.contains(host.id) {
                state = .connected
            } else if connectingHostIDs.contains(host.id) {
                state = .connecting
            } else {
                state = .idle
            }
            let subtitle = kind == .localLinux ? "127.0.0.1:\(host.port ?? 2222)" : host.hostname
            out.append(Item(
                section: .devices,
                title: host.name,
                subtitle: subtitle,
                badge: deviceBadge(kind: kind, state: state),
                deviceKind: kind,
                connectionState: state,
                target: .host(host.id)
            ))
        }
        return out
    }
}

/// Pure destination planner for 1-tap cross-device transfers between This iPad and paired SSH computers.
enum UniversalFilesTransferPlan {
    /// Destination on This iPad when downloading from a paired SSH host:
    /// prefers an open local split pane's folder, otherwise iPad Documents.
    static func localDownloadDirectory(documentsPath: String, otherPaneLocation: FileLocation?) -> String {
        if let loc = otherPaneLocation, !loc.isRemote, !PhotosVirtualPath.isPhotos(loc) {
            return loc.path
        }
        return FilePath.normalized(documentsPath)
    }

    /// Destination on a paired SSH host when uploading from This iPad:
    /// prefers an open split pane browsing that same host, otherwise `~/Downloads` (resolved against `remoteHome`).
    static func remoteUploadDirectory(
        hostID: String,
        otherPaneLocation: FileLocation?,
        remoteHome: String
    ) -> (directory: String, createIfMissing: Bool) {
        if let loc = otherPaneLocation, loc.host == hostID {
            return (loc.path, false)
        }
        let normalizedHome = FilePath.normalized(remoteHome)
        return (FilePath.join(normalizedHome, "Downloads"), true)
    }
}
