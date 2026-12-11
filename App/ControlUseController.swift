import Foundation
import UIKit

/// OPad Use (Control API v2) live handlers on `WindowManager`:
/// settings snapshot & atomic patch, themes listing, allowlisted actions, extended tile ops, and terminal input.
/// Never reads or writes PINs, passwords, SSH private keys, cookies, or private-tab content.
@MainActor extension ControlController {

    // MARK: - Settings (`GET /v1/settings`, `POST /v1/settings`)

    static func settingsSnapshot(wm: WindowManager) -> [String: Any] {
        let defaults = UserDefaults.standard
        let screensaverIdle = defaults.object(forKey: ScreensaverState.preferenceKey) != nil
            ? max(0, defaults.integer(forKey: ScreensaverState.preferenceKey))
            : ScreensaverState.defaultIdleSeconds
        let wallpaperCount = WallpaperCycler.wallpapers(for: wm.theme, documents: wm.documents).count
        let wallpaperIndex = WallpaperCatalog.currentIndex(for: wm.theme.id, count: wallpaperCount, defaults: defaults)
        let animations = defaults.object(forKey: StockMotion.preference) as? Bool ?? true
        let instantDictation = defaults.object(forKey: DictationStandbyPolicy.instantPreferenceKey) as? Bool
            ?? DictationStandbyPolicy.instantDefault
        let allowClipboard = defaults.object(forKey: "terminal.allowClipboardWrite") as? Bool ?? true
        let gpuTerminal = defaults.object(forKey: "terminal.metal") as? Bool ?? true
        let adBlock = defaults.object(forKey: ContentBlockerRules.preferenceKey) as? Bool ?? true

        return [
            // Idle & Power
            ControlSettingKey.screensaverIdleSeconds.rawValue: screensaverIdle,
            ControlSettingKey.stayAwake.rawValue: WaybarPower.shared.awake,

            // Appearance & Bar
            ControlSettingKey.theme.rawValue: wm.theme.id,
            ControlSettingKey.wallpaperIndex.rawValue: wallpaperIndex,
            ControlSettingKey.animations.rawValue: animations,
            ControlSettingKey.showTileHeaders.rawValue: wm.showsHeaders,
            ControlSettingKey.hostStats.rawValue: wm.widgets.telemetryEnabled,
            ControlSettingKey.agentsPill.rawValue: wm.agentUsage.enabled,
            ControlSettingKey.doNotDisturb.rawValue: wm.notifications.doNotDisturb,

            // Keyboard & Terminal
            ControlSettingKey.superKey.rawValue: wm.leader.rawValue,
            ControlSettingKey.graveAsEscape.rawValue: wm.graveAsEscape,
            ControlSettingKey.dictationHotkey.rawValue: wm.dictationHotkey.rawValue,
            ControlSettingKey.instantDictation.rawValue: instantDictation,
            ControlSettingKey.focusFollowsPointer.rawValue: PointerPreferences.effectiveFollowFocus(wm.config.pointer),
            ControlSettingKey.passOptionArrows.rawValue: defaults.bool(forKey: "keyboard.optionArrows"),
            ControlSettingKey.allowRemoteClipboardWrite.rawValue: allowClipboard,
            ControlSettingKey.persistClipboard.rawValue: defaults.bool(forKey: ClipboardHistory.persistPreferenceKey),
            ControlSettingKey.gpuTerminal.rawValue: gpuTerminal,
            ControlSettingKey.predictiveEcho.rawValue: defaults.bool(forKey: "terminal.predictiveEcho"),
            ControlSettingKey.bellNotifications.rawValue: defaults.bool(forKey: TerminalBellPolicy.preferenceKey),
            ControlSettingKey.cleanupUploads.rawValue: defaults.bool(forKey: "terminal.cleanupUploads"),
            ControlSettingKey.terminalFontSize.rawValue: TerminalZoom.currentSize(defaults: defaults),

            // Browser
            ControlSettingKey.adBlock.rawValue: adBlock,
            ControlSettingKey.popupAllowlist.rawValue: ShieldsSettings.popupAllowlist(defaults),
            ControlSettingKey.searchEngine.rawValue: URLInputParser.engine(defaults).rawValue,

            // Lock (safe toggles only — never exposes PIN state or hash)
            ControlSettingKey.lockIdleSeconds.rawValue: max(0, (wm.config.lock?.afterMinutes ?? 0) * 60),
            ControlSettingKey.lockBiometric.rawValue: wm.config.lock?.biometric ?? true,
            ControlSettingKey.lockOnScreensaverWake.rawValue: wm.config.lock?.lockOnScreensaverWake ?? false,

            // GameStream (120Hz)
            ControlSettingKey.gameStreamBitrateMbps.rawValue: GameStreamBitrate.stored(in: defaults),
            ControlSettingKey.gameStreamResolution.rawValue: GameStreamResolution.stored(in: defaults).rawValue
        ]
    }

