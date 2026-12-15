import SwiftUI
import Foundation
import Citadel
import NIOCore
import PencilKit
import UIKit

/// Settings › Omarchy Sync: OPad and an Omarchy host share one theme, one shell.json, one set of web app
/// launchers, one Notes folder and the same Game Vibes games (~/Games/vibes). Pull brings the host's into OPad, Push sends OPad's to the host, Apply runs
/// `omarchy-theme-set` there, and the portable bundle is the same tree as files for any Omarchy machine.
/// Nothing runs in the background: each button is one SFTP session over the host's existing SSH sign-in.
@MainActor final class OmarchySync: ObservableObject {
    static let hostPreferenceKey = "omarchySync.host"
    static let notesPathPreferenceKey = "omarchySync.notesPath"

    @Published private(set) var busy = false
    @Published private(set) var status = ""

    private weak var wm: WindowManager?
    /// Where each note's last synced content is kept (`OmarchyNoteSync`).
    var defaults: UserDefaults = .standard
    init(wm: WindowManager) { self.wm = wm }

    /// The chosen host, else the first configured one.
    var host: Host? {
        let hosts = wm?.config.hosts ?? []
        let chosen = UserDefaults.standard.string(forKey: Self.hostPreferenceKey)
        return hosts.first { $0.id == chosen } ?? hosts.first
    }
    private var hostNotes: String {
        let raw = UserDefaults.standard.string(forKey: Self.notesPathPreferenceKey)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return raw.isEmpty ? OmarchyHostPaths.notes : raw
    }

    // MARK: Actions

    func perform(_ step: OmarchySyncStep) {
        switch step {
        case .pull: pull()
        case .push: push()
        case .applyTheme: applyThemeOnHost()
        case .exportBundle: shareBundle()
        }
    }
    /// Exports the portable bundle folder into Documents and opens it in Files (zero Apple sheets).
    func shareBundle() {
        do {
            let bundleURL = try exportBundle()
            let folderName = bundleURL.deletingLastPathComponent().lastPathComponent
            status = "Exported bundle to \(bundleURL.lastPathComponent)"
            wm?.notice = status
            _ = wm?.open(.files, folderName == "Documents" ? "" : folderName, overflow: true)
        } catch {
            status = "Export failed: \(error.localizedDescription)"
            wm?.notice = status
        }
    }

    func pull() { run(.pull) { try await self.pull(sftp: $0, ssh: $1) } }
    func push() { run(.push) { try await self.push(sftp: $0, ssh: $1) } }
    func applyThemeOnHost() {
        guard let wm else { return }
        let theme = wm.theme
        run(.apply(theme: theme.name)) { sftp, ssh in
            let slug = try await self.pushTheme(theme, sftp: sftp, ssh: ssh)
            try await Self.hostRun(ssh, OmarchyHostPaths.themeSetCommand(slug), what: "omarchy-theme-set")
            return ["theme \(theme.name)"]
        }
    }

    typealias Work = (SFTPClient, SSHClient) async throws -> [String]
    /// Opens the host's SSH and SFTP for one step and runs it. Tests put a stand-in here.
    var session: (Host, WindowManager, @escaping Work) async throws -> [String] = OmarchySync.liveSession
    /// The step in flight, for tests to wait on.
    private(set) var task: Task<Void, Never>?

    static func liveSession(_ host: Host, _ wm: WindowManager, _ work: @escaping Work) async throws -> [String] {
        let backend = SFTPFilesBackend(host: host, wm: wm)
        defer { backend.close() }
        let ssh = try await backend.sshClient()
        let sftp = try await ssh.openSFTP()
        defer { Task { try? await sftp.close() } }
        return try await work(sftp, ssh)
    }

    /// One step: its progress in the bar from the first moment (from the menu as from Settings), then one Omarchy Sync
    /// card with what changed, or with why it failed. With no host it says so and opens Settings.
    private func run(_ action: OmarchySyncFeedback.Action, _ work: @escaping Work) {
        guard !busy, let wm else { return }
        guard let host else {
            status = OmarchySyncFeedback.noHost
            wm.notice = OmarchySyncFeedback.noHost
            wm.run("Settings / Hosts")
            return
        }
        busy = true
        let progress = OmarchySyncFeedback.progress(action, host: host.name)
        status = progress
        wm.notice = progress
        task = Task { @MainActor in
            defer {
                self.busy = false
                if wm.notice == progress { wm.notice = "" }
            }
            var card = ToastNotification(title: "", app: OmarchySyncFeedback.app, urgency: .normal)
            card.replaceKey = OmarchySyncFeedback.replaceKey
            card.source = OmarchySyncFeedback.replaceKey
            do {
                let items = try await self.session(host, wm, work)
                card.title = OmarchySyncFeedback.title(action, host: host.name)
                card.body = OmarchySyncFeedback.body(items)
                card.kind = .confirmation
                card.glyph = OmarchySyncFeedback.glyph
                self.status = card.title + " · " + (card.body ?? "")
            } catch {
                card.title = OmarchySyncFeedback.failureTitle(action, host: host.name)
                card.body = error.localizedDescription
                card.kind = .error
                card.glyph = OmarchySyncFeedback.failureGlyph
                card.timeoutMs = OmarchySyncFeedback.failureTimeoutMs
                self.status = card.title + ": " + error.localizedDescription
            }
            card.createdAt = Date()
            wm.notifications.deliver(card)
        }
    }

