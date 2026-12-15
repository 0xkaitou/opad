import Foundation
import UIKit

enum KeybindingCategory: String, CaseIterable, Identifiable, Equatable {
    case workspacesTiling = "Workspaces & Tiling"
    case launchersApps = "Launchers & Apps"
    case terminalSSH = "Terminal & SSH"
    case captureDelight = "Capture & Delight"
    case displaySystem = "Display & System"

    var id: String { rawValue }
}

struct KeybindingEntry: Identifiable, Equatable {
    let id: String
    let title: String
    let action: String
    let category: KeybindingCategory
    let shortcut: String
    let keywords: String
    let probeSignature: String?

    init(
        id: String,
        title: String,
        action: String,
        category: KeybindingCategory,
        shortcut: String,
        keywords: String = "",
        probeSignature: String? = nil
    ) {
        self.id = id
        self.title = title
        self.action = action
        self.category = category
        self.shortcut = shortcut
        self.keywords = keywords
        self.probeSignature = probeSignature
    }
}

struct KeybindingSection: Identifiable, Equatable {
    let category: KeybindingCategory
    let items: [KeybindingEntry]
    var id: KeybindingCategory { category }
}

enum KeybindingsCatalog {
    static func entries(
        leader: WMLeader,
        graveAsEscape: Bool = false,
        dictationHotkey: DictationHotkey = .optionShiftX
    ) -> [KeybindingEntry] {
        let g = leader.glyph
        var list: [KeybindingEntry] = []

        // 1. Workspaces & Tiling
        list += [
            entry(forAction: "ws1", title: "Switch workspace 1–9", overrideShortcut: "\(g) 1–9", category: .workspacesTiling, keywords: "workspace switch desktop 1 2 3 4 5 6 7 8 9", leader: leader),
            KeybindingEntry(id: "gesture-workspace-touch", title: "Swipe workspace (touchscreen / trackpad)", action: "gesture-workspace-touch", category: .workspacesTiling, shortcut: "3-finger ← / →", keywords: "swipe gesture touch touchscreen trackpad touchpad workspace switch screen"),
            KeybindingEntry(id: "gesture-workspace-trackpad-waybar", title: "Swipe workspace on the bar (trackpad)", action: "gesture-workspace-trackpad-waybar", category: .workspacesTiling, shortcut: "2-finger ← / → on bar", keywords: "swipe gesture trackpad touchpad top bar workspace switch"),
            KeybindingEntry(id: "gesture-workspace-trackpad-option", title: "Swipe workspace anywhere (trackpad)", action: "gesture-workspace-trackpad-option", category: .workspacesTiling, shortcut: "⌥ + 2-finger ← / →", keywords: "swipe gesture trackpad touchpad option alt workspace switch screen"),
            entry(forAction: "send1", title: "Move tile to workspace 1–9", overrideShortcut: "\(g) ⇧ 1–9", category: .workspacesTiling, keywords: "send move workspace 1 2 3 4 5 6 7 8 9", leader: leader),
            entry(forAction: "left", title: "Focus left / down / up / right", overrideShortcut: "\(g) ← ↓ ↑ →", category: .workspacesTiling, keywords: "focus move direction arrows left down up right", leader: leader),
            entry(forAction: "swap-left", title: "Swap tile left / down / up / right", overrideShortcut: "\(g) ⇧ ← ↓ ↑ →", category: .workspacesTiling, keywords: "swap reorder direction arrows", leader: leader),
            entry(forAction: "resize-left", title: "Resize tile (5% / fine 1%)", overrideShortcut: "\(g) ⌃ [⇧] ← ↓ ↑ →", category: .workspacesTiling, keywords: "resize split width height fine arrows", leader: leader),
            entry(forAction: "togglesplit", title: "Toggle split orientation", overrideShortcut: "\(g) J / \(g) \\", category: .workspacesTiling, keywords: "split horizontal vertical layout", leader: leader),
            entry(forAction: "popout-toggle", title: "Float window above the tiles / tuck it back", category: .workspacesTiling, keywords: "float pop out window tiled single", leader: leader),
            entry(forAction: "popout-pin", title: "Pin pop-out window across workspaces", category: .workspacesTiling, keywords: "pin pip picture floating follow workspaces", leader: leader),
            KeybindingEntry(id: "tile-private", title: "Hide window from agents (private) / show it again", action: "tile-private", category: .workspacesTiling, shortcut: "Omarchy Menu › System", keywords: "private hide agent screenshot privacy redact window"),
            entry(forAction: "layout", title: "Cycle layout (tiling / floating / scrolling)", category: .workspacesTiling, keywords: "floating tiling layout dwindle windows titlebar", leader: leader),
            KeybindingEntry(id: "tray", title: "Show / hide bar tray drawer", action: "tray", category: .displaySystem, shortcut: "tap ‹ on the bar", keywords: "tray drawer chevron bar waybar extras expand collapse"),
            entry(forAction: "lock", title: "Lock screen", category: .displaySystem, keywords: "lock screen secure face id touch id pin", leader: leader),
            entry(forAction: "dock", title: "Show / hide dock", category: .workspacesTiling, keywords: "dock launcher floating minimized apps", leader: leader),
            entry(forAction: "minimize", title: "Minimize floating window to dock", category: .workspacesTiling, keywords: "minimize dock floating hide window", leader: leader),
            entry(forAction: "unminimize", title: "Restore minimized window", category: .workspacesTiling, keywords: "restore minimized dock floating window", leader: leader),
            entry(forAction: "monocle", title: "Toggle monocle (maximize, keeps the bar)", category: .workspacesTiling, keywords: "maximize focus single tile tiled fullscreen", leader: leader),
            entry(forAction: "fullscreen", title: "Fullscreen (hides the bar)", category: .workspacesTiling, keywords: "fullscreen hide waybar immersive", leader: leader),
            entry(forAction: "scratchpad", title: "Toggle scratchpad", category: .workspacesTiling, keywords: "floating overlay terminal scratch", leader: leader),
            entry(forAction: "move-scratchpad", title: "Move tile to / from scratchpad", category: .workspacesTiling, keywords: "scratchpad stash pop", leader: leader),
            entry(forAction: "cycle-next", title: "Cycle focus next / previous", overrideShortcut: "\(g) ] / [", category: .workspacesTiling, keywords: "next prev cycle tile focus", leader: leader),
            entry(forAction: "close", title: "Close focused tile", overrideShortcut: "\(g) W / \(g) Q", category: .workspacesTiling, keywords: "kill quit close window", leader: leader)
        ]

        // 2. Launchers & Apps
        list += [
            entry(forAction: "AppGrid", title: "App grid", category: .launchersApps, keywords: "walker launcher search apps", leader: leader),
            entry(forAction: "Emojis", title: "Emoji picker", category: .launchersApps, keywords: "emoji symbols insert", leader: leader),
            entry(forAction: "Omarchy Menu", title: "Omarchy Menu", category: .launchersApps, keywords: "menu apps style setup system", leader: leader),
            entry(forAction: "terminal", title: "New terminal", category: .launchersApps, keywords: "shell ssh console alacritty", leader: leader),
            entry(forAction: "web", title: "Open browser", category: .launchersApps, keywords: "browser web safari url", leader: leader),
            entry(forAction: "pencil", title: "New sketch", category: .launchersApps, keywords: "pencil drawing canvas", leader: leader),
            entry(forAction: "notes", title: "New notes", category: .launchersApps, keywords: "markdown scratchpad editor", leader: leader),
            entry(forAction: "browser-private", title: "Private browser", category: .launchersApps, keywords: "incognito private browser web ephemeral", leader: leader),
            entry(forAction: "calculator", title: "Calculator", category: .launchersApps, keywords: "calc math arithmetic qalculate", leader: leader),
            entry(forAction: "files", title: "Files", category: .launchersApps, keywords: "folio file manager browser folders sftp trash", leader: leader),
            entry(forAction: "gui-app", title: "Linux GUI app", category: .launchersApps, keywords: "xpra wayvnc remote gui stream", leader: leader),
            entry(forAction: "web-console", title: "Toggle Web DevTools", category: .launchersApps, keywords: "console inspector web devtools", leader: leader),
            KeybindingEntry(id: "web-url", title: "Focus browser URL", action: "web-url", category: .launchersApps, shortcut: "⌘ L", keywords: "browser address bar url"),
            KeybindingEntry(id: "web-nav", title: "Browser back / forward / reload", action: "web-reload", category: .launchersApps, shortcut: "⌘ [ / ] / R", keywords: "browser back forward reload refresh"),
            KeybindingEntry(id: "web-find", title: "Find in page", action: "web-find", category: .launchersApps, shortcut: "⌘ F", keywords: "browser search find text page"),
            KeybindingEntry(id: "web-find-step", title: "Next / previous match", action: "web-find-next", category: .launchersApps, shortcut: "⌘ G / ⌘ ⇧ G", keywords: "browser find next previous match"),
            KeybindingEntry(id: "web-link-split", title: "Open link in a split", action: "web-link-split", category: .launchersApps, shortcut: "⌘ Click / Middle-click", keywords: "browser link new tile split tab")
        ]

        // 3. Terminal & SSH
        list += [
            KeybindingEntry(id: "terminal-zoom-in", title: "Zoom terminal in", action: "terminal-zoom-in", category: .terminalSSH, shortcut: "⌘ =", keywords: "font size larger zoom plus"),
            KeybindingEntry(id: "terminal-zoom-out", title: "Zoom terminal out", action: "terminal-zoom-out", category: .terminalSSH, shortcut: "⌘ -", keywords: "font size smaller zoom minus"),
            KeybindingEntry(id: "terminal-zoom-reset", title: "Reset terminal zoom (13 pt)", action: "terminal-zoom-reset", category: .terminalSSH, shortcut: "⌘ 0", keywords: "font size reset default zoom"),
            KeybindingEntry(id: "terminal-copy-paste", title: "Copy / paste in terminal", action: "terminal-paste", category: .terminalSSH, shortcut: "⌘ C / ⌘ V", keywords: "clipboard paste image sftp"),
            KeybindingEntry(
                id: "terminal-escape",
                title: "Send Escape to terminal",
                action: "terminal-escape",
                category: .terminalSSH,
                shortcut: graveAsEscape ? "` / ⌃ [ / ⌘ ." : "⌃ [ / ⌘ .",
                keywords: graveAsEscape ? "escape vim cancel backtick grave" : "escape vim cancel"
            ),
            entry(forAction: "Settings / Hosts", title: "Settings & SSH hosts", category: .terminalSSH, keywords: "ssh config hosts key bonjour", leader: leader)
        ]
        if graveAsEscape {
            list.append(
                KeybindingEntry(
                    id: "grave-as-escape",
                    title: "Backtick → Escape (literal `)",
                    action: "grave-as-escape",
                    category: .terminalSSH,
                    shortcut: "` / ⌥ `",
                    keywords: "backtick grave escape tilde literal"
                )
            )
        }

        // 4. Capture & Delight
        let optRecordHint = BindingKey.all.first { $0.action == "capture-record" }?.hint(leader: leader) ?? "\(leader.glyph) ⇧ R"
        list += [
            entry(forAction: "capture-annotate", title: "Capture", category: .captureDelight, keywords: "screenshot capture window card copy share board cmd shift 4 png", leader: leader),
            entry(forAction: "capture-window", title: "Focused Window Screenshot", overrideShortcut: "⌘ ⇧ 4", category: .captureDelight, keywords: "screenshot capture window cmd shift 4 png", leader: leader),
            entry(forAction: "capture-workspace", title: "Full Workspace Screenshot", overrideShortcut: "⌘ ⇧ 3", category: .captureDelight, keywords: "screenshot workspace full screen cmd shift 3 png", leader: leader),
            entry(
                forAction: "capture-long",
                title: "Long Screenshot (Scroll)",
                overrideShortcut: (BindingKey.all.first { $0.action == "capture-annotate" }.map { "Hold " + $0.hint(leader: leader) } ?? "Hold \(leader.glyph) ⇧ C") + " → L",
                category: .captureDelight,
                keywords: "long screenshot scroll codex terminal web full capture png",
                leader: leader
            ),
            entry(forAction: "capture-record", title: "Record Screen (Start / Stop)", overrideShortcut: "⌘ ⇧ 5 / \(optRecordHint)", category: .captureDelight, keywords: "screen record video mp4 capture cmd shift 5 opt shift r", leader: leader),
            entry(forAction: "capture-review", title: "AI Note (MogCap)", category: .captureDelight, keywords: "mogcap ai note review annotate pin draw screenshot video png", leader: leader),
            entry(forAction: "capture-region", title: "Capture Region", category: .captureDelight, keywords: "mogcap region crop screenshot drag area png", leader: leader),
            entry(forAction: "capture-pencil", title: "Capture to Pencil (annotate)", category: .captureDelight, keywords: "screenshot pencil annotate sketch markup png", leader: leader),
            entry(forAction: "capture-modes", title: "Capture modes", overrideShortcut: BindingKey.all.first { $0.action == "capture-annotate" }.map { "Hold " + $0.hint(leader: leader) },
                  category: .captureDelight, keywords: "screenshot capture window full scroll record mode picker", leader: leader),
            entry(forAction: "cycle-wallpaper", title: "Cycle wallpaper", category: .captureDelight, keywords: "background wallpaper theme image", leader: leader),
            entry(forAction: "toggle-bar", title: "Show or hide the bar", category: .displaySystem, keywords: "bar waybar menu bar hide show toggle", leader: leader),
            entry(forAction: "Clipboard", title: "Clipboard history", category: .captureDelight, keywords: "pasteboard history osc52 yank", leader: leader),
            entry(forAction: "clipboard-push", title: "Push universal clipboard", category: .captureDelight, keywords: "universal clipboard sync send share devices", leader: leader),
            entry(forAction: "clipboard-pull", title: "Pull universal clipboard", category: .captureDelight, keywords: "universal clipboard sync receive fetch devices", leader: leader)
        ]
        list += [
            entry(forAction: "toggle-dnd", title: "Toggle Do Not Disturb", category: .captureDelight, keywords: "dnd notifications mute silent", leader: leader),
            entry(forAction: "replay-notifications", title: "Replay last notification", category: .captureDelight, keywords: "mako notification replay bell", leader: leader),
            entry(
                forAction: "voice-dictation",
                title: "Voice dictation (on-device)",
                overrideShortcut: dictationHotkey == .optionShiftX ? nil : dictationHotkey.shortcutLabel(leader: leader),
                category: .captureDelight,
                keywords: "speech mic dictate transcribe voice control ctrl caps lock globe right option",
                leader: leader
            )
        ]

        // 5. Display & System
        list += [
            entry(forAction: "Themes", title: "Switch theme", category: .displaySystem, keywords: "palette colors tokyo night catppuccin", leader: leader),
            entry(forAction: "Wi-Fi", title: "Network & Wi-Fi", category: .displaySystem, keywords: "wifi network wireless", leader: leader),
            entry(forAction: "minimal", title: "Toggle tile headers", category: .displaySystem, keywords: "chrome headers minimal bar", leader: leader),
            entry(forAction: "display-focus", title: "Focus external display", category: .displaySystem, keywords: "monitor screen external display", leader: leader),
            entry(forAction: "display-move", title: "Move tile to external display", category: .displaySystem, keywords: "monitor screen external move", leader: leader),
            entry(forAction: "Keybindings", title: "Show keybindings cheat-sheet", overrideShortcut: "\(g) K / \(g) ⇧ /", category: .displaySystem, keywords: "help shortcuts cheat sheet", leader: leader)
        ]

        return list
    }