    static func resolveTheme(query: String) -> Theme? {
        Theme.refresh()
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if let exact = Theme.all.first(where: { $0.id == q }) { return exact }
        if let ciID = Theme.all.first(where: { $0.id.caseInsensitiveCompare(q) == .orderedSame }) { return ciID }
        if let ciName = Theme.all.first(where: { $0.name.caseInsensitiveCompare(q) == .orderedSame }) { return ciName }
        let builtin = "builtin:" + q.lowercased()
        if let bySlug = Theme.all.first(where: { $0.id.caseInsensitiveCompare(builtin) == .orderedSame }) { return bySlug }
        return nil
    }

    static func patchSettings(wm: WindowManager, patch: ControlSettingsPatch) -> ControlReply {
        // Validate dynamic lookups (theme) before mutating anything so patches remain atomic.
        var resolvedTheme: Theme?
        if case let .string(rawTheme)? = patch.values[.theme] {
            guard let matched = resolveTheme(query: rawTheme) else {
                return .fail(400, "unknown theme: \(rawTheme)")
            }
            resolvedTheme = matched
        }

        let defaults = UserDefaults.standard
        var changed: [String] = []
        var needsConfigSave = false

        // Apply theme before wallpaperIndex so a combined patch selects the wallpaper for the new theme.
        let orderedKeys: [ControlSettingKey] = patch.orderedKeys.sorted { a, b in
            if a == .theme && b != .theme { return true }
            if b == .theme && a != .theme { return false }
            return false
        }

        for key in orderedKeys {
            guard let value = patch.values[key] else { continue }
            changed.append(key.rawValue)
            switch (key, value) {
            // Idle & Power
            case (.screensaverIdleSeconds, .int(let seconds)):
                defaults.set(max(0, seconds), forKey: ScreensaverState.preferenceKey)
                wm.screensaver.reloadPreference()
            case (.stayAwake, .bool(let enabled)):
                WaybarPower.shared.setAwake(enabled)

            // Appearance & Bar
            case (.theme, .string):
                if let matched = resolvedTheme {
                    wm.choose(matched.id)
                }
            case (.wallpaperIndex, .int(let idx)):
                let list = WallpaperCycler.wallpapers(for: wm.theme, documents: wm.documents)
                let normalized = list.isEmpty ? max(0, idx) : (max(0, idx) % list.count)
                defaults.set(normalized, forKey: WallpaperCatalog.preferenceKey(for: wm.theme.id))
                NotificationCenter.default.post(name: WallpaperCycler.changedNotification, object: wm.theme.id)
            case (.animations, .bool(let enabled)):
                defaults.set(enabled, forKey: StockMotion.preference)
            case (.showTileHeaders, .bool(let enabled)):
                wm.showsHeaders = enabled
                defaults.set(enabled, forKey: "chrome.headers")
            case (.hostStats, .bool(let enabled)):
                wm.widgets.setTelemetryEnabled(enabled)
            case (.agentsPill, .bool(let enabled)):
                wm.agentUsage.setEnabled(enabled)
            case (.doNotDisturb, .bool(let enabled)):
                if wm.notifications.doNotDisturb != enabled {
                    _ = wm.notifications.toggleDND()
                }

            // Keyboard & Terminal
            case (.superKey, .string(let raw)):
                if let leader = WMLeader(rawValue: raw) {
                    var prefs = wm.config.wm ?? WMPreferences()
                    prefs.leader = leader
                    wm.config.wm = prefs
                    needsConfigSave = true
                }
            case (.graveAsEscape, .bool(let enabled)):
                wm.graveAsEscape = enabled
                needsConfigSave = true
            case (.dictationHotkey, .string(let raw)):
                if let hotkey = DictationHotkey(rawValue: raw) {
                    defaults.set(hotkey.rawValue, forKey: DictationHotkey.preferenceKey)
                    wm.dictationHotkey = hotkey
                    needsConfigSave = true
                }
            case (.instantDictation, .bool(let enabled)):
                defaults.set(enabled, forKey: DictationStandbyPolicy.instantPreferenceKey)
                wm.dictation.instantStandby = enabled
            case (.focusFollowsPointer, .bool(let enabled)):
                wm.config.pointer = PointerPreferences(followFocus: enabled)
                needsConfigSave = true
            case (.passOptionArrows, .bool(let enabled)):
                defaults.set(enabled, forKey: "keyboard.optionArrows")
            case (.allowRemoteClipboardWrite, .bool(let enabled)):
                defaults.set(enabled, forKey: "terminal.allowClipboardWrite")
            case (.persistClipboard, .bool(let enabled)):
                defaults.set(enabled, forKey: ClipboardHistory.persistPreferenceKey)
                wm.clipboard.setPersistence(enabled)
            case (.gpuTerminal, .bool(let enabled)):
                defaults.set(enabled, forKey: "terminal.metal")
            case (.predictiveEcho, .bool(let enabled)):
                defaults.set(enabled, forKey: "terminal.predictiveEcho")
            case (.bellNotifications, .bool(let enabled)):
                defaults.set(enabled, forKey: TerminalBellPolicy.preferenceKey)
            case (.cleanupUploads, .bool(let enabled)):
                defaults.set(enabled, forKey: "terminal.cleanupUploads")
            case (.terminalFontSize, .int(let size)):
                wm.setTerminalFontSize(size, notify: false, defaults: defaults)

            // Browser
            case (.adBlock, .bool(let enabled)):
                defaults.set(enabled, forKey: ContentBlockerRules.preferenceKey)
                ContentBlockerStore.shared.setEnabled(enabled)
            case (.popupAllowlist, .stringArray(let hosts)):
                _ = ShieldsSettings.setPopupAllowlist(hosts, defaults)
            case (.searchEngine, .string(let raw)):
                if let engine = URLInputParser.Engine(rawValue: raw) {
                    defaults.set(engine.rawValue, forKey: URLInputParser.enginePreferenceKey)
                }

            // Lock (safe toggles only — never touches PIN hash/salt/length)
            case (.lockIdleSeconds, .int(let seconds)):
                var lock = wm.config.lock ?? LockConfig()
                lock.afterMinutes = seconds <= 0 ? 0 : (seconds + 59) / 60
                wm.config.lock = lock
                needsConfigSave = true
            case (.lockBiometric, .bool(let enabled)):
                var lock = wm.config.lock ?? LockConfig()
                lock.biometric = enabled
                wm.config.lock = lock
                needsConfigSave = true
            case (.lockOnScreensaverWake, .bool(let enabled)):
                var lock = wm.config.lock ?? LockConfig()
                lock.lockOnScreensaverWake = enabled
                wm.config.lock = lock
                needsConfigSave = true

            // GameStream (120Hz)
            case (.gameStreamBitrateMbps, .int(let mbps)):
                GameStreamBitrate.save(mbps, in: defaults)
            case (.gameStreamResolution, .string(let raw)):
                if let res = GameStreamResolution(rawValue: raw) {
                    GameStreamResolution.save(res, in: defaults)
                }

            default:
                break
            }
        }

        if needsConfigSave {
            try? wm.saveConfig()
        }

        return .ok([
            "changed": changed,
            "settings": settingsSnapshot(wm: wm)
        ])
    }