    // MARK: Pull

    private func pull(sftp: SFTPClient, ssh: SSHClient) async throws -> [String] {
        guard let wm, let host else { return [] }
        var done: [String] = []

        // The active theme (4.6 path first, 3.x fallback) and the user's own themes.
        let colors = try? await RemoteFiles.firstExisting(OmarchyHostPaths.colorsCandidates(custom: host.colorsPath), in: sftp)
        if let (path, _) = colors, let text = try? await readText(path, sftp: sftp, limit: 256 * 1024) {
            let name = await themeName(sftp: sftp) ?? "host-current"
            var wallpaper: Data?
            if let (bg, _) = try? await RemoteFiles.firstExisting(OmarchyHostPaths.backgroundCandidates(custom: host.backgroundPath), in: sftp) {
                wallpaper = try? await read(bg, sftp: sftp, limit: 20 * 1024 * 1024)
            }
            if (try? storeTheme(name: name, colors: text, wallpaper: wallpaper)) != nil { done.append("theme \(name)") }
        }
        var themes = 0
        for folder in await listNames(OmarchyHostPaths.sftp(OmarchyHostPaths.userThemes), sftp: sftp).prefix(64) {
            guard let leaf = OmarchyBundle.safeLeaf(folder),
                  let text = try? await readText(OmarchyHostPaths.sftp(OmarchyHostPaths.themeDirectory(leaf)) + "/colors.toml",
                                                 sftp: sftp, limit: 256 * 1024),
                  (try? storeTheme(name: leaf, colors: text, wallpaper: nil)) != nil else { continue }
            themes += 1
        }
        if themes > 0 { done.append(OmarchySyncFeedback.count(themes, "user theme", "user themes")) }
        Theme.refresh()

        // shell.json: written locally, then read with the newer-file rule so the host's edits apply.
        if let data = try? await read(OmarchyHostPaths.sftp(OmarchyHostPaths.shellJSON), sftp: sftp, limit: 1024 * 1024),
           (try? JSONSerialization.jsonObject(with: data)) is [String: Any] {
            try data.write(to: wm.documents.appendingPathComponent(ShellJSON.fileName), options: .atomic)
            wm.reloadConfigFromDisk()
            if Self.importScreensaver(from: data) { wm.screensaver.reloadPreference() }
            done.append("shell.json")
        }

        // Web app launchers the host has and OPad does not.
        var added = 0
        let appsDir = OmarchyHostPaths.sftp(OmarchyHostPaths.applications)
        var apps = wm.config.webApps ?? []
        for file in await listNames(appsDir, sftp: sftp) where file.hasSuffix(".desktop") {
            guard let text = try? await readText(appsDir + "/" + file, sftp: sftp, limit: 64 * 1024),
                  let entry = WebAppDesktopEntry.parse(text),
                  !WebAppDesktopEntry.alreadyListed(entry, in: apps) else { continue }
            apps.append(WebPreset(name: entry.name, url: entry.url))
            added += 1
        }
        if added > 0 {
            wm.config.webApps = apps
            try wm.saveConfig()
            done.append(OmarchySyncFeedback.count(added, "web app", "web apps"))
        }

        // Notes: new ones come in, and a host edit replaces a note OPad left alone since the last sync; when both
        // changed, the host's lands beside OPad's, never over it.
        let remoteNotes = OmarchyHostPaths.sftp(hostNotes)
        let io = NoteIO(list: { await self.listNames(remoteNotes, sftp: sftp) },
                        read: { try? await self.read(remoteNotes + "/" + $0, sftp: sftp, limit: 2 * 1024 * 1024) },
                        write: { try await self.writeAtomically($0, to: remoteNotes + "/" + $1, sftp: sftp) })
        let notes = try await Self.pullNotes(io: io, documents: wm.documents, host: host.id, defaults: defaults)
        if notes.written > 0 { done.append(OmarchySyncFeedback.count(notes.written, "note", "notes")) }
        if notes.beside > 0 { done.append(OmarchySyncFeedback.count(notes.beside, "note kept beside yours (-host)", "notes kept beside yours (-host)")) }

        // Game Vibes games, and three.min.js beside them so they play offline.
        let games = try await Self.pullGames(io: gameIO(sftp: sftp, ssh: ssh), documents: wm.documents, host: host.id, defaults: defaults)
        done += Self.gameItems(written: games.written, kept: games.beside, keptSuffix: "-host", three: games.three)
        return done
    }

    /// What a games step changed, for the Omarchy Sync card.
    static func gameItems(written: Int, kept: Int, keptSuffix: String, three: Bool) -> [String] {
        var items: [String] = []
        if written > 0 { items.append(OmarchySyncFeedback.count(written, "game", "games")) }
        if kept > 0 { items.append(OmarchySyncFeedback.count(kept, "game kept beside (\(keptSuffix))", "games kept beside (\(keptSuffix))")) }
        if three { items.append("three.js") }
        return items
    }

    // MARK: Game Vibes

    /// The host side of ~/Games/vibes, as Pull and Push use it. Paths are SFTP paths (relative to the login folder,
    /// or absolute for the stock three.min.js).
    struct GameIO {
        /// A folder's entries by name, typed from the listing's own mode bits (a symlink is `.other`).
        var list: (String) async -> [String: GameVibes.HostEntry]
        /// A file's bytes, or nil when it can't be read.
        var read: (String) async -> Data?
        /// Writes a file, making its folder first.
        var write: (Data, String) async throws -> Void
        var remove: (String) async throws -> Void
        /// `$OMARCHY_PATH` on the host (its default when unset).
        var omarchyPath: () async -> String?
    }

