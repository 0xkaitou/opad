import UIKit

/// The hostless first run: the Dock's Terminal arrow and the commands the local terminal hands to OPad.
extension WindowManager {
    var anyTileOpen: Bool { desk.spaces.contains { $0.root != nil } || desk.scratchpad != nil }
    /// Every open window's kind, the dropdown scratchpad included.
    var openTileKinds: [TileKind] {
        desk.spaces.flatMap { $0.root?.tiles.map(\.kind) ?? [] } + (desk.scratchpad.map { [$0.tile.kind] } ?? [])
    }
    var hasSSHHosts: Bool { !(config.hosts ?? []).isEmpty }

    /// Called whenever the desk or config changes: the arrow goes for good once a Terminal opens.
    func noteTerminalArrowProgress() {
        guard !terminalArrowDismissed,
              TerminalOnboarding.dismissesArrow(openKinds: openTileKinds) else { return }
        terminalArrowDismissed = true
    }

    /// Every dark stock theme, as (id, isLight) for the pure picker.
    static var stockThemeChoices: [(id: String, isLight: Bool)] {
        Theme.all.filter { $0.id.hasPrefix("builtin:") }.map { ($0.id, $0.isLight) }
    }

    /// Switches to another random dark stock theme without closing anything; returns its name.
    @discardableResult func switchToRandomDarkTheme() -> String? {
        guard let id = TerminalOnboarding.randomDarkTheme(Self.stockThemeChoices, excluding: desk.theme) else { return nil }
        desk.theme = id
        UserDefaults.standard.set(id, forKey: "theme.id")
        return Theme.current(id).name
    }

    /// A saved host the demo shell's `ssh user@host` names, by user and host name or alias.
    func savedHost(for target: DemoShell.SSHTarget) -> Host? {
        (config.hosts ?? []).first { h in
            h.username == target.user && (h.hostname == target.host || h.name == target.host) && (target.port == nil || h.port == target.port)
        }
    }

    /// `ssh user@host` from the local terminal: saves the host with its password and points the tile at it.
    func saveTerminalHost(_ target: DemoShell.SSHTarget, password: String, tile: UUID) throws -> Host {
        let host = Host(name: target.host, hostname: target.host, username: target.user, port: target.port)
        try Vault.save(Data(password.utf8), "password/" + host.id)
        var hosts = config.hosts ?? []
        hosts.removeAll { $0.id == host.id }
        hosts.append(host)
        config.hosts = hosts
        try saveConfig()
        setTileAddress(host.id, for: tile)
        return host
    }

    /// Records which host a terminal tile talks to, so a relaunch reconnects it.
    func setTileAddress(_ address: String?, for id: UUID) {
        if desk.scratchpad?.tile.id == id { desk.scratchpad?.tile.address = address; return }
        for i in desk.spaces.indices where desk.spaces[i].root?.tiles.contains(where: { $0.id == id }) == true {
            desk.spaces[i].root = desk.spaces[i].root?.replacing(id) {
                var updated = $0
                updated.address = address
                updated.onboardingLocal = nil
                return .leaf(updated)
            }
            return
        }
    }

    /// Omarchy Menu › Setup › Send OPad Setup to Agent. In a live SSH terminal it types the one-line prompt at the
    /// cursor (no Enter, so the user reviews it in their agent first); anywhere else it copies the prompt.
    func sendAgentSetupPrompt() {
        if let tile = currentTile, tile.kind == .terminal, let session = remote.sessions[tile.id], session.connected, !session.demo {
            NotificationCenter.default.post(name: Notification.Name("opad.quickTerminalInput"), object: tile.id,
                                            userInfo: ["data": Data(DemoShell.agentPromptLine.utf8)])
            return
        }
        AppPasteboard.board.string = DemoShell.agentPrompt
        notice = "Copied OPad setup prompt — open SSH + your agent and paste"
    }

    /// Opens the interactive ANSI Setup & Permissions TUI inside a local terminal tile.
    func openSetupTUI() {
        if let tile = currentTile, tile.kind == .terminal,
           let session = remote.sessions[tile.id], (!session.connected || session.demo) {
            NotificationCenter.default.post(name: Notification.Name("opad.openSetupTUI"), object: tile.id)
            return
        }
        let tile = Tile(kind: .terminal, address: nil, onboardingLocal: true)
        pendingSetupTUITile = tile.id
        place(tile, overflow: true)
    }

    /// The OPad side of a demo-shell command: what it does, and the lines the terminal prints.
    func runTerminalOnboarding(_ command: DemoShell.Command) -> [String] {
        let glyph = leader.glyph
        switch command {
        case .setup:
            return []
        case .connect:
            run("Settings / Hosts")
            return DemoShell.connectOpened(leader: glyph)
        case .agent:
            AppPasteboard.board.string = DemoShell.agentPrompt
            return DemoShell.agentCopied(leader: glyph)
        case .esc:
            graveAsEscape.toggle()
            do { try saveConfig() } catch { notice = "Could not save settings" }
            return DemoShell.escToggled(graveAsEscape)
        case .theme:
            guard let name = switchToRandomDarkTheme() else { return ["No other dark theme is installed."] }
            return DemoShell.themeSwitched(name, leader: glyph)
        case .keys:
            run("Keybindings")
            return DemoShell.keysOpened
        case .ssh:
            return []
        }
    }
}
