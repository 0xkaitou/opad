import Foundation
import CryptoKit

// Two-way portability between OPad and an Omarchy 4.6 host (or an older 3.x one). Pure and platform-neutral: the app
// moves the bytes over SFTP / SSH and into the share sheet; everything here only decides paths and file contents.

/// Where an Omarchy host keeps the files OPad reads and writes. 4.6 moved the current theme to `~/.local/state`; 3.x
/// hosts still have it under `~/.config`, so every "current" read tries 4.6 first and falls back.
enum OmarchyHostPaths {
    static let current46 = "~/.local/state/omarchy/current"
    static let current3x = "~/.config/omarchy/current"
    static let shellJSON = "~/.config/omarchy/shell.json"
    static let userThemes = "~/.config/omarchy/themes"
    static let applications = "~/.local/share/applications"
    static let notes = "~/Notes"

    /// colors.toml to try, in order. A custom path set on the host wins alone; the stock 3.x path (what older
    /// configs saved as the default) counts as "not customised".
    static func colorsCandidates(custom: String?) -> [String] {
        candidates(custom: custom, file: "theme/colors.toml")
    }
    static func backgroundCandidates(custom: String?) -> [String] {
        candidates(custom: custom, file: "background")
    }
    static var themeNameCandidates: [String] { [current46 + "/theme.name", current3x + "/theme.name"] }

    private static func candidates(custom: String?, file: String) -> [String] {
        let stock = [current46 + "/" + file, current3x + "/" + file]
        if let custom = custom?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty, !stock.contains(custom) {
            return [custom]
        }
        return stock
    }

    /// An SFTP path: a leading `~/` is relative to the login folder, where the SFTP subsystem starts.
    static func sftp(_ path: String) -> String { path.hasPrefix("~/") ? String(path.dropFirst(2)) : path }

    static func themeDirectory(_ slug: String) -> String { userThemes + "/" + slug }

    /// Omarchy theme folder names: lowercase words joined by hyphens ("Tokyo Night" → "tokyo-night").
    static func themeSlug(_ name: String) -> String { slug(name, fallback: "opad-theme") }

    /// Lowercase ASCII words joined by hyphens; `fallback` when nothing is left.
    static func slug(_ name: String, fallback: String) -> String {
        var out = ""
        var pendingHyphen = false
        for scalar in name.lowercased().unicodeScalars {
            if scalar.isASCII, CharacterSet.alphanumerics.contains(scalar) {
                if pendingHyphen && !out.isEmpty { out.append("-") }
                pendingHyphen = false
                out.unicodeScalars.append(scalar)
            } else {
                pendingHyphen = true
            }
        }
        return out.isEmpty ? fallback : out
    }

    /// The host folder name for an OPad theme: a stock theme keeps its own folder name, anything else its slugged name.
    static func hostSlug(themeID: String, name: String) -> String {
        if themeID.hasPrefix("builtin:") { return themeSlug(String(themeID.dropFirst("builtin:".count))) }
        return themeSlug(name)
    }

    /// An SSH exec runs without a login session: no Omarchy bin on PATH, no Wayland or Hyprland socket. This finds them
    /// the way the desktop session sets them, and keeps any value that is already there.
    static let environmentPrelude = """
    export OMARCHY_PATH="${OMARCHY_PATH:-$([ -d "$HOME/.local/share/omarchy" ] && printf %s "$HOME/.local/share/omarchy" || printf %s /usr/share/omarchy)}"
    export XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"
    export PATH="$OMARCHY_PATH/bin:/usr/local/bin:/usr/bin:$PATH"
    if [ -z "${WAYLAND_DISPLAY:-}" ]; then
      for s in "$XDG_RUNTIME_DIR"/wayland-*; do
        case "$s" in *.lock) continue ;; esac
        [ -S "$s" ] && { export WAYLAND_DISPLAY="${s##*/}"; break; }
      done
    fi
    if [ -z "${HYPRLAND_INSTANCE_SIGNATURE:-}" ]; then
      for d in "$XDG_RUNTIME_DIR"/hypr/*/; do
        [ -S "${d}.socket.sock" ] && { d="${d%/}"; export HYPRLAND_INSTANCE_SIGNATURE="${d##*/}"; break; }
      done
    fi

    """

    /// `sh -c '<prelude><body>'`: one exec that works the same whatever the login shell is.
    static func hostScript(_ body: String) -> String {
        "sh -c " + RemoteDisplayCommandBuilder.shellQuote(environmentPrelude + body)
    }

    /// `omarchy-theme-set <slug>` in the session's environment.
    static func themeSetCommand(_ slug: String) -> String {
        hostScript("omarchy-theme-set " + RemoteDisplayCommandBuilder.shellQuote(themeSlug(slug)))
    }

    /// Prints `stock` when Omarchy ships the theme, `user` when it is in the user's themes, else `none`.
    static func themePresenceCommand(_ slug: String) -> String {
        let q = RemoteDisplayCommandBuilder.shellQuote(themeSlug(slug))
        return hostScript("""
        if [ -d "$OMARCHY_PATH/themes/"\(q) ]; then echo stock
        elif [ -d "$HOME/.config/omarchy/themes/"\(q) ]; then echo user
        else echo none; fi
        """)
    }

    static let webAppInstallerProbe = hostScript("command -v omarchy-webapp-install")
}

/// Where a theme already lives on the host, from `themePresenceCommand`.
enum HostThemePresence: String {
    case stock, user, none

    static func parse(_ stdout: String) -> HostThemePresence {
        HostThemePresence(rawValue: stdout.trimmingCharacters(in: .whitespacesAndNewlines)) ?? .none
    }

    /// OPad's own themes always go over; a stock or host theme only when the host does not have it, so a stock theme is
    /// never shadowed by a copy in `~/.config/omarchy/themes`.
    static func shouldPush(themeID: String, presence: HostThemePresence) -> Bool {
        if themeID.hasPrefix("user:") { return true }
        return presence == .none
    }
}

/// A host command's result judged by its exit status alone: stderr chatter on success is fine, a nonzero exit is an
/// error that carries the command's own message.
struct HostCommandFailure: LocalizedError, Equatable {
    let what: String
    let exitCode: Int
    let stderr: String

    var errorDescription: String? {
        let detail = stderr.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.suffix(3).joined(separator: " · ")
        let clipped = detail.count > 300 ? String(detail.suffix(300)) : detail
        return clipped.isEmpty ? "\(what) exited with status \(exitCode)" : "\(what) exited with status \(exitCode): \(clipped)"
    }

    static func check(_ what: String, exitCode: Int, stderr: String) throws {
        if exitCode != 0 { throw HostCommandFailure(what: what, exitCode: exitCode, stderr: stderr) }
    }
}

/// Writes an OPad palette as an Omarchy `colors.toml` that `OmarchyPalette` (and Omarchy) read back unchanged.
enum OmarchyThemeExport {
    static let namedKeys = ["accent", "cursor", "foreground", "background", "selection_foreground", "selection_background"]