    static let hostGamesDirectory = OmarchyHostPaths.sftp(GameVibes.hostDirectory)
    /// A host file that is there but can't be synced (a symlink, a folder, too large): it still counts as the host's.
    private static let unreadable = Data("\u{0}opad-unreadable".utf8)

    /// The host's game in `slug`: its safe-named files there and one subfolder down; nil when it has none. A file
    /// that can't be synced (a symlink at a game file's name, one over 8 MB) still counts, as `unreadable`.
    private static func hostGame(_ slug: String, io: GameIO) async -> GameVibes.Game? {
        let dir = hostGamesDirectory + "/" + slug
        var game: GameVibes.Game = [:]
        func add(_ path: String, _ entry: GameVibes.HostEntry) async {
            guard GameVibes.isSafeFilePath(path), game.count < GameVibes.maxFilesPerGame else { return }
            if entry.isSyncableFile, let data = await io.read(dir + "/" + path), data.count <= GameVibes.maxFileBytes {
                game[path] = data
            } else {
                game[path] = unreadable
            }
        }
        for (name, entry) in await io.list(dir).sorted(by: { $0.key < $1.key }) {
            if entry == .directory {
                guard GameVibes.isSafeFolderName(name) else { continue }
                for (inner, innerEntry) in await io.list(dir + "/" + name).sorted(by: { $0.key < $1.key }) {
                    await add(name + "/" + inner, innerEntry)
                }
            } else {
                await add(name, entry)
            }
        }
        return game.isEmpty ? nil : game
    }

    /// A regular file in a host folder, or nil.
    private static func hostFile(_ dir: String, _ name: String, io: GameIO) async -> Data? {
        guard (await io.list(dir))[name]?.isSyncableFile == true, let data = await io.read(dir + "/" + name),
              data.count <= GameVibes.maxFileBytes else { return nil }
        return data
    }

    /// The host's three.min.js: ~/Games/vibes first, then the copy Omarchy ships ($OMARCHY_PATH, then /usr/share).
    private static func hostThreeJS(io: GameIO) async -> Data? {
        if let data = await hostFile(hostGamesDirectory, GameVibes.threeJS, io: io) { return data }
        if let omarchy = await io.omarchyPath(), !omarchy.isEmpty,
           let data = await hostFile(GameVibes.omarchyThreeJSDirectory(omarchyPath: omarchy), GameVibes.threeJS, io: io) {
            return data
        }
        return await hostFile(GameVibes.systemThreeJSDirectory, GameVibes.threeJS, io: io)
    }

    /// The host's games into Documents/Games/vibes. A game OPad left alone since the last sync takes the host's edit;
    /// when both changed, the host's lands beside OPad's as `<slug>-host`. three.min.js comes along when OPad lacks it.
    static func pullGames(io: GameIO, documents: URL, host: String, defaults: UserDefaults) async throws -> (written: Int, beside: Int, three: Bool) {
        var bases = defaults.dictionary(forKey: GameVibes.basesKey(host: host)) as? [String: String] ?? [:]
        defer { defaults.set(bases, forKey: GameVibes.basesKey(host: host)) }
        let slugs = (await io.list(hostGamesDirectory)).filter { $0.value == .directory && GameVibes.isValidSlug($0.key) }
            .keys.sorted().prefix(GameVibes.maxGames)
        var written = 0, beside = 0
        for slug in slugs {
            guard let game = await hostGame(slug, io: io), GameVibes.isWellFormed(game),
                  !game.values.contains(unreadable) else { continue }
            // OPad's own copy from an earlier Push, still the same as OPad's game: nothing new.
            if let original = GameVibes.copyOriginal(slug, suffix: "-ipad"), GameVibes.localGame(original, in: documents) == game { continue }
            let local = GameVibes.localGame(slug, in: documents)
            let besideSlug = GameVibes.hostCopySlug(slug)
            switch GameVibes.pullTarget(host: game, local: local, base: bases[slug], beside: GameVibes.localGame(besideSlug, in: documents)) {
            case .skip:
                if local == game { bases[slug] = GameVibes.digest(game) }
            case .write:
                if local == nil, GameVibes.localSlugs(in: documents).count >= GameVibes.maxGames { continue }
                try GameVibes.writeLocal(game, slug: slug, in: documents)
                bases[slug] = GameVibes.digest(game)
                written += 1
            case .beside:
                try GameVibes.writeLocal(game, slug: besideSlug, in: documents)
                beside += 1
            }
        }
        var three = false
        let localThree = GameVibes.localDirectory(in: documents).appendingPathComponent(GameVibes.threeJS)
        if !GameVibes.localSlugs(in: documents).isEmpty, GameVibes.localType(localThree) == nil, let data = await hostThreeJS(io: io) {
            try data.write(to: localThree, options: .atomic)
            three = true
        }
        return (written, beside, three)
    }

