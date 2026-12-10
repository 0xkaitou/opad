import Foundation

/// The user's own app icons, as Omarchy reads them from `~/.local/share/icons`: PNGs in `Documents/icons/`. A web,
/// TUI or GUI app from the config takes its `icon` field ("foo" or "foo.png") if that file is there, else
/// "<slugified name>.png" ("My App" → "my-app.png"), else the shell's own icon (bundled PNG, glyph, monogram).
struct UserAppIcons: Equatable {
    enum Kind: Equatable { case web, tui, gui }
    struct Entry: Equatable {
        var kind: Kind
        var name: String
        var url: String?
        var icon: String?
    }

    static let folder = "icons"

    /// `Documents/icons/`, or nil when the shell has no documents folder (no custom icons).
    var directory: URL?
    var entries: [Entry] = []
    /// The PNG file names in `directory`, read when the catalogue is built or the folder changes.
    var files: Set<String> = []
    /// Bumped each time the folder is re-read, so a drawn icon for the same path is redrawn with the new file.
    var revision = 0

    init(directory: URL? = nil, entries: [Entry] = [], files: Set<String>? = nil, revision: Int = 0) {
        self.directory = directory
        self.entries = entries
        self.files = files ?? directory.map(Self.list) ?? []
        self.revision = revision
    }

    init(config: Config, documents: URL?, revision: Int = 0) {
        var entries: [Entry] = (config.webApps ?? []).map { Entry(kind: .web, name: $0.name, url: $0.url, icon: $0.icon) }
        entries += (config.tuiApps ?? []).map { Entry(kind: .tui, name: $0.name, url: nil, icon: $0.icon) }
        entries += (config.guiApps ?? []).map { Entry(kind: .gui, name: $0.name, url: nil, icon: $0.icon) }
        self.init(directory: documents?.appendingPathComponent(Self.folder, isDirectory: true), entries: entries, revision: revision)
    }

    static func list(_ dir: URL) -> Set<String> {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        return Set(names.filter { $0.lowercased().hasSuffix(".png") && sanitized($0) == $0 })
    }

    /// The plain PNG file name an `icon` field names, or nil for anything that could leave the folder or is not a
    /// plain name: "foo" and "foo.png" give "foo.png"; "../x", "a/b", "\\x", ".hidden", "" and control characters are refused.
    static func sanitized(_ raw: String) -> String? {
        var name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.lowercased().hasSuffix(".png") { name.removeLast(4) }
        guard !name.isEmpty, name.count <= 120, !name.hasPrefix("."), !name.contains(".."),
              name.unicodeScalars.allSatisfy({ ($0.properties.isAlphabetic || ("0"..."9").contains($0) || "-_. ".unicodeScalars.contains($0)) })
        else { return nil }
        return name + ".png"
    }

    /// Lowercase, every run of other characters one hyphen, none at the ends: "My App" → "my-app", "Board (Dev)" → "board-dev".
    static func slug(_ name: String) -> String {
        var out = "", dash = false
        for scalar in name.lowercased().unicodeScalars {
            if scalar.properties.isAlphabetic || ("0"..."9").contains(scalar) {
                out.unicodeScalars.append(scalar); dash = false
            } else if !out.isEmpty && !dash {
                out.append("-"); dash = true
            }
        }
        while out.hasSuffix("-") { out.removeLast() }
        return out
    }

    /// The custom PNG for an app: its explicit `icon` if that file is there, else its slug's file.
    func file(name: String, icon: String?) -> URL? {
        guard let directory else { return nil }
        var candidates: [String] = []
        if let icon, let explicit = Self.sanitized(icon) { candidates.append(explicit) }
        let slug = Self.slug(name)
        if !slug.isEmpty { candidates.append(slug + ".png") }
        guard let hit = candidates.first(where: files.contains) else { return nil }
        return directory.appendingPathComponent(hit)
    }

    /// The icon for a configured app of `kind` named `name` (case-insensitive), or nil when it has no custom PNG.
    func icon(kind: Kind, name: String) -> AppIcon? {
        let key = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let entry = entries.first { $0.kind == kind && $0.name.lowercased() == key }
        guard let url = file(name: entry?.name ?? name, icon: entry?.icon) else { return nil }
        return .file(url.path, revision)
    }

    /// The configured web app a running page belongs to: same scheme host and port, and the longest path prefix
    /// (`https://box.example:5443/boards` before `https://box.example:5443/`).
    func webApp(for address: String?) -> Entry? {
        guard let address, let page = URLComponents(string: address), let host = page.host?.lowercased() else { return nil }
        let pagePath = page.path.isEmpty ? "/" : page.path
        var best: (Entry, Int)?
        for entry in entries where entry.kind == .web {
            guard let raw = entry.url, let app = URLComponents(string: raw), app.host?.lowercased() == host,
                  app.port == page.port, (app.scheme ?? "https").lowercased() == (page.scheme ?? "https").lowercased() else { continue }
            var prefix = app.path.isEmpty ? "/" : app.path
            if prefix.count > 1, prefix.hasSuffix("/") { prefix.removeLast() }
            let matches = prefix == "/" || pagePath == prefix || pagePath.hasPrefix(prefix + "/")
            if matches, prefix.count > (best?.1 ?? -1) { best = (entry, prefix.count) }
        }
        return best?.0
    }
}
