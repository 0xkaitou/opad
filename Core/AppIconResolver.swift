import Foundation

/// How an app is drawn in the AppGrid, the Omarchy Menu › Apps list and the dock.
enum AppIcon: Equatable {
    /// A bundled full-colour PNG from upstream Omarchy `applications/icons/` (resource name, no extension).
    case image(String)
    /// A JetBrainsMono Nerd Font glyph, for apps upstream ships no PNG for.
    case glyph(String)
    /// An initial-letter tile, for user-added apps the shell knows nothing about.
    case monogram(String)
    /// The user's own PNG in `Documents/icons/` (absolute path) at a folder revision, so a replaced file is redrawn.
    case file(String, Int)
}

/// The one lookup from an app to its icon. Stock apps map by name to the upstream PNG their `.desktop` file names
/// (`Icon=` in Omarchy `applications/*.desktop`); apps upstream draws from a system icon theme get a Nerd Font glyph.
enum AppIconResolver {
    /// The user's own PNGs in Documents/icons/ for the config's apps; set by the shell when the config or the folder changes.
    static var user = UserAppIcons()

    private static func g(_ code: UInt32) -> String { String(UnicodeScalar(code).map(Character.init) ?? "?") }

    /// App name (lowercased) → bundled PNG in `Resources/AppIcons/` (upstream file name, spaces dashed, `appicon-` prefix).
    static let images: [String: String] = [
        "amap": "appicon-amap",
        "basecamp": "appicon-basecamp",
        "bilibili": "appicon-bilibili",
        "chatgpt": "appicon-chatgpt",
        "deepseek": "appicon-omarchy-agent-dsh",          // DeepSeek.desktop: Icon=omarchy-agent-dsh
        "discord": "appicon-omarchy-discord",
        "google contacts": "appicon-google-contacts",
        "google maps": "appicon-google-maps",
        "google messages": "appicon-google-messages",
        "google photos": "appicon-google-photos",
        "hey": "appicon-hey",
        "netflix": "appicon-netflix",
        "qwen": "appicon-omarchy-agent-qwen",
        "spotify": "appicon-omarchy-spotify",
        "weibo": "appicon-weibo",
        "whatsapp": "appicon-whatsapp",
        "x": "appicon-x",
        "youtube": "appicon-youtube",
        "zoom": "appicon-zoom",
        "lazydocker": "appicon-docker",
        "browser": "appicon-omarchy-browser",
        "terminal": "appicon-omarchy-terminal"
    ]

    /// App name (lowercased) → Nerd Font codepoint, each checked for non-empty ink in the bundled font.
    static let glyphCodepoints: [String: UInt32] = [
        "activity monitor": 0xF04C5,   // md-speedometer
        "htop": 0xF0430,               // md-pulse
        "neovim": 0xE6AE,              // custom-neovim
        "lazygit": 0xF02A2,            // md-git
        "yazi": 0xF0770,               // md-folder_open
        "fastfetch": 0xF140B,          // md-lightning_bolt
        "k9s": 0xF10FE,                // md-kubernetes
        "sketch": 0xF0F49,             // md-draw
        "new notes": 0xF082E,          // md-notebook
        "files": 0xF0256,              // md-folder-outline (Folio)
        "codex": 0xF06A9,              // md-robot (Codex)
        "calculator": 0xF00EC,         // md-calculator
        "private browser": 0xF05F9,    // md-incognito
        "game vibes": 0xF02B4,         // md-google_controller
        "linux gui app": 0xF31A,       // linux-tux
        "steam (120hz)": 0xF04D3,              // md-steam
        "heroic (120hz)": 0xF04E5,             // md-sword
        "remote desktop (120hz)": 0xF0379,     // md-monitor
        "stream test pattern (120hz)": 0xF0EB5, // md-gamepad_square
        "geforce now": 0xF061A,                // md-chip
        "xbox cloud gaming": 0xF05B9,          // md-microsoft_xbox
        "local linux": 0xF0EC0                 // md-penguin
    ]

    /// Web-app host suffix → app name, so a running web-app window finds its icon from its URL.
    static let hosts: [(String, String)] = [
        ("chatgpt.com", "ChatGPT"), ("chat.openai.com", "ChatGPT"), ("deepseek.com", "DeepSeek"),
        ("discord.com", "Discord"), ("contacts.google.com", "Google Contacts"), ("maps.google.com", "Google Maps"),
        ("messages.google.com", "Google Messages"), ("photos.google.com", "Google Photos"), ("hey.com", "HEY"),
        ("netflix.com", "Netflix"), ("spotify.com", "Spotify"), ("whatsapp.com", "WhatsApp"), ("x.com", "X"),
        ("twitter.com", "X"), ("youtube.com", "YouTube"), ("zoom.us", "Zoom"), ("37signals.com", "Basecamp"),
        ("basecamp.com", "Basecamp"), ("qianwen.com", "Qwen"), ("amap.com", "Amap"), ("bilibili.com", "Bilibili"),
        ("weibo.com", "Weibo"), ("play.geforcenow.com", "GeForce NOW")
    ]

    /// Host suffix + path prefix → app name, for web apps served under a path of a shared host.
    static let paths: [(String, String, String)] = [
        ("google.com", "/maps", "Google Maps"),
        ("play.xbox.com", "", "Xbox Cloud Gaming"),
        ("xbox.com", "/play", "Xbox Cloud Gaming")
    ]

