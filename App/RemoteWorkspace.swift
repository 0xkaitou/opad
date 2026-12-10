import SwiftUI
import Citadel

@MainActor final class RemoteWorkspace {
    struct ForwardKey: Hashable { let host: String; let port: Int }
    struct SharedForward { let owner: UUID; let forward: LoopbackForward; let task: Task<Void, Error> }
    weak var wm: WindowManager?
    var sessions: [UUID: TerminalSession] = [:]
    var lastTerminal: [Int: UUID] = [:]
    private var forwards: [ForwardKey: SharedForward] = [:]
    private var bindings: [UUID: ForwardKey] = [:]
    private var stamps: [String: [RemoteFiles.Stamp]] = [:]
    private var warned = Set<UUID>()
    private var syncing = Set<String>()
    var pendingImage: UIImage?

    private var peer: RemoteWorkspace? {
        guard let wm else { return nil }
        return wm.displays?.peer(of: wm)?.remote
    }
    private func notifyForwardChange() {
        wm?.objectWillChange.send()
        peer?.wm?.objectWillChange.send()
    }
    func finishScene(transferringTo survivor: RemoteWorkspace?) {
        for (key, item) in forwards {
            if let survivor, bindings.values.contains(key), survivor.forwards[key] == nil {
                survivor.forwards[key] = item
            } else {
                item.forward.close()
            }
        }
        survivor?.bindings.merge(bindings) { current, _ in current }
        forwards.removeAll()
        bindings.removeAll()
        notifyForwardChange()
    }
    func reconcile(_ desk: Desktop) {
        var all = Set(desk.spaces.flatMap { $0.root?.tiles.map(\.id) ?? [] })
        if let pad = desk.scratchpad { all.insert(pad.tile.id) }
        if let otherPad = peer?.wm?.desk.scratchpad { all.insert(otherPad.tile.id) }
        for id in Array(bindings.keys) where !all.contains(id) {
            guard let key = bindings.removeValue(forKey: id), !bindings.values.contains(key) else { continue }
            forwards.removeValue(forKey: key)?.forward.close()
        }
        if let id = desk.focusedTile?.id, sessions[id]?.host != nil { lastTerminal[desk.active] = id }
    }
    func detach(_ owner: UUID) {
        // A terminal can move screens while its listener still belongs to the original scene.
        for space in [self, peer].compactMap({ $0 }) {
            space.warned.remove(owner)
            for (key, item) in space.forwards.filter({ $0.value.owner == owner }) {
                item.forward.close()
                space.forwards.removeValue(forKey: key)
                space.notifyForwardChange()
            }
        }
    }
    func label(for tile: UUID?) -> String? {
        guard let tile, let key = bindings[tile] ?? peer?.bindings[tile], let host = wm?.config.hosts?.first(where: { $0.id == key.host }) else { return nil }
        return "\(host.name) → :\(key.port)"
    }