    /// Individual probeable bindings for `Cmd+Option` iPadOS system-chord testing.
    static func probeableEntries(leader: WMLeader) -> [KeybindingEntry] {
        BindingKey.all.map { key in
            KeybindingEntry(
                id: "probe:" + key.signature,
                title: humanTitle(for: key.action),
                action: key.action,
                category: category(for: key.action),
                shortcut: key.hint(leader: leader),
                keywords: key.action,
                probeSignature: key.signature
            )
        }
    }

    static func sections(
        query: String,
        leader: WMLeader,
        graveAsEscape: Bool = false,
        dictationHotkey: DictationHotkey = .optionShiftX,
        entries customEntries: [KeybindingEntry]? = nil
    ) -> [KeybindingSection] {
        let source = customEntries ?? entries(leader: leader, graveAsEscape: graveAsEscape, dictationHotkey: dictationHotkey)
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let filtered: [KeybindingEntry]
        if trimmed.isEmpty {
            filtered = source
        } else {
            filtered = source.filter { item in
                item.title.lowercased().contains(trimmed)
                    || item.action.lowercased().contains(trimmed)
                    || item.shortcut.lowercased().contains(trimmed)
                    || item.category.rawValue.lowercased().contains(trimmed)
                    || item.keywords.lowercased().contains(trimmed)
            }
        }
        return KeybindingCategory.allCases.compactMap { category in
            let items = filtered.filter { $0.category == category }
            return items.isEmpty ? nil : KeybindingSection(category: category, items: items)
        }
    }