    static func colorsTOML(_ palette: OmarchyPalette) -> String {
        var lines: [String] = []
        for key in namedKeys {
            if let value = palette.values[key] { lines.append("\(key) = \"\(hex(value))\"") }
        }
        lines.append("")
        // The theme's own colorN when it has them (its named background/foreground can differ from color0/color7).
        for (index, ansi) in palette.ansi.prefix(16).enumerated() {
            lines.append("color\(index) = \"\(hex(palette.values["color\(index)"] ?? ansi))\"")
        }
        return lines.joined(separator: "\n") + "\n"
    }

    static func hex(_ rgb: UInt32) -> String { String(format: "#%06x", rgb & 0xFFFFFF) }
}

extension ShellJSON {
    /// Writes OPad's bar, dock and idle settings into an existing upstream `shell.json`, keeping every key OPad does not
    /// own (plugins, `bar.layout.tray`, anything newer) exactly as it was. A missing file starts a `version: 1`
    /// document. A file that is not a JSON object is refused rather than overwritten.
    struct NotAnObject: LocalizedError {
        var errorDescription: String? { "shell.json is not a JSON object; it was left as it is." }
    }

    struct Owned: Equatable {
        var bar: BarPreferences?
        var dock: DockConfig?
        /// `lock.afterMinutes`; written as `idle.lock` seconds. Zero means never.
        var lockAfterMinutes: Int?
        /// OPad's screensaver idle (`idle.screensaver`, seconds).
        var screensaverSeconds: Int?
    }

    static func merged(into raw: Data?, _ owned: Owned) throws -> Data {
        var root: [String: Any] = [:]
        if let raw, !raw.isEmpty {
            guard let object = (try? JSONSerialization.jsonObject(with: raw)) as? [String: Any] else { throw NotAnObject() }
            root = object
        }
        if root["version"] == nil { root["version"] = 1 }

        if let bar = owned.bar {
            var b = root["bar"] as? [String: Any] ?? [:]
            if let v = bar.background { b["background"] = v }
            if let v = bar.position { b["position"] = v }
            if let layout = bar.layout { b["layout"] = mergedLayout(layout, existing: b["layout"] as? [String: Any] ?? [:]) }
            root["bar"] = b
        }

        if let dock = owned.dock {
            var d = root["dock"] as? [String: Any] ?? [:]
            if let v = dock.position { d["position"] = v }
            if let v = dock.visibility { d["visibility"] = v }
            if let pinned = dock.pinned { d["pinned"] = mergedPinned(pinned, existing: d["pinned"] as? [Any]) }
            root["dock"] = d
        }

        if owned.lockAfterMinutes != nil || owned.screensaverSeconds != nil {
            var idle = root["idle"] as? [String: Any] ?? [:]
            if let m = owned.lockAfterMinutes { idle["lock"] = max(0, m) * 60 }
            if let s = owned.screensaverSeconds { idle["screensaver"] = max(0, s) }
            root["idle"] = idle
        }
        return try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    }

    /// `bar.layout` merged module by module, never zone by zone. OPad only knows some of Omarchy's modules: every
    /// module it cannot read (`omarchy.elsewhen`, `omarchy.weather`, `omarchy.bluetooth`, …) stays verbatim in its
    /// place, and a known module keeps the host's object with every property OPad does not model (a clock's
    /// `format` / `formatAlt` / `verticalFormat`). Only the known modules follow OPad's order and membership.
    static func mergedLayout(_ layout: BarZoneLayout, existing: [String: Any]) -> [String: Any] {
        var out = existing
        // The host's own object for each known module, wherever it sat, so a module moved between zones keeps it.
        var hostEntry: [String: Any] = [:]
        for zone in BarZone.allCases {
            for entry in existing[zone.rawValue] as? [Any] ?? [] {
                if let id = BarModule.parse(entry)?.id, hostEntry[id] == nil { hostEntry[id] = entry }
            }
        }
        for zone in BarZone.allCases {
            let mine: [Any] = layout[zone].map { module in
                guard let host = hostEntry[module.id] else { return module.json }
                return overlay(module.json, on: host)
            }
            out[zone.rawValue] = mergedSlots(existing: existing[zone.rawValue] as? [Any] ?? [], mine: mine,
                                             owned: { BarModule.parse($0) != nil }, key: { BarModule.parse($0)?.id })
        }
        return out
    }

    /// OPad's form of a module laid over the host's: a bare id keeps the host's object whole; an object adds or
    /// replaces only its own keys (and drops `items` / `alwaysShow` when OPad no longer sets them).
    private static func overlay(_ mine: Any, on host: Any) -> Any {
        guard var object = host as? [String: Any] else { return mine }
        if mine is String {
            for key in ["items", "alwaysShow"] { object.removeValue(forKey: key) }
            return object
        }
        guard let mineObject = mine as? [String: Any] else { return mine }
        if mineObject["items"] == nil { object.removeValue(forKey: "items") }
        if mineObject["alwaysShow"] == nil { object.removeValue(forKey: "alwaysShow") }
        for (key, value) in mineObject { object[key] = value }
        return object
    }

    /// One list merged entry by entry. Entries OPad does not own stay exactly where they are. When OPad kept its own
    /// entries in the host's order, each stays in place, one OPad dropped goes, and a new one follows its neighbour
    /// in OPad's list. When OPad reordered them, its entries fill the slots its entries held, in OPad's order; any
    /// left over follow the last of those slots (or the end).
    static func mergedSlots(existing: [Any], mine: [Any], owned: (Any) -> Bool, key: (Any) -> String?) -> [Any] {
        let mineKeys = mine.map(key)
        let hostKeys = Set(existing.filter(owned).compactMap(key))
        let keptInHostOrder = existing.filter(owned).compactMap(key).filter { k in mineKeys.contains(k) }
        let keptInMineOrder = mineKeys.compactMap { $0 }.filter { hostKeys.contains($0) }
        var out: [Any] = []
        if !keptInHostOrder.isEmpty, keptInHostOrder == keptInMineOrder {
            // Group OPad's entries: the new ones ride with the kept entry before them (or the first kept one).
            var groups: [String: [Any]] = [:]
            var leading: [Any] = []
            var anchor: String?
            for (index, entry) in mine.enumerated() {
                if let k = mineKeys[index], hostKeys.contains(k) { anchor = k; groups[k, default: []].append(entry); continue }
                if let anchor { groups[anchor, default: []].append(entry) } else { leading.append(entry) }
            }
            var emitted = Set<String>()
            for entry in existing {
                guard owned(entry) else { out.append(entry); continue }
                guard let k = key(entry), let group = groups[k], !emitted.contains(k) else { continue }
                emitted.insert(k)
                if !leading.isEmpty { out.append(contentsOf: leading); leading = [] }
                out.append(contentsOf: group)
            }
            return out
        }
        var queue = mine[...]
        var lastOwned: Int?
        for entry in existing {
            if !owned(entry) { out.append(entry); continue }
            if let next = queue.popFirst() { out.append(next); lastOwned = out.count - 1 }
        }
        let rest = Array(queue)
        if let lastOwned { out.insert(contentsOf: rest, at: lastOwned + 1) } else { out.append(contentsOf: rest) }
        return out
    }