    // MARK: - Themes (`GET /v1/themes`)

    static func themesReply(wm: WindowManager) -> ControlReply {
        Theme.refresh()
        let activeWallpapers = WallpaperCycler.wallpapers(for: wm.theme, documents: wm.documents)
        let activeIndex = WallpaperCatalog.currentIndex(for: wm.theme.id, count: activeWallpapers.count)
        let list: [[String: Any]] = Theme.all.map { theme in
            [
                "id": theme.id,
                "name": theme.name,
                "dark": !theme.isLight,
                "wallpapers": WallpaperCycler.wallpapers(for: theme, documents: wm.documents).count
            ]
        }
        return .ok([
            "active": wm.theme.id,
            "activeName": wm.theme.name,
            "wallpaperIndex": activeIndex,
            "themes": list
        ])
    }

    // MARK: - Allowlisted Actions (`POST /v1/action`)

    static func performShellAction(wm: WindowManager, action: ControlShellAction) -> ControlReply {
        switch action {
        case .fullscreen:
            wm.run("fullscreen")
        case .float:
            wm.run("popout-toggle")
        case .toggleSplit:
            wm.run("togglesplit")
        case .swapNext:
            swapAdjacent(wm: wm, forward: true)
        case .swapPrev:
            swapAdjacent(wm: wm, forward: false)
        case .focusLeft:
            wm.run("left")
        case .focusRight:
            wm.run("right")
        case .focusUp:
            wm.run("up")
        case .focusDown:
            wm.run("down")
        case .scratchpad:
            wm.run("scratchpad")
        case .popoutToggle:
            wm.run("popout-toggle")
        case .popoutPin:
            wm.run("popout-pin")
        case .dismiss:
            wm.run("escape")
        case .wake:
            wm.screensaver.wake()
        case .startScreensaver:
            wm.run("start-screensaver")
        case .cycleWallpaper:
            wm.run("cycle-wallpaper")
        case .toggleDND:
            wm.run("toggle-dnd")
        case .toggleStayAwake:
            WaybarPower.shared.toggle()
        case .terminalZoomIn:
            wm.run("terminal-zoom-in")
        case .terminalZoomOut:
            wm.run("terminal-zoom-out")
        case .terminalZoomReset:
            wm.run("terminal-zoom-reset")

        case .panelThemes:
            Theme.refresh(); wm.preview = nil; wm.panel = "Themes"
        case .panelBackgrounds:
            Theme.refresh(); wm.preview = nil; wm.panel = "Backgrounds"
        case .panelSettings:
            wm.run("Settings / Hosts")
        case .panelOmarchyMenu:
            Theme.refresh(); wm.preview = nil; wm.panel = "Omarchy Menu"
        case .panelAppGrid:
            Theme.refresh(); wm.preview = nil; wm.panel = "AppGrid"
        case .panelPluginStore:
            wm.preview = nil; wm.panel = "Plugin Store"
        case .panelLocalLinux:
            wm.preview = nil; wm.panel = LocalLinuxCompanion.panelName
        case .panelSetup:
            wm.openSetupTUI()
        case .panelNone:
            wm.dismiss()

        case .syncPull:
            guard wm.omarchySync.host != nil else { return .fail(422, "no sync host configured") }
            wm.omarchySync.pull()
        case .syncPush:
            guard wm.omarchySync.host != nil else { return .fail(422, "no sync host configured") }
            wm.omarchySync.push()
        }

        return .ok([
            "action": action.rawValue,
            "workspace": wm.desk.active + 1,
            "panel": wm.panel ?? NSNull(),
            "screensaver": wm.screensaver.isActive
        ])
    }