    func address(for tile: Tile) -> String? {
        guard tile.tunnelSource != nil else { return tile.address }
        guard let target = tile.address.flatMap(TerminalDestination.init), let holder = bindingOwner(tile.id),
              let key = holder.bindings[tile.id], let forward = holder.forwards[key]?.forward, forward.localPort > 0 else { return nil }
        return target.forwarded(to:forward.localPort)?.absoluteString
    }
    private func bindingOwner(_ tile: UUID) -> RemoteWorkspace? {
        if bindings[tile] != nil { return self }
        if let peer, peer.bindings[tile] != nil { return peer }
        return nil
    }
    func retry(_ tile: Tile) async {
        guard let raw = tile.address, let host = tile.tunnelHost else { return }
        let candidates = [self, peer].compactMap { $0 }
        // Prefer the exact source terminal, including a source that stayed on the other screen.
        for space in candidates {
            if let id = tile.tunnelSource, let session = space.sessions[id], session.host?.id == host, session.connected {
                await space.open(raw, from:id, existing:tile.id); return
            }
        }
        for space in candidates {
            if let id = space.sessions.first(where:{ $0.value.host?.id == host && $0.value.connected })?.key {
                await space.open(raw, from:id, existing:tile.id); return
            }
        }
        wm?.notice = "Reconnect the source SSH terminal"
    }
    func open(_ raw: String, from owner: UUID, existing: UUID? = nil) async {
        guard let wm, let target = TerminalDestination(raw), let session = sessions[owner] else { return }
        let origin = wm.desk.active
        var address = target.url
        var key: ForwardKey?
        var holder = self
        if let port = target.remotePort, let host = session.host {
            guard let client = session.sshClient else { wm.notice = "Reconnect " + host.name + " to open this link"; return }
            let lookup = ForwardKey(host: host.id, port: port)
            let shared: SharedForward
            if forwards[lookup] == nil, let peer, peer.forwards[lookup] != nil { holder = peer }
            if let existing = holder.forwards[lookup] { shared = existing }
            else {
                let forward = LoopbackForward(ssh: client, port: port)
                shared = SharedForward(owner: owner, forward: forward, task: Task { try await forward.start() })
                holder.forwards[lookup] = shared
            }
            do {
                try await shared.task.value
                guard holder.forwards[lookup]?.forward === shared.forward, let url = target.forwarded(to: shared.forward.localPort) else { throw CancellationError() }
                address = url; key = lookup
            } catch {
                if holder.forwards[lookup]?.forward === shared.forward { holder.forwards.removeValue(forKey: lookup)?.forward.close() }
                wm.notice = "Could not forward " + host.name + ": " + error.localizedDescription
                return
            }
        }
        if let existing, let key {
            let known = wm.desk.spaces.contains { $0.root?.tiles.contains(where:{ $0.id == existing }) == true }
                || wm.desk.scratchpad?.tile.id == existing || peer?.wm?.desk.scratchpad?.tile.id == existing
            guard known else {
                if !holder.bindings.values.contains(key) { holder.forwards.removeValue(forKey:key)?.forward.close() }
                return
            }
            if let prior = bindingOwner(existing), prior !== holder { prior.bindings.removeValue(forKey:existing) }
            holder.bindings[existing] = key; holder.notifyForwardChange(); return
        }
        // The manager owns one scene's responder chain. An asynchronous forward must
        // not activate a different workspace after the user moves to another one.
        let desk = wm.desk
        let floatingSource = desk.scratchpad?.tile.id == owner && desk.scratchpad?.visible == true
        guard desk.active == origin, floatingSource || desk.current.root?.tiles.contains(where:{ $0.id == owner }) == true else {
            if let key, !holder.bindings.values.contains(key) { holder.forwards.removeValue(forKey:key)?.forward.close() }
            return
        }
        if !floatingSource { wm.focusTile(owner) }
        if let id = wm.open(.web, key == nil ? address.absoluteString : target.url.absoluteString, overflow: true, tunnelSource: key == nil ? nil : owner, tunnelHost: key?.host) {
            if let key { holder.bindings[id] = key; holder.notifyForwardChange() }
            if wm.desk.active != origin { wm.notice = "Opened link in workspace " + String(wm.desk.active + 1) }
        } else if let key, !holder.bindings.values.contains(key) { holder.forwards.removeValue(forKey: key)?.forward.close() }
    }

    var targets: [(UUID, String)] {
        guard let wm else { return [] }
        var tiles = wm.desk.current.root?.tiles ?? []
        // The floating terminal is reachable from this workspace even when hidden.
        if let pad = wm.desk.scratchpad { tiles.append(pad.tile) }
        return tiles.compactMap { tile in
            guard let session = sessions[tile.id], session.connected, let host = session.host else { return nil }
            return (tile.id, host.name)
        }
    }
    func send(_ image: UIImage) {
        guard let wm else { return }
        let options = targets
        guard !options.isEmpty else { wm.notice = "Connect an SSH terminal in this workspace"; return }
        pendingImage = image
        if let last = lastTerminal[wm.desk.active], options.contains(where: { $0.0 == last }) { deliver(to: last) }
        else if options.count == 1 { deliver(to: options[0].0) }
        else { wm.panel = "Send to terminal" }
    }
    func deliver(to id: UUID) {
        guard let wm, let image = pendingImage, let session = sessions[id],
              targets.contains(where: { $0.0 == id }) else { return }
        pendingImage = nil
        wm.dismiss()
        if wm.desk.scratchpad?.tile.id == id { wm.desk.scratchpad?.visible = true }
        else { wm.desk.scratchpad?.visible = false; wm.focusTile(id) }
        Task { await session.sendImage(image) }
    }