    /// Dock pins: OPad owns only its own tile kinds (`terminal`, `web`, …). The host's Linux apps (`folio`, `chromium`,
    /// `foot`, …) stay in place whatever OPad's list says, and a pin new in OPad is added; an entry whose id stays keeps
    /// its original form.
    private static func mergedPinned(_ ids: [String], existing: [Any]?) -> [Any] {
        func id(_ entry: Any) -> String? { (entry as? String) ?? ((entry as? [String: Any])?["id"] as? String) }
        func owned(_ entry: Any) -> Bool { id(entry).map { TileKind(rawValue: $0) != nil } ?? false }
        var byID: [String: Any] = [:]
        guard let existing, !existing.isEmpty else { return ids }
        for entry in existing { if let key = id(entry), byID[key] == nil { byID[key] = entry } }
        // OPad's own kinds in its order, plus anything newly pinned in OPad that the host does not list yet.
        let mine: [Any] = ids.filter { TileKind(rawValue: $0) != nil || byID[$0] == nil }.map { byID[$0] ?? $0 }
        return mergedSlots(existing: existing, mine: mine, owned: owned, key: id)
    }

    /// The shadowing trap: values in `omarchy-pad.json` always won, so once OPad had saved a bar or dock setting, a later
    /// edit of shell.json (on the host, pulled back) never applied again. The newer file now wins: shell.json's keys
    /// replace OPad's when shell.json was written after `omarchy-pad.json`.
    static func shellWins(shellModified: Date?, configModified: Date?) -> Bool {
        guard let shellModified else { return false }
        guard let configModified else { return true }
        return shellModified > configModified
    }

    /// `config` with every field `data` sets cleared, so `apply` then takes shell.json's value.
    static func clearingShellKeys(_ data: Data, from config: Config) -> Config {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return config }
        var out = config
        if let bar = root["bar"] as? [String: Any], out.bar != nil {
            if bar["background"] != nil { out.bar?.background = nil }
            if bar["position"] != nil { out.bar?.position = nil }
            if bar["layout"] != nil { out.bar?.layout = nil }
        }
        if let dock = root["dock"] as? [String: Any], out.dock != nil {
            if dock["position"] != nil { out.dock?.position = nil }
            if dock["visibility"] != nil { out.dock?.visibility = nil }
            if dock["autohide"] != nil { out.dock?.autohide = nil }
            if dock["pinned"] != nil { out.dock?.pinned = nil }
        }
        let idle = root["idle"] as? [String: Any]
        let lock = root["lock"] as? [String: Any]
        if out.lock != nil, idle?["lock"] != nil || lock?["afterMinutes"] != nil || lock?["minutes"] != nil || lock?["timeout"] != nil {
            out.lock?.afterMinutes = nil
        }
        return out
    }
}

/// A wallpaper's file name on the host, from its bytes: Omarchy's backgrounds are often WebP, and a `.jpg` name on
/// WebP data shows nothing in some viewers.
enum OmarchyWallpaper {
    static let baseName = "opad-background"

    static func imageExtension(_ data: Data) -> String? {
        let b = [UInt8](data.prefix(12))
        if b.starts(with: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) { return "png" }
        if b.starts(with: [0xFF, 0xD8, 0xFF]) { return "jpg" }
        if b.count >= 12, b[0..<4].elementsEqual(Array("RIFF".utf8)), b[8..<12].elementsEqual(Array("WEBP".utf8)) { return "webp" }
        if b.count >= 12, b[4..<8].elementsEqual(Array("ftyp".utf8)) {
            let brand = String(decoding: b[8..<12], as: UTF8.self)
            if ["heic", "heix", "mif1", "msf1", "hevc"].contains(brand) { return "heic" }
        }
        return nil
    }

    /// `opad-background.<type>` by the bytes, else by the source file's own image extension; nil when it is not an image.
    static func fileName(for data: Data, sourceName: String = "") -> String? {
        guard !data.isEmpty else { return nil }
        if let ext = imageExtension(data) { return baseName + "." + ext }
        let ext = (sourceName as NSString).pathExtension.lowercased()
        guard ["png", "jpg", "jpeg", "webp", "heic"].contains(ext) else { return nil }
        return baseName + "." + (ext == "jpeg" ? "jpg" : ext)
    }
}

/// An Omarchy web app launcher: `~/.local/share/applications/<Name>.desktop` running `omarchy-launch-webapp <URL>`.
struct WebAppDesktopEntry: Equatable {
    static let launcher = "omarchy-launch-webapp"
    var name: String
    var url: String
    var icon: String?

    struct Unsafe: LocalizedError {
        let reason: String
        var errorDescription: String? { reason }
    }