    private static func swapAdjacent(wm: WindowManager, forward: Bool) {
        guard let root = wm.desk.current.root else { return }
        let tiles = root.tiles
        guard tiles.count > 1,
              let focusID = wm.desk.current.focus,
              let idx = tiles.firstIndex(where: { $0.id == focusID }) else { return }
        let nextIdx = (idx + (forward ? 1 : tiles.count - 1)) % tiles.count
        wm.desk.current.root = root.swapping(tiles[idx], tiles[nextIdx])
    }

    // MARK: - Extended Tile Control (`move`, `fullscreen`, `resize`, `open`)

    static func tileMove(wm: WindowManager, id raw: String?, workspace targetNumber: Int) -> ControlReply {
        guard let tile = raw.map({ tile(wm, $0) }) ?? wm.currentTile else {
            return .fail(404, raw.map { "no tile \($0)" } ?? "no focused tile")
        }
        let targetIndex = targetNumber - 1
        guard wm.desk.spaces.indices.contains(targetIndex) else {
            return .fail(400, "workspace must be 1 to 9")
        }

        let sourceIndex = wm.desk.spaces.firstIndex { $0.root?.tiles.contains { $0.id == tile.id } == true }
        let fromScratchpad = wm.desk.scratchpad?.tile.id == tile.id

        if sourceIndex == targetIndex {
            wm.revealTile(tile.id)
            return .ok(["id": tile.id.uuidString, "workspace": targetNumber, "moved": false])
        }

        wm.flushNotes(tile.id)
        guard wm.desk.spaces[targetIndex].add(tile, in: wm.area) else {
            return .fail(409, "no room on workspace \(targetNumber)")
        }
        wm.desk.spaces[targetIndex].floatNewTile(tile.id, in: wm.area)

        if let sourceIndex {
            wm.desk.spaces[sourceIndex].focus = tile.id
            wm.desk.spaces[sourceIndex].close()
            wm.desk.spaces[sourceIndex].pruneFloating()
        } else if fromScratchpad {
            wm.desk.scratchpad = nil
        }

        wm.desk.active = targetIndex
        wm.desk.current.focus = tile.id
        wm.dismiss()
        return .ok([
            "id": tile.id.uuidString,
            "workspace": targetNumber,
            "fromWorkspace": sourceIndex.map { $0 + 1 } ?? NSNull(),
            "moved": true
        ])
    }