    func sendText(_ text: String) {
        guard let wm else { return }
        let options = targets
        guard let targetID = (lastTerminal[wm.desk.active].flatMap { id in options.contains(where: { $0.0 == id }) ? id : nil }) ?? options.first?.0,
              let session = sessions[targetID] else {
            wm.notice = "Connect an SSH terminal in this workspace"
            return
        }
        session.sendText(text)
        wm.notice = "Sent note to terminal"
    }

    func uploadMarkdown(filename: String, content: String) {
        guard let wm else { return }
        let options = targets
        guard let targetID = (lastTerminal[wm.desk.active].flatMap { id in options.contains(where: { $0.0 == id }) ? id : nil }) ?? options.first?.0,
              let session = sessions[targetID] else {
            wm.notice = "Connect an SSH terminal in this workspace"
            return
        }
        Task { await session.sendMarkdown(filename: filename, content: content) }
    }

    func sync(_ owner: UUID, host: Host) async {
        guard let wm, host.syncTheme == true, let session = sessions[owner], let ssh = session.sshClient,
              syncing.insert(host.id).inserted else { return }
        defer { syncing.remove(host.id) }
        let key = RemoteFiles.storageID(host.id)
        let folder = Theme.hostDirectory.appending(path: key)
        do {
            let metadata = folder.appending(path:"metadata.json")
            let prior = stamps[key] ?? (try? JSONDecoder().decode([RemoteFiles.Stamp].self, from:Data(contentsOf:metadata))) ?? []
            let cached = FileManager.default.fileExists(atPath: folder.appending(path:"colors.toml").path)
                && FileManager.default.fileExists(atPath: folder.appending(path:"background").path)
            let result = try await RemoteFiles.theme(via: ssh, host: host, previous: cached ? prior : [])
            guard !Task.isCancelled, session.sshClient === ssh, wm.config.hosts?.first(where: { $0.id == host.id })?.syncTheme == true else { return }
            let alias = try? String(contentsOf:folder.appending(path:"alias"),encoding:.utf8)
            guard result.colors != nil || result.image != nil || alias != host.name else { return }
            // Publish metadata, palette and wallpaper together. A failed transfer or write leaves the prior theme intact.
            let files = FileManager.default
            try files.createDirectory(at:Theme.hostDirectory, withIntermediateDirectories:true)
            let staged = Theme.hostDirectory.appending(path: ".stage-" + UUID().uuidString)
            defer { try? files.removeItem(at:staged) }
            let existing = files.fileExists(atPath:folder.path)
            if existing { try files.copyItem(at:folder, to:staged) }
            else { try files.createDirectory(at:staged, withIntermediateDirectories:false) }
            try result.image?.write(to: staged.appending(path:"background"), options:.atomic)
            try result.colors?.write(to: staged.appending(path:"colors.toml"), options:.atomic)
            try Data(host.name.utf8).write(to: staged.appending(path:"alias"), options:.atomic)
            try JSONEncoder().encode(result.stamps).write(to: staged.appending(path:"metadata.json"), options:.atomic)
            if existing { _ = try files.replaceItemAt(folder, withItemAt:staged) }
            else { try files.moveItem(at:staged, to:folder) }
            stamps[key] = result.stamps
            Theme.refresh()
            NotificationCenter.default.post(name: Notification.Name("opad.hostThemeUpdated"), object: key)
            wm.objectWillChange.send()
        } catch {
            if !Task.isCancelled, warned.insert(owner).inserted { wm.notice = "Host theme: " + error.localizedDescription }
        }
    }

    func removeTheme(_ theme: Theme) throws {
        guard let id = theme.hostStorageID, id.count == 64, id.allSatisfy(\.isHexDigit) else { return }
        if let wm, let index = wm.config.hosts?.firstIndex(where: { RemoteFiles.storageID($0.id) == id }) {
            wm.config.hosts?[index].syncTheme = false
            wm.config.hosts?[index].followTheme = false
            try wm.saveConfig()
        }
        try FileManager.default.removeItem(at: Theme.hostDirectory.appending(path: id))
        stamps.removeValue(forKey: id); Theme.refresh(); wm?.objectWillChange.send()
    }
}
