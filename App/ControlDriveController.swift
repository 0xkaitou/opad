import Foundation
import UIKit
import WebKit

/// The drive routes of the control API (`/v1/tile/*`, `/v1/workspace`, `/v1/web`, `/v1/config/reload`, `/v1/toast`, `/v1/bar/widget`)
/// run against the shell. Private tiles stay hidden from the API: their content is refused and the web verbs won't
/// act on them. Nothing here reads a password, key, cookie or token.
@MainActor extension ControlController {
    func drive(_ action: ControlAction) async -> ControlReply {
        guard let wm else { return .fail(503, "unavailable") }
        // Read-only metadata endpoints work while locked and never count as idle-resetting activity.
        switch action {
        case .getSettings: return .ok(["settings": Self.settingsSnapshot(wm: wm)])
        case .themes: return Self.themesReply(wm: wm)
        case .what: return .ok(Self.whatSnapshot(wm: wm))
        default: break
        }
        if wm.lock.isLocked { return .fail(423, "locked") }
        let passive: Bool
        switch action {
        case .toast, .tileContent, .barWidget, .notify: passive = true
        case .shellAction(let a): passive = !a.countsAsActivity
        default: passive = false
        }
        if !passive { _ = wm.screensaver.recordActivity() }
        switch action {
        case .tileContent(let id): return await Self.content(wm: wm, id: id)
        case .workspace(let n):
            if wm.screensaver.isActive { wm.screensaver.wake() }
            Self.switchWorkspace(wm, to: n - 1)
            return .ok(["workspace": wm.desk.active + 1])
        case .open(let spec): return Self.open(wm: wm, spec)
        case .focus(let raw):
            guard let tile = Self.tile(wm, raw) else { return .fail(404, "no tile \(raw)") }
            wm.revealTile(tile.id)
            return .ok(["id": tile.id.uuidString, "workspace": wm.desk.active + 1, "focused": wm.currentTile?.id == tile.id])
        case .close(let raw):
            guard let tile = raw.map({ Self.tile(wm, $0) }) ?? wm.currentTile else { return .fail(404, raw.map { "no tile \($0)" } ?? "no focused tile") }
            Self.close(wm, tile)
            return .ok(["id": tile.id.uuidString, "closed": ShellSight.current(wm: wm, tile.id) == nil])
        case let .layout(raw, floating, toggle):
            guard let tile = raw.map({ Self.tile(wm, $0) }) ?? wm.currentTile else { return .fail(404, raw.map { "no tile \($0)" } ?? "no focused tile") }
            guard wm.desk.spaces.contains(where: { $0.root?.tiles.contains { $0.id == tile.id } == true }) else { return .fail(422, "the scratchpad does not float") }
            wm.revealTile(tile.id)
            let now = Self.isFloating(wm.desk.current, tile.id)
            if toggle || (floating != nil && floating != now) { wm.run("popout-toggle") }
            let after = Self.isFloating(wm.desk.current, tile.id)
            if let floating, floating != after { return .fail(422, "could not change the layout of this tile") }
            return .ok(["id": tile.id.uuidString, "floating": after, "workspace": wm.desk.active + 1])
        case .web(let web): return await Self.web(wm: wm, web)
        case .configReload:
            guard wm.reloadConfigFromDisk() else { return .fail(422, wm.notice.isEmpty ? "the config was not applied" : wm.notice) }
            return .ok(["hosts": wm.config.hosts?.count ?? 0, "webApps": wm.availableWebApps.count])
        case let .toast(text, duration):
            let item = wm.notifications.post(title: text, kind: .info)
            if let duration {
                let id = item.id
                DispatchQueue.main.asyncAfter(deadline: .now() + duration) { [weak wm] in wm?.notifications.dismiss(id: id) }
            }
            return .ok()
        case let .notify(request):
            let (item, outcome) = wm.deliverNotify(request)
            var body: [String: Any] = ["id": item.id.uuidString, "app": item.app ?? "", "deck": item.deckKey]
            switch outcome {
            case .shown: body["shown"] = true
            case .replaced: body["shown"] = true; body["replaced"] = true
            case let .quiet(reason): body["shown"] = false; body["quiet"] = reason
            case .duplicate: body["shown"] = false; body["duplicate"] = true
            }
            if let code = item.code, !code.isEmpty { body["code"] = true }
            return .ok(body)
        case let .barWidget(request):
            switch wm.barWidgets.apply(request) {
            case let .failure(failure): return .fail(failure.status, failure.message)
            case let .success(entry):
                var body: [String: Any] = ["id": request.id, "op": request.op.rawValue, "count": wm.barWidgets.entries.count]
                if let entry { body["visible"] = entry.visible; body["zone"] = entry.zone?.rawValue ?? "indicators" }
                return .ok(body)
            }
        case .getSettings:
            return .ok(["settings": Self.settingsSnapshot(wm: wm)])
        case .patchSettings(let patch):
            return Self.patchSettings(wm: wm, patch: patch)
        case .themes:
            return Self.themesReply(wm: wm)
        case .shellAction(let shellAction):
            return Self.performShellAction(wm: wm, action: shellAction)
        case let .tileMove(id, workspace):
            return Self.tileMove(wm: wm, id: id, workspace: workspace)
        case let .tileFullscreen(id, fullscreen, toggle):
            return Self.tileFullscreen(wm: wm, id: id, fullscreen: fullscreen, toggle: toggle)
        case let .tileResize(id, delta):
            return Self.tileResize(wm: wm, id: id, delta: delta)
        case .terminalInput(let input):
            return Self.terminalInput(wm: wm, input: input)
        case .batch(let request):
            return await runBatch(request)
        case .what:
            return .ok(Self.whatSnapshot(wm: wm))
        }
    }