    static func category(for action: String) -> KeybindingCategory {
        if action.hasPrefix("ws") || action.hasPrefix("send")
            || action.hasPrefix("swap-") || action.hasPrefix("resize-")
            || ["left", "down", "up", "right", "monocle", "fullscreen", "togglesplit",
                "scratchpad", "move-scratchpad", "cycle-next", "cycle-prev", "close", "layout", "popout-toggle", "popout-pin", "tile-private", "dock", "minimize", "unminimize"].contains(action) {
            return .workspacesTiling
        }
        if ["AppGrid", "Emojis", "Omarchy Menu", "terminal", "web", "pencil", "notes", "files", "browser-private", "calculator", "gui-app", "web-console"].contains(action) {
            return .launchersApps
        }
        if action == "Settings / Hosts" || action.hasPrefix("terminal-") {
            return .terminalSSH
        }
        if ["capture-annotate", "capture-long", "capture-review", "capture-region", "capture-pencil", "capture-modes", "capture-host-display", "capture-host-window", "capture-host-scroll", "capture-host-record", "cycle-wallpaper", "Clipboard", "toggle-dnd", "clipboard-push", "clipboard-pull", "open-share",
            "replay-notifications", "voice-dictation"].contains(action) {
            return .captureDelight
        }
        return .displaySystem
    }