    static func tileFullscreen(wm: WindowManager, id raw: String?, fullscreen: Bool?, toggle: Bool) -> ControlReply {
        guard let tile = raw.map({ tile(wm, $0) }) ?? wm.currentTile else {
            return .fail(404, raw.map { "no tile \($0)" } ?? "no focused tile")
        }
        guard let spaceIndex = wm.desk.spaces.firstIndex(where: { $0.root?.tiles.contains { $0.id == tile.id } == true }) else {
            return .fail(422, "scratchpad cannot enter fullscreen")
        }
        wm.revealTile(tile.id)
        let current = wm.desk.spaces[spaceIndex].isFullscreen
        let desired = toggle ? !current : (fullscreen ?? !current)
        if desired != current {
            wm.desk.spaces[spaceIndex].toggleFullscreen()
        }
        return .ok([
            "id": tile.id.uuidString,
            "workspace": spaceIndex + 1,
            "fullscreen": wm.desk.spaces[spaceIndex].isFullscreen
        ])
    }

    static func tileResize(wm: WindowManager, id raw: String?, delta: Double) -> ControlReply {
        guard let tile = raw.map({ tile(wm, $0) }) ?? wm.currentTile else {
            return .fail(404, raw.map { "no tile \($0)" } ?? "no focused tile")
        }
        guard wm.desk.spaces.contains(where: { $0.root?.tiles.contains { $0.id == tile.id } == true }) else {
            return .fail(422, "scratchpad cannot be resized here")
        }
        let clamped = ControlTileResize.clamp(delta)
        wm.revealTile(tile.id)
        let horizontal: Direction = clamped >= 0 ? .right : .left
        let vertical: Direction = clamped >= 0 ? .down : .up
        let step = abs(clamped)
        var resized = wm.desk.current.resizeFocusedFloat(horizontal, step: CGFloat(step), in: wm.area)
        if !resized {
            resized = wm.desk.current.resize(horizontal, step: step, in: wm.area)
        }
        if !resized {
            resized = wm.desk.current.resize(vertical, step: step, in: wm.area)
        }
        return .ok([
            "id": tile.id.uuidString,
            "workspace": wm.desk.active + 1,
            "delta": clamped,
            "resized": resized
        ])
    }