    // MARK: Tiles

    /// A tile by id (any case), else nil.
    static func tile(_ wm: WindowManager, _ raw: String) -> Tile? {
        guard let id = UUID(uuidString: raw.trimmingCharacters(in: .whitespaces)) else { return nil }
        return ShellSight.current(wm: wm, id)
    }

    static func isFloating(_ space: Workspace, _ id: UUID) -> Bool {
        space.isFloating ? !space.isTiledOnFloating(id) : space.isPopped(id)
    }

    static func switchWorkspace(_ wm: WindowManager, to index: Int) {
        guard wm.desk.spaces.indices.contains(index), wm.desk.active != index else { return }
        wm.flushNotes()
        wm.desk.guest = nil
        wm.desk.active = index
        wm.dismiss()
    }

    static func close(_ wm: WindowManager, _ tile: Tile) {
        if wm.desk.current.root?.tiles.contains(where: { $0.id == tile.id }) == true {
            wm.focusTile(tile.id)
            if wm.currentTile?.id == tile.id { wm.run("close"); return }
        }
        if tile.kind == .notes { wm.closeNotes(tile.id) }
        if wm.desk.scratchpad?.tile.id == tile.id { wm.desk.scratchpad = nil; return }
        wm.closeTile(id: tile.id)
    }

    static func allTileIDs(_ wm: WindowManager) -> Set<UUID> {
        var out = Set(wm.desk.spaces.flatMap { ($0.root?.tiles ?? []).map(\.id) })
        if let pad = wm.desk.scratchpad { out.insert(pad.tile.id) }
        return out
    }