    /// Reads a `.desktop` file; nil unless its `[Desktop Entry]` Exec runs `omarchy-launch-webapp` with a web URL.
    static func parse(_ text: String) -> WebAppDesktopEntry? {
        var fields: [String: String] = [:]
        var inEntry = false
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            if line.hasPrefix("[") { inEntry = line == "[Desktop Entry]"; continue }
            guard inEntry, let eq = line.firstIndex(of: "=") else { continue }
            let key = line[..<eq].trimmingCharacters(in: .whitespaces)
            if fields[key] == nil { fields[key] = line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces) }
        }
        guard let exec = fields["Exec"], let name = fields["Name"], !name.isEmpty else { return nil }
        let parts = exec.split(separator: " ", maxSplits: 1).map(String.init)
        guard parts.count == 2, parts[0] == launcher || parts[0].hasSuffix("/" + launcher) else { return nil }
        var url = parts[1].trimmingCharacters(in: .whitespaces)
        if url.count >= 2, let first = url.first, first == "\"" || first == "'", url.last == first {
            url = String(url.dropFirst().dropLast())
        }
        // Desktop Entry Exec escapes a literal percent as %%.
        url = url.replacingOccurrences(of: "%%", with: "%")
        guard let parsed = URL(string: url), let scheme = parsed.scheme?.lowercased(), scheme == "https" || scheme == "http" else { return nil }
        let icon = fields["Icon"].flatMap { $0.isEmpty ? nil : $0 }
        return WebAppDesktopEntry(name: name, url: url, icon: icon)
    }

    /// The file's text, in Omarchy's own layout. Throws for values that would break the file or the Exec line.
    func serialized() throws -> String {
        try Self.checkValue(name, field: "Name")
        try Self.checkValue(icon ?? "", field: "Icon")
        guard let parsed = URL(string: url), let scheme = parsed.scheme?.lowercased(), scheme == "https" || scheme == "http",
              !url.contains(where: { $0.isWhitespace || $0 == "\"" || $0 == "'" || $0 == "`" || $0 == "$" || $0 == "\\" }) else {
            throw Unsafe(reason: "\(name): only a plain http(s) URL can go in a web app launcher")
        }
        var text = """
        [Desktop Entry]
        Version=1.0
        Name=\(name)
        Exec=\(Self.launcher) \(url.replacingOccurrences(of: "%", with: "%%"))
        Terminal=false
        Type=Application
        Icon=\(icon ?? Self.iconSlug(name))
        StartupNotify=true

        """
        if let wmClass = Self.startupWMClass(for: url) {
            text = text.replacingOccurrences(of: "StartupNotify=true\n", with: "StartupNotify=true\nStartupWMClass=\(wmClass)\n")
        }
        return text
    }

    /// The window class Chromium gives `--app=<url>`, as Omarchy 4.6 writes it: `chrome-<host>__<path>-Default`, the
    /// path's slashes as underscores, so the dock matches the running window to its launcher.
    static func startupWMClass(for url: String) -> String? {
        guard let parts = URLComponents(string: url), let host = parts.host?.lowercased(), !host.isEmpty else { return nil }
        let path = parts.percentEncodedPath.isEmpty ? "/" : parts.percentEncodedPath
        return "chrome-" + host + "_" + path.replacingOccurrences(of: "/", with: "_") + "-Default"
    }

    /// A launcher without its own icon file names a theme icon: lowercase ASCII, no path or shell characters.
    static func iconSlug(_ name: String) -> String { OmarchyHostPaths.slug(name, fallback: "web-app") }

    /// A URL as a launcher identity: scheme and host lowercased, default port, fragment and a trailing slash dropped,
    /// so `https://Chat.example.com/` and `https://chat.example.com` are the same app.
    static func normalizedURL(_ url: String) -> String {
        guard var parts = URLComponents(string: url.trimmingCharacters(in: .whitespaces)), parts.host != nil else {
            return url.trimmingCharacters(in: .whitespaces)
        }
        parts.scheme = parts.scheme?.lowercased()
        parts.host = parts.host?.lowercased()
        if (parts.scheme == "https" && parts.port == 443) || (parts.scheme == "http" && parts.port == 80) { parts.port = nil }
        parts.fragment = nil
        while parts.percentEncodedPath.hasSuffix("/") { parts.percentEncodedPath.removeLast() }
        return parts.string ?? url
    }

    /// Pull: OPad already lists this host launcher, by name or by the same URL however it is spelled
    /// (`https://Chat.example.com/` and `https://chat.example.com` are one app).
    static func alreadyListed(_ entry: WebAppDesktopEntry, in apps: [WebPreset]) -> Bool {
        let url = normalizedURL(entry.url)
        return apps.contains { $0.name == entry.name || normalizedURL($0.url) == url }
    }

    /// The apps the host does not have yet: neither a launcher with the same file name nor one for the same URL, and
    /// each URL once even when OPad lists it twice.
    static func missing(_ apps: [WebAppDesktopEntry], hostFiles: Set<String>, hostURLs: [String]) -> [WebAppDesktopEntry] {
        var seen = Set(hostURLs.map(normalizedURL))
        var files = hostFiles
        return apps.filter { app in
            guard let file = try? fileName(for: app.name), !files.contains(file), seen.insert(normalizedURL(app.url)).inserted else {
                return false
            }
            files.insert(file)
            return true
        }
    }

    /// `.desktop` launchers are executable, as Omarchy's own installer leaves them.
    static let fileMode: UInt32 = 0o755

    private static func checkValue(_ value: String, field: String) throws {
        if value.contains(where: { $0.isNewline || $0 == "\0" }) { throw Unsafe(reason: "\(field) has a line break") }
    }

    /// `<Name>.desktop`, refusing anything that could leave the applications folder.
    static func fileName(for name: String) throws -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw Unsafe(reason: "A web app needs a name") }
        guard !trimmed.contains("/"), !trimmed.contains(".."), !trimmed.hasPrefix("."), !trimmed.contains("\\"),
              !trimmed.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
            throw Unsafe(reason: "\(name): a web app name cannot contain '/', '..' or control characters")
        }
        return trimmed + ".desktop"
    }

    /// `omarchy-webapp-install <name> <url> ''`, shell-quoted. The empty icon makes the installer find the site's own
    /// icon; a guessed icon URL that 404s would make it exit 1.
    func installCommand() -> String {
        ["omarchy-webapp-install", name, url, ""].map(RemoteDisplayCommandBuilder.shellQuote).joined(separator: " ")
    }
}

/// A Sketchpad drawing as vector SVG: one path per stroke, coordinates in the canvas's points.
struct SketchStroke: Equatable {
    struct Point: Equatable { var x: Double; var y: Double; var width: Double }
    var points: [Point]
    /// sRGB components 0…1.
    var red: Double, green: Double, blue: Double, alpha: Double
}

enum SketchSVG {
    static func document(width: Double, height: Double, background: UInt32? = nil, strokes: [SketchStroke]) -> String {
        var out = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"
        out += "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"\(num(width))\" height=\"\(num(height))\" viewBox=\"0 0 \(num(width)) \(num(height))\">\n"
        if let background {
            out += "<rect width=\"100%\" height=\"100%\" fill=\"\(OmarchyThemeExport.hex(background))\"/>\n"
        }
        for stroke in strokes where !stroke.points.isEmpty {
            let color = rgbHex(stroke)
            let width = stroke.points.map(\.width).reduce(0, +) / Double(stroke.points.count)
            let opacity = stroke.alpha < 1 ? " stroke-opacity=\"\(num(max(0, stroke.alpha)))\"" : ""
            if stroke.points.count == 1, let p = stroke.points.first {
                let fillOpacity = stroke.alpha < 1 ? " fill-opacity=\"\(num(max(0, stroke.alpha)))\"" : ""
                out += "<circle cx=\"\(num(p.x))\" cy=\"\(num(p.y))\" r=\"\(num(max(p.width, 0.1) / 2))\" fill=\"\(color)\"\(fillOpacity)/>\n"
                continue
            }
            var d = "M\(num(stroke.points[0].x)) \(num(stroke.points[0].y))"
            for p in stroke.points.dropFirst() { d += " L\(num(p.x)) \(num(p.y))" }
            out += "<path d=\"\(d)\" fill=\"none\" stroke=\"\(color)\"\(opacity) stroke-width=\"\(num(max(width, 0.1)))\" stroke-linecap=\"round\" stroke-linejoin=\"round\"/>\n"
        }
        return out + "</svg>\n"
    }

    private static func rgbHex(_ s: SketchStroke) -> String {
        func byte(_ v: Double) -> UInt32 { UInt32(max(0, min(255, (v * 255).rounded()))) }
        return OmarchyThemeExport.hex(byte(s.red) << 16 | byte(s.green) << 8 | byte(s.blue))
    }

    /// Up to two decimals, no trailing zeros ("12", "12.5", "0.33").
    static func num(_ v: Double) -> String {
        let rounded = (v * 100).rounded() / 100
        if rounded == rounded.rounded() { return String(Int(rounded)) }
        var s = String(format: "%.2f", rounded)
        while s.hasSuffix("0") { s.removeLast() }
        return s
    }
}

/// The portable Omarchy bundle: a home-relative tree a user can copy onto any Omarchy machine.
enum OmarchyBundle {
    struct File: Equatable { let path: String; let data: Data }