    static func openExtended(wm: WindowManager, _ spec: ControlAction.Open) -> ControlReply? {
        switch spec.kind {
        case .gameStream:
            let preset: GameStreamPreset
            switch spec.app?.lowercased() {
            case "heroic": preset = .heroic
            case "desktop": preset = .desktop
            case "test-pattern": preset = .testPattern
            case "steam", nil: preset = .steam
            default: return .fail(400, "app must be steam, heroic, desktop or test-pattern")
            }
            var hostID: String?
            if let h = spec.host {
                guard let matched = wm.config.hosts?.first(where: { $0.name.caseInsensitiveCompare(h) == .orderedSame || $0.id == h }) else {
                    return .fail(404, "unknown host \(h)")
                }
                hostID = matched.id
            } else if let hosts = wm.config.hosts, hosts.count == 1 {
                hostID = hosts.first?.id
            }
            let req = GameStreamRequest(
                name: preset.title,
                host: hostID,
                preset: preset,
                bitrateMbps: GameStreamBitrate.stored(),
                resolution: GameStreamResolution.stored(),
                testPattern: preset == .testPattern
            )
            guard let id = wm.open(.gameStream, req.encoded(), overflow: true),
                  let tile = ShellSight.current(wm: wm, id) else {
                return .fail(409, wm.notice.isEmpty ? "no room for a new tile" : wm.notice)
            }
            let space = wm.desk.spaces.firstIndex { $0.root?.tiles.contains { $0.id == id } == true }
            return .ok([
                "id": id.uuidString,
                "workspace": (space ?? wm.desk.active) + 1,
                "kind": spec.kind.rawValue,
                "app": preset.rawValue,
                "title": wm.tileContexts[id]?.title ?? ShellSight.defaultTitle(tile.kind)
            ])

        case .localLinux:
            if let localHost = wm.config.hosts?.first(where: { LocalLinuxCompanion.isLocalhostAddress($0.hostname) }) {
                guard let id = wm.open(.terminal, localHost.id),
                      let tile = ShellSight.current(wm: wm, id) else {
                    return .fail(409, wm.notice.isEmpty ? "no room for a new tile" : wm.notice)
                }
                let space = wm.desk.spaces.firstIndex { $0.root?.tiles.contains { $0.id == id } == true }
                return .ok([
                    "id": id.uuidString,
                    "workspace": (space ?? wm.desk.active) + 1,
                    "kind": spec.kind.rawValue,
                    "host": localHost.name,
                    "title": wm.tileContexts[id]?.title ?? ShellSight.defaultTitle(tile.kind)
                ])
            } else {
                wm.preview = nil
                wm.panel = LocalLinuxCompanion.panelName
                return .ok([
                    "workspace": wm.desk.active + 1,
                    "kind": spec.kind.rawValue,
                    "panel": LocalLinuxCompanion.panelName
                ])
            }

        case .sketch:
            guard let id = wm.open(.pencil),
                  let tile = ShellSight.current(wm: wm, id) else {
                return .fail(409, wm.notice.isEmpty ? "no room for a new tile" : wm.notice)
            }
            let space = wm.desk.spaces.firstIndex { $0.root?.tiles.contains { $0.id == id } == true }
            return .ok([
                "id": id.uuidString,
                "workspace": (space ?? wm.desk.active) + 1,
                "kind": spec.kind.rawValue,
                "title": wm.tileContexts[id]?.title ?? ShellSight.defaultTitle(tile.kind)
            ])

        case .gameVibes:
            let slug = spec.slug ?? spec.name
            let openedID: UUID?
            if let slug, !slug.isEmpty {
                openedID = wm.openGame(slug) ?? wm.openGameVibes(openSlug: slug)
            } else {
                openedID = wm.openGameVibes()
            }
            guard let id = openedID, let tile = ShellSight.current(wm: wm, id) else {
                return .fail(409, wm.notice.isEmpty ? "could not open Game Vibes" : wm.notice)
            }
            let space = wm.desk.spaces.firstIndex { $0.root?.tiles.contains { $0.id == id } == true }
            return .ok([
                "id": id.uuidString,
                "workspace": (space ?? wm.desk.active) + 1,
                "kind": spec.kind.rawValue,
                "title": wm.tileContexts[id]?.title ?? ShellSight.defaultTitle(tile.kind)
            ])

        case .settings:
            let existing = wm.desk.current.root?.tiles.first(where: { $0.kind == .settings })?.id
            let id: UUID?
            if let existing {
                wm.desk.scratchpad?.visible = false
                wm.desk.current.focus = existing
                wm.dismiss()
                id = existing
            } else {
                id = wm.open(.settings)
            }
            guard let id, let tile = ShellSight.current(wm: wm, id) else {
                return .fail(409, wm.notice.isEmpty ? "no room for a new tile" : wm.notice)
            }
            let space = wm.desk.spaces.firstIndex { $0.root?.tiles.contains { $0.id == id } == true }
            return .ok([
                "id": id.uuidString,
                "workspace": (space ?? wm.desk.active) + 1,
                "kind": spec.kind.rawValue,
                "title": wm.tileContexts[id]?.title ?? ShellSight.defaultTitle(tile.kind)
            ])

        default:
            return nil
        }
    }

