import Foundation

enum FilesError: LocalizedError, Equatable {
    case exists(String), invalidName(String), intoItself(String), notFound(String), tooLarge(String), unsupported(String)
    var errorDescription: String? {
        switch self {
        case .exists(let n): return "“\(n)” already exists"
        case .invalidName(let n): return "“\(n)” is not a valid name"
        case .intoItself(let n): return "Can’t put “\(n)” inside itself"
        case .notFound(let n): return "“\(n)” is gone"
        case .tooLarge(let n): return "“\(n)” is too large to preview"
        case .unsupported(let what): return what
        }
    }
}

/// One place files live: this iPad, or a host over SFTP. The tile only talks to this, so both panes of a split can be
/// any mix of the two and a paste between them streams through a local copy.
protocol FilesBackend: AnyObject, Sendable {
    /// Stable per backend: two panes on the same backend copy and move in place.
    var backendID: String { get }
    func list(_ path: String, hidden: Bool) async throws -> [FileItem]
    func exists(_ path: String) async -> Bool
    func makeFolder(_ path: String) async throws
    /// Fails if `to` exists: nothing is ever overwritten.
    func moveItem(_ path: String, to: String) async throws
    func copyItem(_ path: String, to: String) async throws
    /// Deletes for good (local deletes go through `FileTrash` first).
    func removeItem(_ path: String) async throws
    /// A local file or folder holding the item; `temporary` ones are removed by the caller.
    func exportItem(_ path: String) async throws -> (url: URL, temporary: Bool)
    /// Writes a local file or folder to `path`, which must not exist.
    func importItem(_ url: URL, to path: String) async throws
    func read(_ path: String, limit: Int) async throws -> Data
}

extension FilesBackend {
    func names(in folder: String) async throws -> Set<String> { Set(try await list(folder, hidden: true).map(\.name)) }

    /// Cmd+Shift+N: "New Folder", or the next free name.
    func createFolder(in folder: String) async throws -> String {
        let path = FilePath.join(folder, FileNaming.newFolder(taken: try await names(in: folder)))
        try await makeFolder(path)
        return path
    }

    /// F2. Refuses a name already used in the folder.
    func rename(_ path: String, to name: String) async throws -> String {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard FileNaming.isValid(trimmed) else { throw FilesError.invalidName(name) }
        let target = FilePath.join(FilePath.parent(path), trimmed)
        guard target != FilePath.normalized(path) else { return target }
        // A case-only rename ("notes" to "Notes") is the same item on a case-insensitive volume.
        if target.lowercased() != FilePath.normalized(path).lowercased(), await exists(target) { throw FilesError.exists(trimmed) }
        try await moveItem(path, to: target)
        return target
    }

    /// "Duplicate": a copy beside it, "name (2)".
    func duplicate(_ path: String) async throws -> String {
        let folder = FilePath.parent(path)
        let target = FilePath.join(folder, FileNaming.unique(FilePath.name(path), taken: try await names(in: folder)))
        try await copyItem(path, to: target)
        return target
    }

    /// `/` search in a folder and below, breadth first, bounded so a huge tree never stalls the tile.
    func search(_ query: String, in folder: String, hidden: Bool = false, limit: Int = 200, maxFolders: Int = 2000) async throws -> [FileItem] {
        guard !query.trimmingCharacters(in: .whitespaces).isEmpty else { return [] }
        var queue = [folder], visited = 0, found: [FileItem] = []
        while !queue.isEmpty, visited < maxFolders, found.count < limit {
            try Task.checkCancellation()
            let next = queue.removeFirst()
            visited += 1
            guard let items = try? await list(next, hidden: hidden) else { continue }
            for item in items {
                if FileSearch.matches(item.name, query: query) { found.append(item); if found.count >= limit { break } }
                if item.isDirectory { queue.append(item.path) }
            }
        }
        return found
    }
}

/// Cmd+V: copies or moves items into a folder, on one backend or between two. A taken name gets " (2)".
enum FilesTransfer {
    static func paste(_ items: [FileItem], from source: FilesBackend, to target: FilesBackend, into folder: String,
                      move: Bool) async throws -> [String] {
        var taken = try await target.names(in: folder)
        var made: [String] = []
        let same = source.backendID == target.backendID
        for item in items {
            try Task.checkCancellation()
            let from = FilePath.normalized(item.path)
            if same, item.isDirectory, FilePath.contains(from, folder) { throw FilesError.intoItself(item.name) }
            // Cut and pasted back where it came from: nothing to do.
            if same, move, FilePath.parent(from) == FilePath.normalized(folder) { made.append(from); continue }
            let name = FileNaming.unique(item.name, taken: taken)
            taken.insert(name)
            let to = FilePath.join(folder, name)
            if same {
                if move { try await source.moveItem(from, to: to) } else { try await source.copyItem(from, to: to) }
            } else {
                let exported = try await source.exportItem(from)
                defer { if exported.temporary { try? FileManager.default.removeItem(at: exported.url) } }
                try await target.importItem(exported.url, to: to)
                if move { try await source.removeItem(from) }
            }
            made.append(to)
        }
        return made
    }
}

/// This iPad's files (Documents, Notes, Shared and folders picked in the Files app).
final class LocalFilesBackend: FilesBackend, @unchecked Sendable {
    let backendID = "local"
    private var fm: FileManager { .default }