    static func files(shellJSON: Data?, themes: [(name: String, colors: String, background: (name: String, data: Data)?)],
                      webApps: [WebAppDesktopEntry], notes: [(name: String, text: String)],
                      sketches: [(name: String, data: Data)] = [], games: [(slug: String, files: GameVibes.Game)] = []) -> [File] {
        var out: [File] = []
        if let shellJSON { out.append(File(path: ".config/omarchy/shell.json", data: shellJSON)) }
        for theme in themes {
            let dir = ".config/omarchy/themes/" + OmarchyHostPaths.themeSlug(theme.name)
            out.append(File(path: dir + "/colors.toml", data: Data(theme.colors.utf8)))
            if let bg = theme.background, let name = safeLeaf(bg.name) {
                out.append(File(path: dir + "/backgrounds/" + name, data: bg.data))
            }
        }
        for app in webApps {
            guard let file = try? WebAppDesktopEntry.fileName(for: app.name), let text = try? app.serialized() else { continue }
            out.append(File(path: ".local/share/applications/" + file, data: Data(text.utf8)))
        }
        for note in notes {
            guard let name = safeLeaf(note.name) else { continue }
            out.append(File(path: "Notes/" + name, data: Data(note.text.utf8)))
        }
        // Sketchpad SVGs, where Push puts them on the host: beside the notes, in Sketches/.
        for sketch in sketches {
            guard let name = safeLeaf(sketch.name), isSketchSVG(name) else { continue }
            out.append(File(path: "Notes/Sketches/" + name, data: sketch.data))
        }
        // Game Vibes games, where Omarchy looks for them: Games/vibes/<slug>/.
        for game in games where GameVibes.isValidSlug(game.slug) && GameVibes.isWellFormed(game.files) {
            for name in game.files.keys.sorted() {
                if let data = game.files[name] { out.append(File(path: "Games/vibes/\(game.slug)/" + name, data: data)) }
            }
        }
        return out
    }

    /// A Sketchpad export: `Sketch-<…>.svg`.
    static func isSketchSVG(_ name: String) -> Bool {
        name.hasPrefix("Sketch-") && (name as NSString).pathExtension.lowercased() == "svg"
    }

    /// A single path component, or nil for anything that would escape its folder.
    static func safeLeaf(_ name: String) -> String? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != ".", !trimmed.contains("/"), !trimmed.contains(".."), !trimmed.hasPrefix("."),
              !trimmed.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else { return nil }
        return trimmed
    }
}

/// What Omarchy Sync shows while a step runs (a bar line) and when it ends (one notification card).
enum OmarchySyncFeedback {
    static let app = "Omarchy Sync"
    static let replaceKey = "omarchy-sync"
    static let glyph = "󰓦"
    static let failureGlyph = "󰅚"
    static let noHost = "Add an SSH host in Settings first"
    /// Long enough to read a failure and its reason; a success leaves at the normal 8 s.
    static let failureTimeoutMs = 15_000

    enum Action: Equatable {
        case pull, push
        case apply(theme: String)
    }

    static func progress(_ action: Action, host: String) -> String {
        switch action {
        case .pull: return "Pulling from \(host)…"
        case .push: return "Pushing to \(host)…"
        case let .apply(theme): return "Applying \(theme) on \(host)…"
        }
    }

    static func title(_ action: Action, host: String) -> String {
        switch action {
        case .pull: return "Pulled from \(host)"
        case .push: return "Pushed to \(host)"
        case .apply: return "Applied on \(host)"
        }
    }

    static func failureTitle(_ action: Action, host: String) -> String {
        switch action {
        case .pull: return "Pull from \(host) failed"
        case .push: return "Push to \(host) failed"
        case .apply: return "Apply on \(host) failed"
        }
    }

    static func body(_ items: [String]) -> String {
        items.isEmpty ? "Everything already up to date" : items.joined(separator: " · ")
    }

    static func count(_ n: Int, _ one: String, _ many: String) -> String { "\(n) " + (n == 1 ? one : many) }
}

/// Notes sync that never loses an edit. Each note remembers the content both sides last agreed on (its base): a side
/// that still holds the base was not edited and takes the other's version; when both changed, the incoming copy lands
/// beside the note instead of over it (`<stem>-host.md` in OPad on Pull, `<stem>-ipad.md` on the host on Push).
enum OmarchyNoteSync {
    static func basesKey(host: String) -> String { "omarchySync.noteBases." + host }

    static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func stem(_ name: String) -> String {
        name.lowercased().hasSuffix(".md") ? String(name.dropLast(3)) : name
    }

    /// `My Note.md` → `My Note-ipad.md`.
    static func ipadCopyName(_ name: String) -> String { stem(name) + "-ipad.md" }

    /// The note a host `<stem>-ipad.md` is OPad's copy of (`<stem>.md`), else nil.
    static func ipadCopyOriginal(_ name: String) -> String? {
        let s = stem(name)
        guard s.lowercased().hasSuffix("-ipad"), s.count > 5 else { return nil }
        return String(s.dropLast(5)) + ".md"
    }

    enum PushTarget: Equatable {
        case skip
        /// Write OPad's note over the host's (absent, or unchanged since the last sync).
        case write
        /// Both changed: OPad's version goes beside the host's as `<stem>-ipad.md`.
        case copy(String)
    }

    static func pushTarget(name: String, local: Data, host: Data?, base: String?, hostCopy: Data?) -> PushTarget {
        guard let host else { return .write }
        if host == local { return .skip }
        if let base, digest(host) == base { return .write }
        return hostCopy == local ? .skip : .copy(ipadCopyName(name))
    }

    enum PullTarget: Equatable {
        case skip
        /// Take the host's note (new to OPad, or OPad's unchanged since the last sync).
        case write
        /// Both changed: the host's version goes beside OPad's as `<id>-host`.
        case beside
    }

    static func pullTarget(host: Data, local: Data?, base: String?, beside: Data?) -> PullTarget {
        guard let local else { return .write }
        if local == host { return .skip }
        if let base, digest(local) == base { return .write }
        return beside == host ? .skip : .beside
    }
}

/// Omarchy 4.6 Game Vibes: every user game is `~/Games/vibes/<slug>/index.html` (with an optional `icon.svg`) and loads
/// three.js offline from `../three.min.js`. OPad keeps the same tree in Documents/Games/vibes, so a pulled game plays with
/// no network and a pushed one shows up in the host's Game Vibes at once.
enum GameVibes {
    /// The launcher grid's panel name.
    static let panel = "Game Vibes"
    static let hostDirectory = "~/Games/vibes"
    static let index = "index.html"
    static let icon = "icon.svg"
    static let threeJS = "three.min.js"
    static let maxGames = 64
    static let maxFileBytes = 8 * 1024 * 1024
    /// Files in one game, counting those in its subfolders.
    static let maxFilesPerGame = 64
    /// What a game may hold: pages, scripts, styles and images, nothing that runs on the host or hides a secret.
    static let fileExtensions: Set<String> = ["html", "js", "css", "svg", "webp", "png"]
    /// Where Omarchy's packaged copy lives when it is installed as a system package.
    static let systemThreeJSDirectory = "/usr/share/omarchy/default/games/vibes"
    /// The host's Omarchy folder, where the stock three.min.js ships (`$OMARCHY_PATH/default/games/vibes/`).
    static let omarchyPathCommand = #"printf '%s' "${OMARCHY_PATH:-$HOME/.local/share/omarchy}""#
    static func omarchyThreeJSDirectory(omarchyPath: String) -> String {
        var base = omarchyPath.trimmingCharacters(in: .whitespacesAndNewlines)
        while base.count > 1, base.hasSuffix("/") { base.removeLast() }
        return base + "/default/games/vibes"
    }