    static func open(wm: WindowManager, _ spec: ControlAction.Open) -> ControlReply {
        if let w = spec.workspace { switchWorkspace(wm, to: w - 1) }
        if let extended = openExtended(wm: wm, spec) { return extended }
        let docs = wm.documents.path
        var id: UUID?
        switch spec.kind {
        case .browser:
            id = spec.isPrivate ? wm.place(PrivateBrowsing.tile(address: spec.url), overflow: false) : wm.open(.web, spec.url)
        case .webapp:
            if let name = spec.name {
                guard let app = wm.availableWebApps.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) else { return .fail(404, "unknown web app \(name)") }
                id = wm.openWebApp(app)
            } else if let url = spec.url {
                id = wm.open(.web, url, overflow: true, webApp: true)
            }
        case .terminal:
            var address = wm.config.hosts?.first?.id
            if let h = spec.host {
                guard let host = wm.config.hosts?.first(where: { $0.name.caseInsensitiveCompare(h) == .orderedSame || $0.id == h }) else { return .fail(404, "unknown host \(h)") }
                address = host.id
            }
            id = wm.open(.terminal, address)
        case .files:
            var start: String?
            if let p = spec.path {
                guard let resolved = ControlFilesPath.resolve(p, documents: docs) else { return .fail(400, "path must be inside Documents") }
                // Relative to Documents: the Files tile joins it to its own root.
                start = String(resolved.dropFirst(docs.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            }
            id = wm.open(.files)
            if let id, let start { FilesController.startPaths[id] = start }
        case .notes:
            let before = allTileIDs(wm)
            wm.run("notes")
            id = allTileIDs(wm).subtracting(before).first
        case .calculator:
            id = wm.openCalculator()
        case .viewer:
            guard let p = spec.path, let resolved = ControlFilesPath.resolve(p, documents: docs) else { return .fail(400, "path must be inside Documents") }
            guard FileManager.default.fileExists(atPath: resolved) else { return .fail(404, "no file at \(p)") }
            id = wm.openViewer(path: resolved)
        case .gameStream, .localLinux, .sketch, .gameVibes, .settings:
            break
        }
        guard let id, let tile = ShellSight.current(wm: wm, id) else { return .fail(409, wm.notice.isEmpty ? "no room for a new tile" : wm.notice) }
        let space = wm.desk.spaces.firstIndex { $0.root?.tiles.contains { $0.id == id } == true }
        return .ok(["id": id.uuidString, "workspace": (space ?? wm.desk.active) + 1, "kind": spec.kind.rawValue,
                    "title": tile.isPrivate ? "" : (wm.tileContexts[id]?.title ?? ShellSight.defaultTitle(tile.kind))])
    }

    /// A terminal's host name from the config (its address when the config doesn't name it).
    static func hostName(_ wm: WindowManager, _ tile: Tile) -> String? {
        guard tile.kind == .terminal, let address = tile.address, !address.isEmpty else { return tile.kind == .terminal ? "local" : nil }
        return wm.config.hosts?.first { $0.id == address }?.name ?? address
    }

    /// A Files or Viewer tile's place, Documents shown as `~`.
    static func path(_ wm: WindowManager, _ tile: Tile) -> String? {
        let docs = wm.documents.path
        switch tile.kind {
        case .files:
            guard let files = FilesController.live.object(forKey: tile.id as NSUUID) else { return "~" }
            let pane = files.panes[min(max(0, files.active), files.panes.count - 1)]
            guard let location = pane.location else { return files.placeLabel(pane.nav.current) }
            return files.friendlyPath(location.path, host: location.host)
        case .viewer:
            guard let address = tile.address else { return nil }
            return FilesPathText.friendly(ViewerAddress.path(for: address, documents: docs), documents: docs, hostName: nil)
        default: return nil
        }
    }

    // MARK: Content

    static func content(wm: WindowManager, id raw: String?) async -> ControlReply {
        guard let tile = raw.map({ tile(wm, $0) }) ?? wm.currentTile else { return .fail(404, raw.map { "no tile \($0)" } ?? "no focused tile") }
        if tile.isPrivate { return .fail(403, "private window") }
        let title = wm.tileContexts[tile.id]?.title ?? ShellSight.defaultTitle(tile.kind)
        var out: [String: Any] = ["id": tile.id.uuidString, "kind": tile.kind.rawValue, "title": title]
        switch tile.kind {
        case .web:
            out["kind"] = tile.webApp == true ? "webapp" : "browser"
            out["incognito"] = tile.isIncognito
            let web = wm.webSurfaces.object(forKey: tile.id as NSUUID)?.web
            out["url"] = tile.isIncognito ? NSNull() : (web?.url?.absoluteString ?? tile.address ?? NSNull())
            if tile.isIncognito {
                // A private-browsing page stays off the wire: what it shows is the user's alone.
                out["text"] = ""; out["withheld"] = "incognito"
                return .ok(out)
            }
            guard let web else { out["text"] = ""; return .ok(out) }
            let page = await pageScript(web, ControlWebScript.read)
            let capped = ControlText.capped(page?["text"] as? String ?? "")
            if let t = page?["title"] as? String, !t.isEmpty { out["title"] = t }
            out["text"] = capped.text; out["truncated"] = capped.truncated
        case .terminal:
            out["host"] = hostName(wm, tile) ?? NSNull()
            let text: String
            if let session = DisplayCoordinator.shared.existingTerminal(for: tile.id) { text = ShellSight.terminalText(session.view) } else { text = "" }
            let capped = ControlText.capped(text)
            out["lines"] = capped.text.isEmpty ? [] : capped.text.components(separatedBy: "\n")
            out["truncated"] = capped.truncated
        case .files:
            guard let files = FilesController.live.object(forKey: tile.id as NSUUID) else {
                out["path"] = "~"; out["mode"] = NSNull(); out["entries"] = []; return .ok(out)
            }
            let pane = files.panes[min(max(0, files.active), files.panes.count - 1)]
            out["path"] = path(wm, tile) ?? NSNull()
            out["mode"] = pane.mode.rawValue
            out["entries"] = (pane.results ?? pane.items).prefix(2000).map { ["name": $0.name, "isDir": $0.isDirectory] as [String: Any] }
        case .notes:
            let text: String
            if let live = wm.notesBuffers.liveText(tile.id) { text = live }
            else if let dirty = wm.notesBuffers.dirty[tile.id] { text = dirty.content }
            else if let address = tile.address, !address.isEmpty { text = (try? String(contentsOf: NotesStore.url(for: address, in: wm.documents), encoding: .utf8)) ?? "" }
            else { text = "" }
            let capped = ControlText.capped(text)
            out["text"] = capped.text; out["truncated"] = capped.truncated
        case .viewer:
            out["path"] = path(wm, tile) ?? NSNull()
        case .pencil, .remoteDisplay, .gameStream, .settings, .share, .calculator:
            break
        }
        return .ok(out)
    }

    // MARK: Web

    static func web(wm: WindowManager, _ action: ControlAction.Web) async -> ControlReply {
        guard let tile = action.id.map({ tile(wm, $0) }) ?? wm.currentTile else { return .fail(404, action.id.map { "no tile \($0)" } ?? "no focused tile") }
        guard tile.kind == .web else { return .fail(422, "not a browser tile") }
        if tile.isPrivate { return .fail(403, "private window") }
        guard let web = wm.webSurfaces.object(forKey: tile.id as NSUUID)?.web else { return .fail(503, "the page is not loaded") }
        var out: [String: Any] = ["id": tile.id.uuidString]
        switch action.verb {
        case .navigate:
            guard let s = action.url, let url = URL(string: s) else { return .fail(400, "bad url") }
            web.load(URLRequest(url: url))
        case .back:
            guard web.canGoBack else { return .fail(409, "nothing to go back to") }
            web.goBack()
        case .forward:
            guard web.canGoForward else { return .fail(409, "nothing to go forward to") }
            web.goForward()
        case .reload: web.reload()
        case .click:
            guard let result = await pageScript(web, ControlWebScript.click(selector: action.selector, text: action.text)) else { return .fail(504, "the page did not answer") }
            guard result["ok"] as? Bool == true else { return .fail(404, result["error"] as? String ?? "no element matches") }
            out["tag"] = result["tag"]
        case .fill:
            guard let selector = action.selector else { return .fail(400, "selector is required") }
            guard let result = await pageScript(web, ControlWebScript.fill(selector: selector, value: action.value ?? action.text ?? "")) else { return .fail(504, "the page did not answer") }
            guard result["ok"] as? Bool == true else { return .fail(404, result["error"] as? String ?? "no element matches") }
            out["tag"] = result["tag"]
        case .read:
            out["url"] = tile.isIncognito ? NSNull() : (web.url?.absoluteString ?? NSNull())
            if tile.isIncognito {
                out["title"] = ""; out["text"] = ""; out["withheld"] = "incognito"
                return .ok(out)
            }
            guard let page = await pageScript(web, ControlWebScript.read) else { return .fail(504, "the page did not answer") }
            let capped = ControlText.capped(page["text"] as? String ?? "")
            out["title"] = page["title"] as? String ?? ""
            out["text"] = capped.text; out["truncated"] = capped.truncated
            return .ok(out)
        case .scroll:
            guard let dir = action.direction else { return .fail(400, "direction is required") }
            let px = action.pixels ?? 500
            guard let result = await pageScript(web, ControlWebScript.scroll(direction: dir, pixels: px)) else { return .fail(504, "the page did not answer") }
            out["direction"] = dir.rawValue
            if let y = result["scrollY"] { out["scrollY"] = y }
        case .press:
            guard let key = action.key else { return .fail(400, "key is required") }
            guard let result = await pageScript(web, ControlWebScript.press(key: key)) else { return .fail(504, "the page did not answer") }
            guard result["ok"] as? Bool == true else { return .fail(422, result["error"] as? String ?? "could not dispatch key") }
            out["key"] = key.rawValue
            if let tag = result["tag"] { out["tag"] = tag }
        case .elements:
            if tile.isIncognito { return .fail(403, "incognito window") }
            guard let result = await pageScript(web, ControlWebScript.elements) else { return .fail(504, "the page did not answer") }
            let list = result["elements"] as? [[String: Any]] ?? []
            out["url"] = web.url?.absoluteString ?? NSNull()
            out["title"] = result["title"] as? String ?? ""
            out["elements"] = list
            out["count"] = list.count
            return .ok(out)
        }
        if !tile.isIncognito, action.verb != .navigate, let url = web.url?.absoluteString { out["url"] = url }
        if action.verb == .navigate, !tile.isIncognito { out["url"] = action.url }
        return .ok(out)
    }

    /// Runs one of `ControlWebScript`'s scripts in the page's main frame; nil on a timeout or a script error.
    static func pageScript(_ web: WKWebView, _ script: String) async -> [String: Any]? {
        let value: Any?? = await ShellSight.withTimeout(ShellSight.snapshotTimeout) { done in
            web.evaluateJavaScript(script) { value, _ in done(value) }
        }
        return ControlWebScript.decode(value ?? nil)
    }
}
