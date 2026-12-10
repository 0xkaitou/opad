import Foundation

/// Nerd Font (Material Design) glyph for each Command palette row, so the left icon column is never empty
/// and matches the filled Nerd glyphs used everywhere else in the shell (no outline SF Symbols).
/// Pure and table-driven so it is unit-tested; bespoke glyphs for TUI apps and well-known sites.
enum PaletteIcon {
    private static func g(_ code: UInt32) -> String { String(UnicodeScalar(code).map(Character.init) ?? "?") }

    static let terminal = g(0xf018d), web = g(0xf059f), fallback = g(0xf0054), magnify = g(0xf0349)

    private static let tui: [String: String] = [
        "btop": g(0xf0128), "htop": g(0xf0ee0), "nvim": g(0xf1353), "vim": g(0xf1353),
        "lazygit": g(0xf062c), "lazydocker": g(0xf03d6), "yazi": g(0xf024b), "fastfetch": g(0xf02fd),
        "k9s": g(0xf0f58), "tmux": g(0xf0bcc), "ranger": g(0xf024b), "mc": g(0xf024b)
    ]
    private static let sites: [(String, String)] = [
        ("youtube", g(0xf0567)), ("github", g(0xf062c)),
        ("gmail", g(0xf01f0)), ("mail", g(0xf01f0)), ("calendar", g(0xf00ed)), ("maps", g(0xf034d)),
        ("chatgpt", g(0xf0369)), ("claude", g(0xf0369)), ("whatsapp", g(0xf0369)),
        ("x.com", g(0xf0369)), ("twitter", g(0xf0369)), ("reddit", g(0xf044d)),
        ("spotify", g(0xf0387)), ("netflix", g(0xf0381)), ("figma", g(0xf1353)), ("notion", g(0xf039e)),
        ("docs", g(0xf039e)), ("drive", g(0xf02b6)), ("zoom", g(0xf0567)), ("discord", g(0xf028c))
    ]
    private static let actions: [String: String] = [
        "New terminal": g(0xf018d), "Open browser": g(0xf059f), "New sketch": g(0xf03eb), "New notes": g(0xf039e),
        "Apps › Linux GUI app…": g(0xf05af), "Omarchy Menu": g(0xf035c), "Switch theme": g(0xf03d8),
        "Toggle monocle": g(0xf0293), "True fullscreen": g(0xf0293),
        "Toggle split": g(0xf0bcc), "Close tile": g(0xf0157), "Toggle headers": g(0xf056e),
        "Toggle scratchpad": g(0xf0f58), "Move to or from scratchpad": g(0xf0f58),
        "Keybindings": g(0xf030c), "Run setup again": g(0xf05b7), "Capture": g(0xf0100), "Capture to Pencil (annotate)": g(0xf0100), "Capture modes": g(0xf0100),
        "Capture workspace": g(0xf0100), "Cycle wallpaper": g(0xf02e9), "Start screensaver": g(0xf02e9),
        "Clipboard history": g(0xf014d), "Toggle Do Not Disturb": g(0xf009b), "Replay notifications": g(0xf009a),
        "Voice dictation": g(0xf036c), "Connect to tailnet…": g(0xf0317), "Settings / Hosts": g(0xf0493),
        "Send image to terminal": g(0xf02e9), "Export canvas": g(0xf02e9)
    ]

    static func symbol(title: String, key: String?) -> String {
        if let symbol = actions[title] { return symbol }
        if title.hasPrefix("Wi-Fi") || title.lowercased().contains("wireless") { return g(0xf05a9) }
        if title.hasPrefix("Workspace") { return g(0xf056e) }
        if title.hasPrefix("Focus") { return g(0xf0293) }
        if title.hasPrefix("Note ·") { return g(0xf039e) }
        if title.hasPrefix("Theme ·") { return g(0xf03d8) }
        if title.hasPrefix("SSH ·") { return g(0xf07b7) }
        if title.hasPrefix("GUI ·") { return g(0xf05af) }
        if let key, key.hasPrefix("tui:") {
            let name = key.dropFirst(4).lowercased()
            return tui[name] ?? tui.first(where: { name.contains($0.key) })?.value ?? terminal
        }
        if let key, key.hasPrefix("web:") {
            let name = key.dropFirst(4).lowercased()
            return sites.first(where: { name.contains($0.0) })?.1 ?? web
        }
        if title.hasPrefix("Send") || title.hasPrefix("Swap") || title.hasPrefix("swap") { return g(0xf04e1) }
        if title.hasPrefix("resize") { return g(0xf0349) }
        if title == "left" { return g(0xf004d) }
        if title == "right" { return g(0xf0054) }
        if title == "up" { return g(0xf005d) }
        if title == "down" { return g(0xf0045) }
        return fallback
    }
}