    private static func entry(
        forAction action: String,
        title: String,
        overrideShortcut: String? = nil,
        category: KeybindingCategory,
        keywords: String,
        leader: WMLeader
    ) -> KeybindingEntry {
        let binding = BindingKey.all.first { $0.action == action }
        let hint = overrideShortcut ?? binding?.hint(leader: leader) ?? ""
        return KeybindingEntry(
            id: action,
            title: title,
            action: action,
            category: category,
            shortcut: hint,
            keywords: keywords,
            probeSignature: binding?.signature
        )
    }

    static func humanTitle(for action: String) -> String {
        switch action {
        case "terminal": return "New terminal"
        case "web": return "Open browser"
        case "pencil": return "New sketch"
        case "notes": return "New notes"
        case "files": return "Files"
        case "browser-private": return "Private browser"
        case "calculator": return "Calculator"
        case "gui-app": return "Linux GUI app"
        case "web-console": return "Toggle Web DevTools"
        case "monocle": return "Toggle monocle (maximize, keeps the bar)"
        case "fullscreen": return "Fullscreen (hides the bar)"
        case "togglesplit": return "Toggle split"
        case "layout": return "Cycle workspace layout"
        case "popout-toggle": return "Float / tuck window"
        case "popout-pin": return "Pin pop-out window"
        case "tile-private": return "Hide window from agents"
        case "dock": return "Show / hide dock"
        case "lock": return "Lock screen"
        case "minimize": return "Minimize window"
        case "unminimize": return "Restore minimized window"
        case "minimal": return "Toggle tile headers"
        case "close": return "Close tile"
        case "scratchpad": return "Toggle scratchpad"
        case "move-scratchpad": return "Move to / from scratchpad"
        case "cycle-next": return "Focus next tile"
        case "cycle-prev": return "Focus previous tile"
        case "capture-workspace": return "Full Workspace Screenshot"
        case "capture-window": return "Focused Window Screenshot"
        case "capture-annotate": return "Capture"
        case "capture-long": return "Long Screenshot (Scroll)"
        case "capture-record": return "Record Screen"
        case "capture-review": return "AI Note (MogCap)"
        case "capture-region": return "Capture Region"
        case "capture-pencil": return "Capture to Pencil"
        case "capture-modes": return "Capture modes"
        case "capture-host-display": return "Capture host screen"
        case "capture-host-window": return "Capture host window"
        case "capture-host-scroll": return "Capture host scroll"
        case "capture-host-record": return "Toggle host recording"
        case "cycle-wallpaper": return "Cycle wallpaper"
        case "toggle-bar": return "Show or hide the bar"
        case "clipboard-push": return "Push universal clipboard"
        case "clipboard-pull": return "Pull universal clipboard"
        case "toggle-dnd": return "Toggle Do Not Disturb"
        case "replay-notifications": return "Replay notifications"
        case "voice-dictation": return "Voice dictation"
        case "display-focus": return "Focus external display"
        case "display-move": return "Move tile to external display"
        default: return action
        }
    }
}

/// R24b n-N9: the cheat-sheet card holds the tallest height its results have reached since it opened, so typing a
/// search never re-centres the card and moves the search box under the user's eyes.
enum KeybindingsSheetLayout {
    static let minimum: CGFloat = 80
    static func settled(_ previous: CGFloat, content: CGFloat) -> CGFloat { max(previous, content) }
    static func height(settled: CGFloat, content: CGFloat, cap: CGFloat) -> CGFloat {
        min(max(settled, content, minimum), cap)
    }
}
