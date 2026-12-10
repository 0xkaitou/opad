import Foundation

/// First boot (with or without a seeded SSH host): a clean desktop in a random dark stock theme, and an accent arrow over the Dock's
/// Terminal slot until the user opens a Terminal. Other windows (Browser, Files, Notes, games) leave it pointing. The terminal itself then carries the onboarding (`DemoShell`).
enum TerminalOnboarding {
    static let arrowDismissedKey = "onboarding.terminalArrowDismissed"
    static let arrowTitle = "Get Started"
    static func arrowHint(leader: String) -> String { "Click here or press \(leader) + Return" }
    /// The arrow's entrance: it rises 14 pt out from the Dock's edge while fading in, over 420 ms. Reduce Motion: no travel.
    static let arrowRise: CGFloat = 14
    static let arrowInMilliseconds = 420
    static func arrowRise(motion: Bool) -> CGFloat { motion ? arrowRise : 0 }

    /// What the arrow's visibility depends on.
    struct ArrowContext: Equatable {
        var dismissed = false
        var compact = false
        var fullscreen = false
        var panelOpen = false
        var dockShown = true
        /// First boot holds the arrow back until the desktop has had its clean pause (`SplashModel`).
        var ready = true
    }

    static func arrowVisible(_ c: ArrowContext) -> Bool {
        c.ready && !c.dismissed && !c.compact && !c.fullscreen && !c.panelOpen && c.dockShown
    }

    /// The arrow goes away for good only once a Terminal opens (a tile, the dropdown, an SSH or demo shell). Browser,
    /// Files, Notes or a game leave it pointing at the Terminal; it never takes a touch, so it blocks nothing. A saved or
    /// seeded host alone does not dismiss it either: a pre-paired first boot is still taught to open the Terminal.
    static func dismissesArrow(openKinds: [TileKind]) -> Bool { openKinds.contains(.terminal) }

    /// The dock slot (counting the leading Apps slot) the arrow points at: the Terminal launcher, else nil (centre).
    static func arrowSlot(itemIDs: [String], leadingSlots: Int) -> Int? {
        itemIDs.firstIndex { $0 == "pin:terminal" || $0 == "terminal" }.map { $0 + leadingSlots }
    }

    /// The 11 pt footer note under a terminal is only for a live SSH connection's progress ("Waiting for sign-in"),
    /// never for the local shell, whose instructions live in the terminal itself.
    static func showsFooterNote(_ note: String, demo: Bool, hasHost: Bool) -> Bool { !note.isEmpty && !demo && hasHost }

    /// A genuinely fresh first run: no theme chosen yet and not a test launch. A host pre-seeded by
    /// `setup-mac.sh --seed-host` still gets the random dark theme.
    static func picksRandomTheme(savedThemeID: String?, testLaunch: Bool) -> Bool {
        (savedThemeID ?? "").isEmpty && !testLaunch
    }

    /// A random dark theme from `themes` (id, isLight), never `current` when another is available.
    static func randomDarkTheme<G: RandomNumberGenerator>(_ themes: [(id: String, isLight: Bool)], excluding current: String?,
                                                          using generator: inout G) -> String? {
        let dark = themes.filter { !$0.isLight }.map(\.id)
        let others = dark.filter { $0 != current }
        return (others.isEmpty ? dark : others).randomElement(using: &generator)
    }

    static func randomDarkTheme(_ themes: [(id: String, isLight: Bool)], excluding current: String?) -> String? {
        var generator = SystemRandomNumberGenerator()
        return randomDarkTheme(themes, excluding: current, using: &generator)
    }
}

/// Inline ANSI terminal output for SSH connection progress, errors, and disconnects (replaces cramped bottom overlay rails).
enum TerminalInlineMessage {
    enum DisconnectedCommand: Equatable {
        case reconnect
        case setup
        case ssh(String)
        case clear
        case unknown(String)
    }

    static let prompt = "\u{1b}[36m~ >\u{1b}[0m "

    static func connecting(hostLabel: String) -> String {
        "\r\n\u{1b}[2mssh: connecting to \(hostLabel)…\u{1b}[0m\r\n"
    }

    static func waiting(hint: String) -> String {
        "\u{1b}[33m\(hint)\u{1b}[0m\r\n"
    }

    static func error(hostLabel: String, message: String) -> String {
        let clean = message
            .replacingOccurrences(of: " · Reconnect", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return "\r\n\u{1b}[31mssh: \(hostLabel) — \(clean)\u{1b}[0m\r\n\u{1b}[2mPress Enter to reconnect, or type /setup\u{1b}[0m\r\n" + prompt
    }

    static func disconnected(hostLabel: String) -> String {
        "\r\n\u{1b}[33mssh: disconnected from \(hostLabel)\u{1b}[0m\r\n\u{1b}[2mPress Enter to reconnect, or type /setup\u{1b}[0m\r\n" + prompt
    }

    static func parseDisconnected(_ raw: String) -> DisconnectedCommand {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return .reconnect }
        let lower = trimmed.lowercased()
        if lower == "/setup" || lower == "setup" { return .setup }
        if lower == "clear" { return .clear }
        if lower.hasPrefix("ssh ") {
            let target = trimmed.dropFirst(4).trimmingCharacters(in: .whitespacesAndNewlines)
            if !target.isEmpty { return .ssh(target) }
        }
        return .unknown(trimmed)
    }
}