    /// OPad's games into ~/Games/vibes. A host game changed since the last sync is never written over: OPad's goes
    /// beside it as `<slug>-ipad`. three.min.js is put there too when the host lacks it, so the games run at once.
    /// A stock game OPad ships, still unchanged (`stock`: digests by slug), stays here: the host has Omarchy's own.
    static func pushGames(documents: URL, io: GameIO, host: String, defaults: UserDefaults,
                          stock: [String: String] = [:]) async throws -> (written: Int, copies: Int, three: Bool) {
        var bases = defaults.dictionary(forKey: GameVibes.basesKey(host: host)) as? [String: String] ?? [:]
        defer { defaults.set(bases, forKey: GameVibes.basesKey(host: host)) }
        let slugs = GameVibes.localSlugs(in: documents)
        guard !slugs.isEmpty else { return (0, 0, false) }
        let root = await io.list(hostGamesDirectory)
        func present(_ slug: String) -> Bool { root[slug] != nil }
        var written = 0, copies = 0
        for slug in slugs {
            guard let local = GameVibes.localGame(slug, in: documents), GameVibes.isWellFormed(local) else { continue }
            if let digest = stock[slug], GameVibes.digest(local) == digest { continue }
            // A host folder by that name that is not a real folder (a symlink, a file) is never written into.
            if let entry = root[slug], entry != .directory { continue }
            let hostGame = present(slug) ? await Self.hostGame(slug, io: io) : nil
            // The host's own game, kept here as `<slug>-host` by an earlier Pull: it is already on the host.
            if let original = GameVibes.copyOriginal(slug, suffix: "-host"), present(original),
               await Self.hostGame(original, io: io) == local { continue }
            let copySlug = GameVibes.ipadCopySlug(slug)
            let hostCopy = present(copySlug) ? await Self.hostGame(copySlug, io: io) : nil
            switch GameVibes.pushTarget(slug: slug, local: local, host: hostGame, base: bases[slug], hostCopy: hostCopy) {
            case .skip:
                if hostGame == local { bases[slug] = GameVibes.digest(local) }
            case .write:
                try await writeHostGame(local, slug: slug, io: io, hostHad: hostGame ?? [:])
                bases[slug] = GameVibes.digest(local)
                written += 1
            case let .copy(copy):
                if let entry = root[copy], entry != .directory { continue }
                try await writeHostGame(local, slug: copy, io: io, hostHad: hostCopy ?? [:])
                copies += 1
            }
        }
        var three = false
        if root[GameVibes.threeJS] == nil {
            var data = await hostThreeJS(io: io)
            if data == nil {
                let local = GameVibes.localDirectory(in: documents).appendingPathComponent(GameVibes.threeJS)
                if GameVibes.localType(local) == .typeRegular, let bytes = try? Data(contentsOf: local), bytes.count <= GameVibes.maxFileBytes { data = bytes }
            }
            if let data {
                try await io.write(data, hostGamesDirectory + "/" + GameVibes.threeJS)
                three = true
            }
        }
        return (written, copies, three)
    }

    /// One game folder on the host; a file of it the game no longer has is removed (it was OPad's, unchanged since).
    private static func writeHostGame(_ game: GameVibes.Game, slug: String, io: GameIO, hostHad: GameVibes.Game) async throws {
        let dir = hostGamesDirectory + "/" + slug
        for name in game.keys.sorted() { try await io.write(game[name]!, dir + "/" + name) }
        for (name, data) in hostHad where game[name] == nil && data != unreadable { try await io.remove(dir + "/" + name) }
    }

    /// ~/Games/vibes over this step's SFTP session.
    private func gameIO(sftp: SFTPClient, ssh: SSHClient) -> GameIO {
        GameIO(list: { path in
                   guard let names = try? await sftp.listDirectory(atPath: path) else { return [:] }
                   var out: [String: GameVibes.HostEntry] = [:]
                   for c in names.flatMap(\.components) where c.filename != "." && c.filename != ".." {
                       out[c.filename] = GameVibes.HostEntry(permissions: c.attributes.permissions, size: c.attributes.size)
                   }
                   return out
               },
               read: { try? await self.read($0, sftp: sftp, limit: GameVibes.maxFileBytes) },
               write: { data, path in
                   try await self.makeDirectories((path as NSString).deletingLastPathComponent, sftp: sftp)
                   try await self.writeAtomically(data, to: path, sftp: sftp)
               },
               remove: { try await sftp.remove(at: $0) },
               omarchyPath: {
                   let out = try? await Self.hostRun(ssh, GameVibes.omarchyPathCommand, what: "OMARCHY_PATH")
                   let path = out?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                   return path.isEmpty ? nil : path
               })
    }

    /// The host side of the notes folder, as Pull and Push use it.
    struct NoteIO {
        var list: () async -> [String]
        /// The file's bytes, or nil when it is not there (or too large to sync).
        var read: (String) async -> Data?
        var write: (Data, String) async throws -> Void
    }