    /// `^[a-z0-9][a-z0-9-]{0,63}$`: no dots, slashes, dotfiles or anything else that could leave the vibes folder.
    static func isValidSlug(_ slug: String) -> Bool {
        let bytes = Array(slug.utf8)
        guard (1...64).contains(bytes.count) else { return false }
        func alnum(_ b: UInt8) -> Bool { (b >= 0x61 && b <= 0x7a) || (b >= 0x30 && b <= 0x39) }
        return alnum(bytes[0]) && bytes.allSatisfy { alnum($0) || $0 == 0x2d }
    }

    private static func isPathName(_ name: Substring, file: Bool) -> Bool {
        let bytes = Array(name.utf8)
        guard (1...128).contains(bytes.count), !name.contains("..") else { return false }
        func alnum(_ b: UInt8) -> Bool { (b >= 0x61 && b <= 0x7a) || (b >= 0x41 && b <= 0x5a) || (b >= 0x30 && b <= 0x39) }
        guard alnum(bytes[0]), bytes.allSatisfy({ alnum($0) || $0 == 0x2d || $0 == 0x5f || (file && $0 == 0x2e) }) else { return false }
        guard file else { return true }
        guard let dot = name.lastIndex(of: ".") else { return false }
        return fileExtensions.contains(name[name.index(after: dot)...].lowercased())
    }

    /// A subfolder of a game (`scenes`): letters, digits, `-` and `_`.
    static func isSafeFolderName(_ name: String) -> Bool { isPathName(Substring(name), file: false) }

    /// A file of a game, relative to its folder: `index.html`, `solve.js` or one folder down (`scenes/candy.webp`).
    /// Letters, digits, `-`, `_` and dots between them; a page, script, style or image extension; no dotfiles, `..`,
    /// absolute paths or deeper folders.
    static func isSafeFilePath(_ path: String) -> Bool {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        switch parts.count {
        case 1: return isPathName(parts[0], file: true)
        case 2: return isPathName(parts[0], file: false) && isPathName(parts[1], file: true)
        default: return false
        }
    }

    /// Whether a game's files are all safe, within the caps, and include its page.
    static func isWellFormed(_ game: Game) -> Bool {
        game[index] != nil && game.count <= maxFilesPerGame
            && game.allSatisfy { isSafeFilePath($0.key) && $0.value.count <= maxFileBytes }
    }

    /// Where a game goes when both sides changed it: OPad's beside the host's as `<slug>-ipad`, the host's beside
    /// OPad's as `<slug>-host`. Still a valid slug, so the copy is a playable game of its own.
    static func ipadCopySlug(_ slug: String) -> String { String(slug.prefix(59)) + "-ipad" }
    static func hostCopySlug(_ slug: String) -> String { String(slug.prefix(59)) + "-host" }
    /// The game a `<slug>-ipad` / `<slug>-host` copy came from, else nil.
    static func copyOriginal(_ slug: String, suffix: String) -> String? {
        guard slug.hasSuffix(suffix), slug.count > suffix.count else { return nil }
        let original = String(slug.dropLast(suffix.count))
        return isValidSlug(original) ? original : nil
    }

    /// A game's files by path inside its folder (`index.html`, `icon.svg`, `scenes/candy.webp`).
    typealias Game = [String: Data]

    static func digest(_ game: Game) -> String {
        var text = ""
        for name in game.keys.sorted() { text += name + "\u{0}" + OmarchyNoteSync.digest(game[name] ?? Data()) + "\n" }
        return OmarchyNoteSync.digest(Data(text.utf8))
    }

    enum PushTarget: Equatable {
        case skip
        /// Write OPad's game over the host's (absent, or unchanged since the last sync).
        case write
        /// Both changed: OPad's goes beside the host's in this folder.
        case copy(String)
    }

    /// The same never-lose-an-edit rule as Notes (`OmarchyNoteSync`), for a whole game folder at a time.
    static func pushTarget(slug: String, local: Game, host: Game?, base: String?, hostCopy: Game?) -> PushTarget {
        guard let host else { return .write }
        if host == local { return .skip }
        if let base, digest(host) == base { return .write }
        return hostCopy == local ? .skip : .copy(ipadCopySlug(slug))
    }

    enum PullTarget: Equatable {
        case skip
        /// Take the host's game (new to OPad, or OPad's unchanged since the last sync).
        case write
        /// Both changed: the host's goes beside OPad's as `<slug>-host`.
        case beside
    }

    static func pullTarget(host: Game, local: Game?, base: String?, beside: Game?) -> PullTarget {
        guard let local else { return .write }
        if local == host { return .skip }
        if let base, digest(local) == base { return .write }
        return beside == host ? .skip : .beside
    }

    static func basesKey(host: String) -> String { "omarchySync.gameBases." + host }

    /// What a host folder listing says an entry is, from its own (lstat) mode bits: a symlink is neither.
    enum HostEntry: Equatable {
        case file(size: UInt64)
        case directory
        case other

        init(permissions: UInt32?, size: UInt64?) {
            switch (permissions ?? 0) & 0o170000 {
            case 0o100000: self = .file(size: size ?? UInt64.max)
            case 0o040000: self = .directory
            default: self = .other
            }
        }

        var isSyncableFile: Bool {
            if case let .file(size) = self { return size <= UInt64(GameVibes.maxFileBytes) }
            return false
        }
    }

    struct Unsafe: LocalizedError {
        let what: String
        var errorDescription: String? { "Game Vibes: \(what)" }
    }

    // MARK: OPad's own copy

    static func localDirectory(in documents: URL) -> URL {
        documents.appendingPathComponent("Games", isDirectory: true).appendingPathComponent("vibes", isDirectory: true)
    }