    func list(_ path: String, hidden: Bool) async throws -> [FileItem] {
        let url = URL(fileURLWithPath: path, isDirectory: true)
        let keys: [URLResourceKey] = [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey]
        let urls = try fm.contentsOfDirectory(at: url, includingPropertiesForKeys: keys, options: hidden ? [] : [.skipsHiddenFiles])
        return FileItem.sorted(urls.map { u in
            let v = try? u.resourceValues(forKeys: Set(keys))
            let dir = v?.isDirectory ?? false
            return FileItem(path: FilePath.join(path, u.lastPathComponent), name: u.lastPathComponent, isDirectory: dir,
                            size: dir ? nil : v?.fileSize.map(Int64.init), modified: v?.contentModificationDate)
        })
    }
    func exists(_ path: String) async -> Bool { fm.fileExists(atPath: path) }
    func makeFolder(_ path: String) async throws {
        guard !fm.fileExists(atPath: path) else { throw FilesError.exists(FilePath.name(path)) }
        try fm.createDirectory(atPath: path, withIntermediateDirectories: false)
    }
    func moveItem(_ path: String, to: String) async throws {
        guard fm.fileExists(atPath: path) else { throw FilesError.notFound(FilePath.name(path)) }
        if fm.fileExists(atPath: to), path.lowercased() != to.lowercased() { throw FilesError.exists(FilePath.name(to)) }
        try fm.moveItem(atPath: path, toPath: to)
    }
    func copyItem(_ path: String, to: String) async throws {
        guard !fm.fileExists(atPath: to) else { throw FilesError.exists(FilePath.name(to)) }
        try fm.copyItem(atPath: path, toPath: to)
    }
    func removeItem(_ path: String) async throws { try fm.removeItem(atPath: path) }
    func exportItem(_ path: String) async throws -> (url: URL, temporary: Bool) {
        guard fm.fileExists(atPath: path) else { throw FilesError.notFound(FilePath.name(path)) }
        return (URL(fileURLWithPath: path), false)
    }
    func importItem(_ url: URL, to path: String) async throws {
        guard !fm.fileExists(atPath: path) else { throw FilesError.exists(FilePath.name(path)) }
        try fm.copyItem(at: url, to: URL(fileURLWithPath: path))
    }
    func read(_ path: String, limit: Int) async throws -> Data {
        guard let handle = FileHandle(forReadingAtPath: path) else { throw FilesError.notFound(FilePath.name(path)) }
        defer { try? handle.close() }
        return try handle.read(upToCount: limit) ?? Data()
    }
}

/// Delete moves local items into an in-app Trash (Documents/.Trash) and remembers where each came from, so Restore
/// puts it back (under a free name if the old one was taken since).
struct FileTrash {
    struct Entry: Codable, Equatable, Identifiable { var name: String; var original: String; var date: Date; var id: String { name } }
    let folder: URL
    static let indexName = ".trash.json"

    init(folder: URL) { self.folder = folder }
    init(documents: URL) { folder = documents.appendingPathComponent(".Trash", isDirectory: true) }

    private var fm: FileManager { .default }
    private var indexURL: URL { folder.appendingPathComponent(Self.indexName) }

    /// Everything in the Trash, newest first. Files that vanished drop out; stray files show with no origin.
    func entries() -> [Entry] {
        let recorded = (try? Data(contentsOf: indexURL)).flatMap { try? JSONDecoder().decode([Entry].self, from: $0) } ?? []
        let present = Set((try? fm.contentsOfDirectory(atPath: folder.path)) ?? []).subtracting([Self.indexName])
        var out = recorded.filter { present.contains($0.name) }
        let known = Set(out.map(\.name))
        for stray in present.subtracting(known).sorted() { out.append(Entry(name: stray, original: "", date: .distantPast)) }
        return out.sorted { $0.date > $1.date }
    }
    func path(of entry: Entry) -> String { folder.appendingPathComponent(entry.name).path }
    /// Whether `path` is in the Trash (deleting there is for good).
    func holds(_ path: String) -> Bool { FilePath.contains(folder.path, path) }

    @discardableResult func trash(_ path: String, now: Date = Date()) throws -> Entry {
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let taken = Set((try? fm.contentsOfDirectory(atPath: folder.path)) ?? [])
        let name = FileNaming.unique(FilePath.name(path), taken: taken.union([Self.indexName]))
        try fm.moveItem(atPath: path, toPath: folder.appendingPathComponent(name).path)
        let entry = Entry(name: name, original: FilePath.normalized(path), date: now)
        try save(entries().filter { $0.name != name } + [entry])
        return entry
    }

    /// Back where it was; the folder it was in is made again if it is gone. Returns the restored path.
    @discardableResult func restore(_ name: String) throws -> String {
        guard let entry = entries().first(where: { $0.name == name }) else { throw FilesError.notFound(name) }
        guard !entry.original.isEmpty else { throw FilesError.unsupported("“\(name)” has no recorded origin") }
        let parent = FilePath.parent(entry.original)
        try fm.createDirectory(atPath: parent, withIntermediateDirectories: true)
        let taken = Set((try? fm.contentsOfDirectory(atPath: parent)) ?? [])
        let target = FilePath.join(parent, FileNaming.unique(FilePath.name(entry.original), taken: taken))
        try fm.moveItem(atPath: path(of: entry), toPath: target)
        try save(entries().filter { $0.name != name })
        return target
    }

    func delete(_ name: String) throws {
        try fm.removeItem(atPath: folder.appendingPathComponent(name).path)
        try save(entries().filter { $0.name != name })
    }

    func empty() throws {
        for entry in entries() { try? fm.removeItem(atPath: path(of: entry)) }
        try? fm.removeItem(at: indexURL)
    }

    private func save(_ list: [Entry]) throws {
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try JSONEncoder().encode(list).write(to: indexURL, options: .atomic)
    }
}