    static func pullNotes(io: NoteIO, documents: URL, host: String, defaults: UserDefaults) async throws -> (written: Int, beside: Int) {
        var bases = defaults.dictionary(forKey: OmarchyNoteSync.basesKey(host: host)) as? [String: String] ?? [:]
        defer { defaults.set(bases, forKey: OmarchyNoteSync.basesKey(host: host)) }
        try FileManager.default.createDirectory(at: NotesStore.directory(in: documents), withIntermediateDirectories: true)
        var written = 0, beside = 0
        for file in await io.list().prefix(500) where file.lowercased().hasSuffix(".md") {
            guard OmarchyBundle.safeLeaf(file) != nil, let data = await io.read(file),
                  String(data: data, encoding: .utf8) != nil else { continue }
            let target = NotesStore.url(for: file, in: documents)
            // OPad's own conflict copy from an earlier Push, still the same as OPad's note: nothing new.
            if let original = OmarchyNoteSync.ipadCopyOriginal(file),
               (try? Data(contentsOf: NotesStore.url(for: original, in: documents))) == data { continue }
            let besideURL = NotesStore.url(for: NotesStore.sanitizedID(file) + "-host", in: documents)
            switch OmarchyNoteSync.pullTarget(host: data, local: try? Data(contentsOf: target), base: bases[file],
                                              beside: try? Data(contentsOf: besideURL)) {
            case .skip:
                if (try? Data(contentsOf: target)) == data { bases[file] = OmarchyNoteSync.digest(data) }
            case .write:
                try data.write(to: target, options: [.atomic, .completeFileProtection])
                bases[file] = OmarchyNoteSync.digest(data)
                written += 1
            case .beside:
                try data.write(to: besideURL, options: [.atomic, .completeFileProtection])
                beside += 1
            }
        }
        return (written, beside)
    }

    private func themeName(sftp: SFTPClient) async -> String? {
        for path in OmarchyHostPaths.themeNameCandidates {
            if let text = try? await readText(OmarchyHostPaths.sftp(path), sftp: sftp, limit: 4096) {
                let name = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !name.isEmpty, !name.contains("\n") { return name }
            }
        }
        return nil
    }