    // MARK: - Terminal Input (`POST /v1/terminal/input`)

    static func terminalInput(wm: WindowManager, input: ControlTerminalInput) -> ControlReply {
        guard let tile = input.id.map({ tile(wm, $0) }) ?? wm.currentTile else {
            return .fail(404, input.id.map { "no tile \($0)" } ?? "no focused tile")
        }
        guard tile.kind == .terminal else {
            return .fail(422, "not a terminal tile")
        }

        var didReconnect = false
        if input.reconnect {
            guard let session = DisplayCoordinator.shared.existingTerminal(for: tile.id) ?? wm.displays?.terminal(for: tile.id) else {
                return .fail(503, "terminal session unavailable")
            }
            guard session.host != nil else {
                return .fail(422, "terminal has no remote host to reconnect")
            }
            session.stop()
            session.connect()
            didReconnect = true
        }

        let bytes = input.payloadBytes
        if !bytes.isEmpty {
            NotificationCenter.default.post(
                name: Notification.Name("opad.quickTerminalInput"),
                object: tile.id,
                userInfo: ["data": bytes]
            )
        }

        return .ok([
            "id": tile.id.uuidString,
            "bytes": bytes.count,
            "reconnected": didReconnect
        ])
    }

    // MARK: - Instant Orientation (`GET /v1/what`)

    static func whatSnapshot(wm: WindowManager) -> [String: Any] {
        let defaults = UserDefaults.standard
        let screensaverIdle = defaults.object(forKey: ScreensaverState.preferenceKey) != nil
            ? max(0, defaults.integer(forKey: ScreensaverState.preferenceKey))
            : ScreensaverState.defaultIdleSeconds

        let focused: Any
        if !wm.lock.isLocked, let tile = wm.currentTile {
            let title = tile.isPrivate ? "" : (wm.tileContexts[tile.id]?.title ?? ShellSight.defaultTitle(tile.kind))
            focused = [
                "id": tile.id.uuidString,
                "kind": tile.kind.rawValue,
                "title": title
            ] as [String: Any]
        } else {
            focused = NSNull()
        }

        return [
            "workspace": wm.desk.active + 1,
            "focused": focused,
            "panel": wm.lock.isLocked ? NSNull() : (wm.panel ?? NSNull()),
            "theme": wm.theme.id,
            "themeName": wm.theme.name,
            "screensaverActive": wm.screensaver.isActive,
            "screensaverIdleSeconds": screensaverIdle,
            "locked": wm.lock.isLocked,
            "fullscreen": wm.desk.current.isFullscreen,
            "tileCount": wm.desk.current.root?.tiles.count ?? 0
        ]
    }

    // MARK: - On-Device Action Chains (`POST /v1/batch`)

    func runBatch(_ request: ControlBatchRequest) async -> ControlReply {
        var results: [[String: Any]] = []
        results.reserveCapacity(request.steps.count)
        var completed = 0
        var allOK = true

        for (index, step) in request.steps.enumerated() {
            let reply = await drive(step.action)
            let ok = reply.status < 300
            results.append([
                "index": index,
                "route": step.route.rawValue,
                "status": reply.status,
                "ok": ok,
                "body": reply.body
            ])
            if ok {
                completed += 1
            } else {
                allOK = false
                if request.stopOnError { break }
            }
            if request.delayMs > 0 && index + 1 < request.steps.count {
                try? await Task.sleep(for: .milliseconds(request.delayMs))
            }
        }

        let what = wm.map { Self.whatSnapshot(wm: $0) } ?? [:]
        return ControlReply(
            status: allOK ? 200 : 422,
            body: [
                "completed": completed,
                "total": request.steps.count,
                "results": results,
                "what": what
            ]
        )
    }
}
