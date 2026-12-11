import Foundation

/// Action items presented in the 1-row Omarchy contextual touch bar beneath Waybar
/// when tapping the focused tile title.
struct WaybarContextAction: Identifiable, Equatable {
    enum Kind: String, Equatable {
        case webBack = "web-back"
        case webForward = "web-forward"
        case webReload = "web-reload"
        case webURL = "web-url"
        case webDevTools = "web-console"
        case terminalPaste = "terminal-paste"
        case terminalClear = "terminal-clear"
        case terminalZoomOut = "terminal-zoom-out"
        case terminalZoomIn = "terminal-zoom-in"
        case copy = "tile-copy"
        case sendToTerminal = "tile-send-to-terminal"
        case reconnect = "remote-reconnect"
        case headers = "minimal"
        case monocle = "monocle"
        case close = "close"
    }

    let kind: Kind
    let title: String
    let isActive: Bool
    let isDestructive: Bool

    var id: String { kind.rawValue }

    init(_ kind: Kind, title: String, isActive: Bool = false, isDestructive: Bool = false) {
        self.kind = kind
        self.title = title
        self.isActive = isActive
        self.isDestructive = isDestructive
    }
}

enum WaybarContextBarModel {
    static func actions(
        for kind: TileKind,
        showsHeaders: Bool = false,
        isMonocle: Bool = false
    ) -> [WaybarContextAction] {
        let common: [WaybarContextAction] = [
            WaybarContextAction(.headers, title: "Headers", isActive: showsHeaders),
            WaybarContextAction(.monocle, title: "Monocle", isActive: isMonocle),
            WaybarContextAction(.close, title: "Close", isDestructive: true)
        ]

        switch kind {
        case .web:
            return [
                WaybarContextAction(.webBack, title: "← Back"),
                WaybarContextAction(.webForward, title: "→ Fwd"),
                WaybarContextAction(.webReload, title: "Reload"),
                WaybarContextAction(.webURL, title: "URL (⌘L)"),
                WaybarContextAction(.webDevTools, title: "DevTools")
            ] + common
        case .terminal:
            return [
                WaybarContextAction(.terminalPaste, title: "Paste"),
                WaybarContextAction(.terminalClear, title: "Clear"),
                WaybarContextAction(.terminalZoomOut, title: "Zoom −"),
                WaybarContextAction(.terminalZoomIn, title: "Zoom +")
            ] + common
        case .pencil, .notes:
            return [
                WaybarContextAction(.copy, title: "Copy"),
                WaybarContextAction(.sendToTerminal, title: "Send to terminal")
            ] + common
        case .remoteDisplay, .gameStream:
            return [
                WaybarContextAction(.reconnect, title: "Reconnect")
            ] + common
        case .settings, .share, .files, .calculator, .viewer, .codex:
            return common
        }
    }
}