    /// Documents/Themes/<slug>/colors.toml (+ the wallpaper as `background`), checked before it is written.
    func storeTheme(name: String, colors: String, wallpaper: Data?) throws {
        _ = try OmarchyPalette(colors)
        guard let wm else { return }
        let dir = wm.documents.appendingPathComponent("Themes", isDirectory: true)
            .appendingPathComponent(OmarchyHostPaths.themeSlug(name), isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data(colors.utf8).write(to: dir.appendingPathComponent("colors.toml"), options: .atomic)
        if let wallpaper { try wallpaper.write(to: dir.appendingPathComponent("background"), options: .atomic) }
    }

    // MARK: Push

    private func push(sftp: SFTPClient, ssh: SSHClient) async throws -> [String] {
        guard let wm, let host else { return [] }
        var done: [String] = []

        // shell.json: OPad's keys merged into the host's file, written locally too, swapped in atomically.
        let remoteShell = OmarchyHostPaths.sftp(OmarchyHostPaths.shellJSON)
        let existing = try? await read(remoteShell, sftp: sftp, limit: 1024 * 1024)
        let merged = try ShellJSON.merged(into: existing, owned)
        try await writeAtomically(merged, to: remoteShell, sftp: sftp)
        let local = wm.documents.appendingPathComponent(ShellJSON.fileName)
        let localMerged = try ShellJSON.merged(into: try? Data(contentsOf: local), owned)
        try localMerged.write(to: local, options: .atomic)
        done.append("shell.json")

        // The current theme into ~/.config/omarchy/themes/<slug>/.
        let theme = wm.theme
        _ = try await pushTheme(theme, sftp: sftp, ssh: ssh)
        done.append("theme \(theme.name)")

        // Web apps the host does not have yet: its installer when present, else the launcher file itself.
        let appsDir = OmarchyHostPaths.sftp(OmarchyHostPaths.applications)
        try await makeDirectories(appsDir, sftp: sftp)
        let present = await listNames(appsDir, sftp: sftp)
        var hostURLs: [String] = []
        for file in present.prefix(500) where file.hasSuffix(".desktop") {
            if let text = try? await readText(appsDir + "/" + file, sftp: sftp, limit: 64 * 1024),
               let entry = WebAppDesktopEntry.parse(text) { hostURLs.append(entry.url) }
        }
        let wanted = (wm.config.webApps ?? []).map { WebAppDesktopEntry(name: $0.name, url: $0.url, icon: nil) }
        let missing = WebAppDesktopEntry.missing(wanted, hostFiles: Set(present), hostURLs: hostURLs)
        let installer = missing.isEmpty ? false
            : (try? await Self.hostRun(ssh, OmarchyHostPaths.webAppInstallerProbe, what: "omarchy-webapp-install")) != nil
        var apps = 0
        for entry in missing {
            guard let file = try? WebAppDesktopEntry.fileName(for: entry.name), let text = try? entry.serialized() else { continue }
            var installed = false
            if installer {
                installed = (try? await Self.hostRun(ssh, OmarchyHostPaths.hostScript(entry.installCommand()),
                                                     what: "omarchy-webapp-install")) != nil
            }
            if !installed {
                let path = appsDir + "/" + file
                try await writeAtomically(Data(text.utf8), to: path, sftp: sftp, mode: WebAppDesktopEntry.fileMode)
                // The create mode can be narrowed by the server's umask; make sure the launcher ends up executable.
                try? await Self.hostRun(ssh, "chmod 0755 \"$HOME\"/" + RemoteDisplayCommandBuilder.shellQuote(path), what: "chmod")
            }
            apps += 1
        }
        if apps > 0 { done.append(OmarchySyncFeedback.count(apps, "web app", "web apps")) }

        // Notes, and Sketchpad SVGs beside them in Sketches/.
        let remoteNotes = OmarchyHostPaths.sftp(hostNotes)
        try await makeDirectories(remoteNotes, sftp: sftp)
        let io = NoteIO(list: { await self.listNames(remoteNotes, sftp: sftp) },
                        read: { try? await self.read(remoteNotes + "/" + $0, sftp: sftp, limit: 2 * 1024 * 1024) },
                        write: { try await self.writeAtomically($0, to: remoteNotes + "/" + $1, sftp: sftp) })
        let notes = try await Self.pushNotes(NotesStore.list(in: wm.documents), io: io, host: host.id, defaults: defaults)
        if notes.written > 0 { done.append(OmarchySyncFeedback.count(notes.written, "note", "notes")) }
        if notes.copies > 0 {
            done.append(OmarchySyncFeedback.count(notes.copies, "note kept beside the host's (-ipad)", "notes kept beside the host's (-ipad)"))
        }
        let svgs = Self.sketchSVGs(in: wm.documents)
        if !svgs.isEmpty {
            try await makeDirectories(remoteNotes + "/Sketches", sftp: sftp)
            for svg in svgs { try await writeAtomically(try Data(contentsOf: svg), to: remoteNotes + "/Sketches/" + svg.lastPathComponent, sftp: sftp) }
            done.append(OmarchySyncFeedback.count(svgs.count, "sketch", "sketches"))
        }

        // Game Vibes games into ~/Games/vibes, where the host's Game Vibes finds them.
        let games = try await Self.pushGames(documents: wm.documents, io: gameIO(sftp: sftp, ssh: ssh), host: host.id, defaults: defaults,
                                             stock: GameVibes.stockDigests(bundle: Bundle.main.bundleURL))
        done += Self.gameItems(written: games.written, kept: games.copies, keptSuffix: "-ipad", three: games.three)
        return done
    }

    /// OPad's notes into the host's folder. A host note OPad pulled as `my-note.md` from `My Note.md` goes back under
    /// its own name. One the host changed since the last sync is never written over: OPad's version goes beside it.
    static func pushNotes(_ notes: [NoteDocument], io: NoteIO, host: String, defaults: UserDefaults) async throws -> (written: Int, copies: Int) {
        var bases = defaults.dictionary(forKey: OmarchyNoteSync.basesKey(host: host)) as? [String: String] ?? [:]
        defer { defaults.set(bases, forKey: OmarchyNoteSync.basesKey(host: host)) }
        let listed = await io.list().filter { $0.lowercased().hasSuffix(".md") }
        var hostNames: [String: String] = [:]
        for file in listed { hostNames[NotesStore.sanitizedID(file)] = hostNames[NotesStore.sanitizedID(file)] ?? file }
        let present = Set(listed)
        var written = 0, copies = 0
        for note in notes {
            guard let data = try? Data(contentsOf: note.url) else { continue }
            let name = hostNames[NotesStore.sanitizedID(note.id)] ?? note.url.lastPathComponent
            // A listed file that can't be read (too large) is still the host's: never treated as absent.
            let hostData = present.contains(name) ? (await io.read(name) ?? Data()) : nil
            let copyName = OmarchyNoteSync.ipadCopyName(name)
            let hostCopy = present.contains(copyName) ? await io.read(copyName) : nil
            switch OmarchyNoteSync.pushTarget(name: name, local: data, host: hostData, base: bases[name], hostCopy: hostCopy) {
            case .skip:
                if hostData == data { bases[name] = OmarchyNoteSync.digest(data) }
            case .write:
                try await io.write(data, name)
                bases[name] = OmarchyNoteSync.digest(data)
                written += 1
            case let .copy(copy):
                try await io.write(data, copy)
                copies += 1
            }
        }
        return (written, copies)
    }

    /// The host's `idle.screensaver` into OPad's screensaver preference, which Push writes back. True when it changed.
    @discardableResult
    static func importScreensaver(from shellJSON: Data, defaults: UserDefaults = .standard) -> Bool {
        guard let seconds = ShellJSON.screensaverSeconds(shellJSON),
              defaults.object(forKey: ScreensaverState.preferenceKey) as? Int != seconds else { return false }
        defaults.set(seconds, forKey: ScreensaverState.preferenceKey)
        return true
    }

    /// OPad's values for the keys it owns in shell.json.
    private var owned: ShellJSON.Owned {
        let saver = UserDefaults.standard.object(forKey: ScreensaverState.preferenceKey) as? Int
        return ShellJSON.Owned(bar: wm?.config.bar, dock: wm?.config.dock, lockAfterMinutes: wm?.config.lock?.afterMinutes,
                               screensaverSeconds: saver)
    }

    /// Runs one host command in the desktop session's environment; only a nonzero exit fails, with its stderr.
    @discardableResult
    nonisolated static func hostRun(_ ssh: SSHClient, _ command: String, what: String) async throws -> String {
        let result = try await RemoteDisplaySession.exec(ssh, command: command)
        try HostCommandFailure.check(what, exitCode: result.exitCode, stderr: result.stderr)
        return result.stdout
    }

    /// Writes colors.toml (and the wallpaper when OPad has one) to the host's theme folder, unless the host already
    /// ships that stock theme; returns the slug to set.
    private func pushTheme(_ theme: Theme, sftp: SFTPClient, ssh: SSHClient) async throws -> String {
        let slug = OmarchyHostPaths.hostSlug(themeID: theme.id, name: theme.name)
        let probe = try await Self.hostRun(ssh, OmarchyHostPaths.themePresenceCommand(slug), what: "Theme check")
        guard HostThemePresence.shouldPush(themeID: theme.id, presence: .parse(probe)) else { return slug }
        let dir = OmarchyHostPaths.sftp(OmarchyHostPaths.themeDirectory(slug))
        try await makeDirectories(dir, sftp: sftp)
        try await writeAtomically(Data(OmarchyThemeExport.colorsTOML(theme.palette).utf8), to: dir + "/colors.toml", sftp: sftp)
        if let wallpaper = Self.wallpaper(for: theme, documents: wm?.documents ?? URL.documentsDirectory) {
            try await makeDirectories(dir + "/backgrounds", sftp: sftp)
            try await writeAtomically(wallpaper.data, to: dir + "/backgrounds/" + wallpaper.name, sftp: sftp)
        }
        return slug
    }

    /// The theme's wallpaper as OPad shows it: the one picked in the wallpaper cycle (bundled stock wallpapers,
    /// Documents/Wallpapers, a theme's backgrounds/), else the `background` file beside its colors.toml. Named by
    /// its real image type, never a guessed extension.
    static func wallpaper(for theme: Theme, documents: URL) -> (name: String, data: Data)? {
        var sources: [URL] = []
        if let picked = WallpaperCycler.selectedURL(for: theme, documents: documents) { sources.append(picked) }
        let parts = theme.id.split(separator: ":", maxSplits: 1).map(String.init)
        if parts.count == 2 {
            switch parts[0] {
            case "user": sources.append(documents.appendingPathComponent("Themes").appendingPathComponent(parts[1]).appendingPathComponent("background"))
            case "builtin": sources.append(Bundle.main.bundleURL.appendingPathComponent("Themes").appendingPathComponent(parts[1]).appendingPathComponent("background"))
            default: break
            }
        }
        for url in sources {
            guard let data = try? Data(contentsOf: url), let name = OmarchyWallpaper.fileName(for: data, sourceName: url.lastPathComponent) else { continue }
            return (name, data)
        }
        return nil
    }

    // MARK: Bundle

    /// Sketchpad's SVG exports in Documents (`Sketch-<…>.svg`), oldest name first.
    static func sketchSVGs(in documents: URL) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: documents, includingPropertiesForKeys: nil)) ?? [])
            .filter { OmarchyBundle.isSketchSVG($0.lastPathComponent) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    /// The portable bundle as a folder in the temporary directory, ready for the share sheet or Files.
    func exportBundle() throws -> URL {
        guard let wm else { throw CocoaError(.fileWriteUnknown) }
        let theme = wm.theme
        let local = wm.documents.appendingPathComponent(ShellJSON.fileName)
        let shell = try ShellJSON.merged(into: try? Data(contentsOf: local), owned)
        let apps = (wm.config.webApps ?? []).map { WebAppDesktopEntry(name: $0.name, url: $0.url, icon: nil) }
        let notes = NotesStore.list(in: wm.documents).compactMap { note -> (name: String, text: String)? in
            guard let text = try? String(contentsOf: note.url, encoding: .utf8) else { return nil }
            return (note.url.lastPathComponent, text)
        }
        let sketches = Self.sketchSVGs(in: wm.documents).compactMap { url -> (name: String, data: Data)? in
            guard let data = try? Data(contentsOf: url) else { return nil }
            return (url.lastPathComponent, data)
        }
        // The user's own games; a stock game still as OPad ships it is already on every Omarchy machine.
        let stock = GameVibes.stockDigests(bundle: Bundle.main.bundleURL)
        let games = GameVibes.localSlugs(in: wm.documents).compactMap { slug -> (slug: String, files: GameVibes.Game)? in
            guard let game = GameVibes.localGame(slug, in: wm.documents), stock[slug] != GameVibes.digest(game) else { return nil }
            return (slug, game)
        }
        let files = OmarchyBundle.files(shellJSON: shell,
                                        themes: [(theme.name, OmarchyThemeExport.colorsTOML(theme.palette), Self.wallpaper(for: theme, documents: wm.documents))],
                                        webApps: apps, notes: notes, sketches: sketches, games: games)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Omarchy Bundle", isDirectory: true)
        try? FileManager.default.removeItem(at: root)
        for file in files {
            let url = root.appendingPathComponent(file.path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try file.data.write(to: url, options: .atomic)
        }
        status = "Bundle ready: \(files.count) files"
        return root
    }

    // MARK: SFTP helpers

    private func read(_ path: String, sftp: SFTPClient, limit: Int) async throws -> Data {
        let attrs = try await sftp.getAttributes(at: path)
        guard let size = attrs.size, size <= UInt64(limit) else { throw RemoteFiles.Failure("\(path) is too large") }
        return try await sftp.withFile(filePath: path, flags: .read) { file in
            var result = Data()
            while result.count < Int(size) {
                try Task.checkCancellation()
                let chunk = try await file.read(from: UInt64(result.count), length: UInt32(min(32 * 1024, Int(size) - result.count)))
                guard chunk.readableBytes > 0 else { break }
                result.append(contentsOf: chunk.readableBytesView)
            }
            return result
        }
    }

    private func readText(_ path: String, sftp: SFTPClient, limit: Int) async throws -> String {
        guard let text = String(data: try await read(path, sftp: sftp, limit: limit), encoding: .utf8) else {
            throw RemoteFiles.Failure("\(path) is not UTF-8")
        }
        return text
    }

    private func listNames(_ path: String, sftp: SFTPClient) async -> [String] {
        guard let names = try? await sftp.listDirectory(atPath: path) else { return [] }
        return names.flatMap(\.components).map(\.filename).filter { $0 != "." && $0 != ".." }.sorted()
    }

    /// `mkdir -p` relative to the login folder.
    private func makeDirectories(_ path: String, sftp: SFTPClient) async throws {
        var current = ""
        for part in path.split(separator: "/") {
            current += (current.isEmpty ? (path.hasPrefix("/") ? "/" : "") : "/") + part
            if (try? await sftp.getAttributes(at: current)) == nil { try await sftp.createDirectory(atPath: current) }
        }
    }

    /// Writes `<path>.tmp`, then renames it over `path`, so a dropped connection never leaves a half-written file.
    private func writeAtomically(_ data: Data, to path: String, sftp: SFTPClient, mode: UInt32? = nil) async throws {
        let temp = path + ".tmp"
        try? await sftp.remove(at: temp)
        var attributes = SFTPFileAttributes.none
        attributes.permissions = mode
        let file = try await sftp.openFile(filePath: temp, flags: [.write, .create, .truncate], attributes: attributes)
        do {
            var offset = 0
            while offset < data.count {
                try Task.checkCancellation()
                let end = min(offset + 32 * 1024, data.count)
                try await file.write(ByteBuffer(bytes: data[offset..<end]), at: UInt64(offset))
                offset = end
            }
            try await file.close()
        } catch {
            try? await file.close()
            try? await sftp.remove(at: temp)
            throw error
        }
        do {
            // posix-rename semantics are not in SFTP v3: a plain rename refuses an existing target, so swap it out.
            try await sftp.rename(at: temp, to: path)
        } catch {
            try? await sftp.remove(at: path)
            try await sftp.rename(at: temp, to: path)
        }
    }
}

/// Sketchpad strokes for `SketchSVG`: PencilKit's points in canvas coordinates, colours resolved for the paper.
enum SketchSVGExport {
    static func strokes(_ drawing: PKDrawing, traits: UITraitCollection) -> [SketchStroke] {
        drawing.strokes.map { stroke in
            let points = stroke.path.interpolatedPoints(by: .distance(2)).map { p -> SketchStroke.Point in
                let at = p.location.applying(stroke.transform)
                return .init(x: Double(at.x), y: Double(at.y), width: Double(max(p.size.width, p.size.height)))
            }
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 1
            stroke.ink.color.resolvedColor(with: traits).getRed(&r, green: &g, blue: &b, alpha: &a)
            let alpha = stroke.ink.inkType == .marker ? min(Double(a), 0.5) : Double(a)
            return SketchStroke(points: points, red: Double(r), green: Double(g), blue: Double(b), alpha: alpha)
        }
    }

    static func svg(_ drawing: PKDrawing, size: CGSize, paper: UIColor?, traits: UITraitCollection) -> String {
        var background: UInt32?
        if let paper {
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 1
            paper.resolvedColor(with: traits).getRed(&r, green: &g, blue: &b, alpha: &a)
            func byte(_ v: CGFloat) -> UInt32 { UInt32(max(0, min(255, (v * 255).rounded()))) }
            background = byte(r) << 16 | byte(g) << 8 | byte(b)
        }
        return SketchSVG.document(width: Double(size.width), height: Double(size.height), background: background,
                                  strokes: strokes(drawing, traits: traits))
    }
}

/// Settings › Omarchy Sync.
struct OmarchySyncSettingsSection: View {
    @ObservedObject var wm: WindowManager
    @ObservedObject var sync: OmarchySync
    @AppStorage(OmarchySync.hostPreferenceKey) private var hostID = ""
    @AppStorage(OmarchySync.notesPathPreferenceKey) private var notesPath = ""

    var body: some View {
        let t = wm.theme
        let hosts = wm.config.hosts ?? []
        SettingsGroup("Omarchy Sync", theme: t) {
            Text("Keeps OPad and an Omarchy machine on one theme, one shell.json (bar, dock, idle), the same web apps, the same Notes and the same Game Vibes games (~/Games/vibes, played offline here). Pull brings the host's in; Push sends OPad's out and keeps every key OPad does not use.")
                .foregroundStyle(Color(t.fgMuted))
            if hosts.isEmpty {
                Text("Add an SSH host above to sync with it.").foregroundStyle(Color(t.fgMuted))
            } else {
                SharpChoice(title: "Host", theme: t, options: hosts.map { ($0.name, $0.id) },
                            selection: Binding(get: { sync.host?.id ?? "" }, set: { hostID = $0 }))
                TextField("Host notes folder (\(OmarchyHostPaths.notes))", text: $notesPath).hardwareKeyboardQuiet()
                HStack(spacing: 12) {
                    Button("Pull from Host") { sync.pull() }.accessibilityIdentifier("omarchy-sync-pull")
                    Button("Push to Host") { sync.push() }.accessibilityIdentifier("omarchy-sync-push")
                    Button("Apply Theme on Host") { sync.applyThemeOnHost() }.accessibilityIdentifier("omarchy-sync-apply-theme")
                }.disabled(sync.busy)
            }
            Button("Export Bundle") { sync.shareBundle() }.accessibilityIdentifier("omarchy-sync-export")
            if !sync.status.isEmpty {
                Text(sync.status).foregroundStyle(Color(t.fgMuted)).accessibilityIdentifier("omarchy-sync-status")
            }
        }
    }
}