    /// The item's own type, never following a symlink; nil when absent.
    static func localType(_ url: URL) -> FileAttributeType? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.type] as? FileAttributeType
    }

    /// Games/ and Games/vibes/ are real folders (or not there yet), never symlinks out of Documents.
    static func localRootIsSafe(_ documents: URL) -> Bool {
        let games = documents.appendingPathComponent("Games", isDirectory: true)
        return [games, localDirectory(in: documents)].allSatisfy { localType($0) == nil || localType($0) == .typeDirectory }
    }

    /// The games OPad has: valid slug folders holding a regular index.html, sorted, at most `maxGames`.
    static func localSlugs(in documents: URL) -> [String] {
        let root = localDirectory(in: documents)
        guard localRootIsSafe(documents), let names = try? FileManager.default.contentsOfDirectory(atPath: root.path) else { return [] }
        return Array(names.filter { slug in
            isValidSlug(slug) && localType(root.appendingPathComponent(slug)) == .typeDirectory
                && localType(root.appendingPathComponent(slug).appendingPathComponent(index)) == .typeRegular
        }.sorted().prefix(maxGames))
    }

    /// One game's files: safe-named regular files in its folder and one subfolder down, none over the cap; nil
    /// without an index.html. Symlinks and anything else are left out.
    static func localGame(_ slug: String, in documents: URL) -> Game? {
        guard isValidSlug(slug), localRootIsSafe(documents) else { return nil }
        return readGame(at: localDirectory(in: documents).appendingPathComponent(slug, isDirectory: true))
    }

    /// A game folder anywhere (Documents, or the app's own stock copy), read by the same rules.
    static func readGame(at dir: URL) -> Game? {
        guard localType(dir) == .typeDirectory else { return nil }
        var game: Game = [:]
        func add(_ url: URL, _ path: String) {
            guard game.count < maxFilesPerGame, isSafeFilePath(path), localType(url) == .typeRegular,
                  let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber,
                  size.intValue <= maxFileBytes, let data = try? Data(contentsOf: url) else { return }
            game[path] = data
        }
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).sorted()
        for name in names {
            let url = dir.appendingPathComponent(name)
            switch localType(url) {
            case .typeRegular?: add(url, name)
            case .typeDirectory? where isPathName(Substring(name), file: false):
                for inner in ((try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []).sorted() {
                    add(url.appendingPathComponent(inner), name + "/" + inner)
                }
            default: continue
            }
        }
        return game[index] == nil ? nil : game
    }

    /// Writes a game into Documents/Games/vibes/<slug>/ and removes a file of it the game no longer has. Writing never
    /// follows a symlink: a link in the way is replaced, never written through.
    static func writeLocal(_ game: Game, slug: String, in documents: URL) throws {
        guard isValidSlug(slug) else { throw Unsafe(what: "“\(slug)” is not a game folder name") }
        guard isWellFormed(game) else { throw Unsafe(what: "\(slug) is not a game") }
        guard localRootIsSafe(documents) else { throw Unsafe(what: "Games/vibes is not a folder") }
        let fm = FileManager.default
        let dir = localDirectory(in: documents).appendingPathComponent(slug, isDirectory: true)
        if let type = localType(dir), type != .typeDirectory { throw Unsafe(what: "\(slug) is not a folder") }
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        // What is there now that the game doesn't have goes (only files Game Vibes syncs; anything else stays).
        let had = Set(readGame(at: dir)?.keys.map { $0 } ?? []).union(staleNames(in: dir))
        for path in had where game[path] == nil {
            let url = dir.appendingPathComponent(path)
            if localType(url) != nil { try fm.removeItem(at: url) }
        }
        for (path, data) in game {
            let url = dir.appendingPathComponent(path)
            if path.contains("/") {
                let sub = url.deletingLastPathComponent()
                if let type = localType(sub), type != .typeDirectory { try fm.removeItem(at: sub) }
                try fm.createDirectory(at: sub, withIntermediateDirectories: true)
            }
            if let type = localType(url), type != .typeRegular { try fm.removeItem(at: url) }
            try data.write(to: url, options: .atomic)
        }
        // A subfolder the game no longer uses, left empty, goes too.
        for name in (try? fm.contentsOfDirectory(atPath: dir.path)) ?? [] {
            let url = dir.appendingPathComponent(name)
            if localType(url) == .typeDirectory, (try? fm.contentsOfDirectory(atPath: url.path))?.isEmpty == true {
                try? fm.removeItem(at: url)
            }
        }
    }

    /// Safe-named files of a game folder that `readGame` leaves out (a symlink, an oversized file), so a write
    /// replaces them too.
    private static func staleNames(in dir: URL) -> [String] {
        var out: [String] = []
        for name in (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [] {
            let url = dir.appendingPathComponent(name)
            if isSafeFilePath(name) { out.append(name); continue }
            guard localType(url) == .typeDirectory, isPathName(Substring(name), file: false) else { continue }
            for inner in (try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? [] where isSafeFilePath(name + "/" + inner) {
                out.append(name + "/" + inner)
            }
        }
        return out
    }

    // MARK: Stock games

    /// The games OPad ships, in the app bundle's Games/vibes.
    static func stockDirectory(bundle: URL) -> URL {
        bundle.appendingPathComponent("Games", isDirectory: true).appendingPathComponent("vibes", isDirectory: true)
    }

    /// Each stock game's digest by slug, so Push can tell a stock game the user hasn't touched.
    static func stockDigests(bundle: URL) -> [String: String] {
        let root = stockDirectory(bundle: bundle)
        var out: [String: String] = [:]
        for slug in (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? [] where isValidSlug(slug) {
            if let game = readGame(at: root.appendingPathComponent(slug, isDirectory: true)) { out[slug] = digest(game) }
        }
        return out
    }

    static let seededKey = "gameVibes.seeded"

    /// Copies the stock games and three.min.js into Documents/Games/vibes. A game is added once: one the user changed
    /// is never written over, and one the user deleted stays deleted. A stock game still exactly as OPad seeded it
    /// takes a newer stock version. Returns the slugs written.
    @discardableResult
    static func seedStock(bundle: URL, documents: URL, defaults: UserDefaults) -> [String] {
        let stock = stockDirectory(bundle: bundle)
        guard localType(stock) == .typeDirectory, localRootIsSafe(documents) else { return [] }
        var seeded = defaults.dictionary(forKey: seededKey) as? [String: String] ?? [:]
        var written: [String] = []
        for slug in ((try? FileManager.default.contentsOfDirectory(atPath: stock.path)) ?? []).sorted() where isValidSlug(slug) {
            guard let game = readGame(at: stock.appendingPathComponent(slug, isDirectory: true)), isWellFormed(game) else { continue }
            let local = localGame(slug, in: documents)
            let stockDigest = digest(game)
            if let was = seeded[slug] {
                // Seeded before: only a copy still exactly as OPad wrote it takes a newer stock version. A deleted
                // one stays deleted; an edited one, or the user's own game by that name (""), is never touched.
                guard let local, !was.isEmpty, digest(local) == was, was != stockDigest else { continue }
            } else if local != nil {
                seeded[slug] = ""
                continue
            } else if localSlugs(in: documents).count >= maxGames {
                continue
            }
            if (try? writeLocal(game, slug: slug, in: documents)) != nil {
                seeded[slug] = stockDigest
                written.append(slug)
            }
        }
        defaults.set(seeded, forKey: seededKey)
        let three = localDirectory(in: documents).appendingPathComponent(threeJS)
        let stockThree = stock.appendingPathComponent(threeJS)
        if localType(three) == nil, localType(stockThree) == .typeRegular {
            try? FileManager.default.createDirectory(at: localDirectory(in: documents), withIntermediateDirectories: true)
            try? FileManager.default.copyItem(at: stockThree, to: three)
        }
        return written
    }

    // MARK: Theme

    /// The `#palette=` a Game Vibes game reads (Omarchy's `omarchy-theme-color --all` keys), from a theme's colours.
    /// A key the theme lacks is left out, so the game keeps its own colour for it.
    static func paletteFragment(values: [String: UInt32], light: Bool) -> String {
        var palette: [String: String] = ["mode": light ? "light" : "dark"]
        for key in ["background", "foreground", "accent", "muted", "red", "green", "yellow", "blue", "magenta", "cyan", "orange"] {
            if let rgb = values[key] { palette[key] = String(format: "#%06x", rgb & 0xFFFFFF) }
        }
        let json = (try? JSONSerialization.data(withJSONObject: palette, options: [.sortedKeys])).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
        var allowed = CharacterSet.urlFragmentAllowed
        allowed.remove(charactersIn: "#&=+")
        return "palette=" + (json.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")
    }

    /// The address that opens `slug` in a Browser tile, themed.
    static func launchAddress(_ slug: String, documents: URL, values: [String: UInt32], light: Bool) -> String? {
        guard isValidSlug(slug) else { return nil }
        let page = localDirectory(in: documents).appendingPathComponent(slug, isDirectory: true).appendingPathComponent(index)
        return page.absoluteString + "#" + paletteFragment(values: values, light: light)
    }

    /// A game's name for the launcher: `neon-swarm` → `Neon Swarm`.
    static func title(_ slug: String) -> String {
        slug.split(separator: "-").map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
    }

    /// Upstream Omarchy 4.6 interactive CRT game picker template bundled under `Resources/Games/vibes/vibes.html`.
    static let launcherTemplate = "vibes.html"

    /// Extracts `<title>…</title>` from a game's HTML, falling back to `title(slug)`.
    static func extractTitle(from html: String, slug: String) -> String {
        guard let open = html.range(of: "<title>", options: .caseInsensitive),
              let close = html.range(of: "</title>", options: .caseInsensitive, range: open.upperBound..<html.endIndex)
        else { return title(slug) }
        let raw = html[open.upperBound..<close.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
        return raw.isEmpty ? title(slug) : raw
    }

    /// Extracts `<meta name="description" content="…">` from a game's HTML, or empty when absent.
    static func extractBlurb(from html: String) -> String {
        let pattern = #"<meta[^>]+name\s*=\s*"description"[^>]+content\s*=\s*"([^"]*)"|<meta[^>]+content\s*=\s*"([^"]*)"[^>]+name\s*=\s*"description""#
        guard let rx = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let match = rx.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)) else { return "" }
        for group in 1...2 {
            if let range = Range(match.range(at: group), in: html) {
                return html[range].trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return ""
    }

    /// Writes `Documents/Games/vibes/index.html` from the bundled `vibes.html` CRT template with every local game filled in
    /// (mirroring upstream `omarchy-games-vibes-launch --url`). Returns the file URL when written.
    @discardableResult
    static func writeLauncherIndex(bundle: URL, documents: URL) -> URL? {
        guard localRootIsSafe(documents) else { return nil }
        let templateURL = stockDirectory(bundle: bundle).appendingPathComponent(launcherTemplate)
        guard localType(templateURL) == .typeRegular,
              let template = try? String(contentsOf: templateURL, encoding: .utf8),
              template.contains("/*GAMES*/[]") else { return nil }
        let root = localDirectory(in: documents)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        var entries: [[String: Any]] = []
        for slug in localSlugs(in: documents) {
            let dir = root.appendingPathComponent(slug, isDirectory: true)
            let html = (try? String(contentsOf: dir.appendingPathComponent(index), encoding: .utf8)) ?? ""
            let hasIcon = localType(dir.appendingPathComponent("icon.svg")) == .typeRegular
            entries.append([
                "name": slug,
                "title": extractTitle(from: html, slug: slug),
                "blurb": extractBlurb(from: html),
                "icon": hasIcon,
                "url": slug
            ])
        }
        guard let jsonData = try? JSONSerialization.data(withJSONObject: entries, options: [.sortedKeys]),
              let json = String(data: jsonData, encoding: .utf8) else { return nil }
        let safeJSON = json.replacingOccurrences(of: "<", with: #"\u003c"#)
        let rendered = template.replacingOccurrences(of: "/*GAMES*/[]", with: safeJSON)
        let out = root.appendingPathComponent(index)
        guard (try? Data(rendered.utf8).write(to: out, options: .atomic)) != nil else { return nil }
        return out
    }

    /// The file URL that opens the interactive Game Vibes CRT picker in a Browser tile, themed.
    static func launcherAddress(documents: URL, values: [String: UInt32], light: Bool, openSlug: String? = nil) -> String {
        let page = localDirectory(in: documents).appendingPathComponent(index)
        var fragment = paletteFragment(values: values, light: light)
        if let slug = openSlug, isValidSlug(slug) { fragment += "&open=" + slug }
        return page.absoluteString + "#" + fragment
    }

    // MARK: Playing offline

    /// The folder a game page may read: Games/vibes, so `../three.min.js` loads, and never Documents itself (Notes,
    /// keys and config stay out of a game's reach).
    static func readAccessURL(documents: URL) -> URL { localDirectory(in: documents) }

    /// WebKit content rules for a game's tile: every `file:` load is blocked except under Games/vibes. A second fence
    /// behind `allowingReadAccessTo`, so a page can't reach Documents even where the sandbox is looser.
    static func contentRules(documents: URL) -> String {
        let root = readAccessURL(documents: documents).absoluteString
        let prefix = root.hasSuffix("/") ? root : root + "/"
        let specials = Set(#"\.*+?()[]{}|^$"#)
        let escaped = prefix.map { specials.contains($0) ? "\\" + String($0) : String($0) }.joined()
        let rules: [[String: Any]] = [
            ["trigger": ["url-filter": "^file:"], "action": ["type": "block"]],
            ["trigger": ["url-filter": "^" + escaped], "action": ["type": "ignore-previous-rules"]],
        ]
        let data = (try? JSONSerialization.data(withJSONObject: rules, options: [.sortedKeys])) ?? Data("[]".utf8)
        return String(decoding: data, as: UTF8.self)
    }

    /// The game or CRT picker page a Browser tile may open for `address`: either `Games/vibes/index.html` (the
    /// interactive Game Vibes launcher) or `Games/vibes/<slug>/index.html`, rebuilt under this install's Documents
    /// (the app's folder moves between installs). Nil for anything else.
    static func playableURL(_ address: String, documents: URL) -> URL? {
        guard let url = URL(string: address), url.isFileURL, localRootIsSafe(documents) else { return nil }
        let comps = url.standardizedFileURL.pathComponents
        let page: URL
        if comps.count >= 3, Array(comps.suffix(3)) == ["Games", "vibes", index] {
            let candidate = localDirectory(in: documents).appendingPathComponent(index)
            guard localType(candidate) == .typeRegular else { return nil }
            page = candidate
        } else {
            let tail = Array(comps.suffix(4))
            guard tail.count == 4, tail[0] == "Games", tail[1] == "vibes", isValidSlug(tail[2]), tail[3] == index else {
                return nil
            }
            let dir = localDirectory(in: documents).appendingPathComponent(tail[2], isDirectory: true)
            let candidate = dir.appendingPathComponent(index)
            guard localType(dir) == .typeDirectory, localType(candidate) == .typeRegular else { return nil }
            page = candidate
        }
        // The game's own launch parameters (`#palette=…`, `#seed=1`, `&open=…`) come along.
        guard let fragment = url.fragment(percentEncoded: true), !fragment.isEmpty,
              var parts = URLComponents(url: page, resolvingAgainstBaseURL: false) else { return page }
        parts.percentEncodedFragment = fragment
        return parts.url ?? page
    }

    /// A navigation inside a playing game may go only to another game page, at exactly its own path.
    static func isPlayable(_ url: URL, documents: URL) -> Bool {
        guard let page = playableURL(url.absoluteString, documents: documents) else { return false }
        return page.standardizedFileURL.path == url.standardizedFileURL.path
    }
}