    /// Every PNG the resolver can return.
    static var bundledImageNames: Set<String> { Set(images.values) }

    /// The known icon for an app name, or nil when the shell has none.
    static func known(app name: String) -> AppIcon? {
        let key = normalized(name)
        if let image = images[key] { return .image(image) }
        if let code = glyphCodepoints[key] { return .glyph(g(code)) }
        return nil
    }

    /// The icon for an app name: its known icon, else an initial-letter tile.
    static func icon(app name: String) -> AppIcon {
        known(app: name) ?? .monogram(monogram(name))
    }

    /// The icon for a web-app URL (a running web-app window), when its host is a known app.
    /// A running window's icon: a configured web app's own PNG (most specific URL first), then the shell's.
    static func running(webURL: String?) -> AppIcon? {
        guard let app = user.webApp(for: webURL) else { return icon(webURL: webURL) }
        // Batch B P2 (Product Law 3): a configured web app is always itself: its PNG, the shell's icon for its host or
        // name, else its initial, never the Browser glyph.
        return user.icon(kind: .web, name: app.name) ?? icon(webURL: webURL) ?? icon(app: app.name)
    }

    /// A running TUI window's icon: a configured TUI app's own PNG, then the shell's.
    static func running(tui title: String) -> AppIcon? {
        user.icon(kind: .tui, name: title) ?? known(app: title)
    }

    /// R24k w-L5: a configured GUI app (launcher row, menu, AppGrid, its running window): its own PNG, then the shell's.
    static func gui(_ name: String) -> AppIcon {
        user.icon(kind: .gui, name: name) ?? icon(app: name)
    }

    static func icon(webURL: String?) -> AppIcon? {
        guard let raw = webURL, let url = URL(string: raw), let host = url.host?.lowercased() else { return nil }
        // Apps that live under a path of a shared host (google.com/maps).
        for (suffix, path, name) in paths where (host == suffix || host.hasSuffix("." + suffix))
            && (url.path == path || url.path.hasPrefix(path + "/")) { return known(app: name) }
        for (suffix, name) in hosts where host == suffix || host.hasSuffix("." + suffix) { return known(app: name) }
        return nil
    }

    /// The icon for an Omarchy Menu row. Apps-section launchers resolve by name; every other row keeps its own glyph.
    /// Nil only for a non-app row with no glyph.
    static func icon(for item: OmarchyMenuItem) -> AppIcon? {
        if item.id.hasPrefix("apps.") {
            switch item.id {
            case "apps.terminal": return icon(app: "Terminal")
            case "apps.codex": return icon(app: "Codex")
            case "apps.browser": return icon(app: "Browser")
            case "apps.sketch": return icon(app: "Sketch")
            case "apps.notes": return icon(app: "New notes")
            case "apps.gui": return icon(app: "Linux GUI app")
            default:
                // A configured app's own PNG in Documents/icons/ comes before anything the shell ships.
                if item.id.hasPrefix("apps.tui."), let custom = user.icon(kind: .tui, name: item.label) { return custom }
                if item.id.hasPrefix("apps.web."), let custom = user.icon(kind: .web, name: item.label) { return custom }
                if item.id.hasPrefix("apps.gui.") { return gui(item.label) }
                if let known = known(app: item.label) { return known }
                // A user's own menu extension keeps the glyph it chose.
                if item.id.hasPrefix("apps.tui.") || item.id.hasPrefix("apps.web.") || item.icon.isEmpty {
                    return .monogram(monogram(item.label))
                }
                return .glyph(item.icon)
            }
        }
        if item.id.hasPrefix("ext.apps.") {
            if let known = known(app: item.label) { return known }
            return item.icon.isEmpty ? .monogram(monogram(item.label)) : .glyph(item.icon)
        }
        return item.icon.isEmpty ? nil : .glyph(item.icon)
    }

    /// First letter or digit of the name, uppercased; "?" when there is none.
    /// Batch B r3 P1: a running configured app (web app, TUI) with no picture shows its initial in the Dock, never the
    /// kind's badge (the Browser globe); a plain window keeps the kind's badge.
    static func dockIcon(resolved: AppIcon?, name: String?) -> AppIcon? {
        if let resolved { return resolved }
        guard let name, !name.isEmpty else { return nil }
        return .monogram(monogram(name))
    }

    static func monogram(_ name: String) -> String {
        guard let c = name.first(where: { $0.isLetter || $0.isNumber }) else { return "?" }
        return String(c).uppercased()
    }

    private static func normalized(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            .replacingOccurrences(of: "…", with: "")
            .trimmingCharacters(in: .whitespaces)
    }
}

/// An AppGrid cell's name. A menu row's "…" says it opens a prompt; under a grid icon it reads as a name cut short,
/// so the grid drops it ("Linux GUI app…" → "Linux GUI app").
enum AppGridLabel {
    static func text(_ label: String) -> String {
        var text = label.trimmingCharacters(in: .whitespaces)
        while text.hasSuffix("…") || text.hasSuffix("...") {
            text = String(text.dropLast(text.hasSuffix("…") ? 1 : 3)).trimmingCharacters(in: .whitespaces)
        }
        return text.isEmpty ? label : text
    }
}
