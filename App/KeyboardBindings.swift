import UIKit

struct BindingKey {
    var code: UIKeyboardHIDUsage
    var input: String
    var action: String
    var flags: UIKeyModifierFlags = .alternate
    var signature: String { "\(code.rawValue)-\(flags.rawValue)" }

    func effectiveFlags(_ leader: WMLeader) -> UIKeyModifierFlags {
        leader == .cmdOption ? flags.union(.command) : flags
    }

    func matches(_ usage: UIKeyboardHIDUsage, flags pressed: UIKeyModifierFlags, leader: WMLeader, rightHeld: Bool) -> Bool {
        usage == code && pressed == effectiveFlags(leader) && (leader != .rightOption || rightHeld)
    }

    func hint(leader: WMLeader) -> String {
        var parts = [leader.glyph]
        if flags.contains(.control) { parts.append("⌃") }
        if flags.contains(.shift) { parts.append("⇧") }
        let label: String
        switch input {
        case " ": label = "Space"
        case "\r": label = "↵"
        case UIKeyCommand.inputLeftArrow: label = "←"
        case UIKeyCommand.inputDownArrow: label = "↓"
        case UIKeyCommand.inputUpArrow: label = "↑"
        case UIKeyCommand.inputRightArrow: label = "→"
        default: label = input.uppercased()
        }
        parts.append(label)
        return parts.joined(separator: " ")
    }

    /// Omarchy 4.6 keymap with Option as SUPER (v0.1.1 parity). When an action has several chords, the first is the
    /// one the cheat-sheet shows, so the upstream chord comes first and an OPad alias after it.
    static let all: [BindingKey] = {
        var keys: [BindingKey] = [
            // Applications
            .init(code:.keyboardReturnOrEnter,input:"\r",action:"terminal"),
            .init(code:.keyboardB,input:"b",action:"web",flags:[.alternate,.shift]), .init(code:.keyboardB,input:"b",action:"web"),
            .init(code:.keyboardB,input:"b",action:"browser-private",flags:[.alternate,.shift,.control]),
            .init(code:.keyboardF,input:"f",action:"files",flags:[.alternate,.shift]),
            .init(code:.keyboardW,input:"w",action:"notes",flags:[.alternate,.shift]),
            .init(code:.keyboardQ,input:"q",action:"calculator",flags:[.alternate,.shift]),
            .init(code:.keyboardP,input:"p",action:"pencil"),
            .init(code:.keyboardG,input:"g",action:"gui-app"),
            .init(code:.keyboardI,input:"i",action:"web-console"),
            // Menus, themes, keybindings and utilities
            .init(code:.keyboardSpacebar,input:" ",action:"Omarchy Menu"),
            .init(code:.keyboardA,input:"a",action:"AppGrid"),
            .init(code:.keyboardK,input:"k",action:"Keybindings"),
            .init(code:.keyboardSlash,input:"/",action:"Keybindings",flags:[.alternate,.shift]),
            .init(code:.keyboardT,input:"t",action:"Themes",flags:[.alternate,.control]),
            .init(code:.keyboardSpacebar,input:" ",action:"Themes",flags:[.alternate,.shift,.control]),
            .init(code:.keyboardL,input:"l",action:"lock",flags:[.alternate,.control]),
            .init(code:.keyboardV,input:"v",action:"Clipboard",flags:[.alternate,.control]),
            .init(code:.keyboardE,input:"e",action:"Emojis",flags:[.alternate,.control]),
            .init(code:.keyboardSpacebar,input:" ",action:"cycle-wallpaper",flags:[.alternate,.control]),
            .init(code:.keyboardSpacebar,input:" ",action:"toggle-bar",flags:[.alternate,.shift]),
            .init(code:.keyboardD,input:"d",action:"dock",flags:[.alternate,.control]),
            .init(code:.keyboardN,input:"n",action:"Wi-Fi",flags:[.alternate,.control]), .init(code:.keyboardN,input:"n",action:"Wi-Fi"),
            .init(code:.keyboardComma,input:",",action:"Settings / Hosts"),
            .init(code:.keyboardU,input:"u",action:"minimal"),
            // Window and workspace tiling
            .init(code:.keyboardW,input:"w",action:"close"), .init(code:.keyboardQ,input:"q",action:"close"),
            .init(code:.keyboardT,input:"t",action:"popout-toggle"),
            .init(code:.keyboardL,input:"l",action:"layout"),
            .init(code:.keyboardO,input:"o",action:"popout-pin"),
            .init(code:.keyboardJ,input:"j",action:"togglesplit"), .init(code:.keyboardBackslash,input:"\\",action:"togglesplit"),
            .init(code:.keyboardM,input:"m",action:"minimize"),
            .init(code:.keyboardM,input:"m",action:"unminimize",flags:[.alternate,.shift]),
            .init(code:.keyboardM,input:"m",action:"display-focus",flags:[.alternate,.control]),
            .init(code:.keyboardM,input:"m",action:"display-move",flags:[.alternate,.control,.shift]),
            .init(code:.keyboardF,input:"f",action:"fullscreen"),
            .init(code:.keyboardF,input:"f",action:"monocle",flags:[.alternate,.control]),
            .init(code:.keyboardS,input:"s",action:"scratchpad"), .init(code:.keyboardS,input:"s",action:"move-scratchpad",flags:[.alternate,.shift]),
            .init(code:.keyboardCloseBracket,input:"]",action:"cycle-next"),
            .init(code:.keyboardOpenBracket,input:"[",action:"cycle-prev"),
            // Capture and delight
            .init(code:.keyboardC,input:"c",action:"capture-annotate",flags:[.alternate,.shift]),
            .init(code:.keyboardR,input:"r",action:"capture-record",flags:[.alternate,.shift]),
            .init(code:.keyboardA,input:"a",action:"capture-pencil",flags:[.alternate,.shift]),
            .init(code:.keyboardE,input:"e",action:"capture-review",flags:[.alternate,.shift]),
            .init(code:.keyboardG,input:"g",action:"capture-region",flags:[.alternate,.shift]),
            .init(code:.keyboardD,input:"d",action:"toggle-dnd",flags:[.alternate,.shift]),
            .init(code:.keyboardN,input:"n",action:"replay-notifications",flags:[.alternate,.shift]),
            .init(code:.keyboardX,input:"x",action:"voice-dictation",flags:[.alternate,.shift])
        ]
        keys.append(.init(code:.keyboardY,input:"y",action:"clipboard-push",flags:[.alternate,.shift]))
        keys.append(.init(code:.keyboardU,input:"u",action:"clipboard-pull",flags:[.alternate,.shift]))
        // Omarchy 4.6 arrows: SUPER focus, SUPER+SHIFT swap, SUPER+CTRL resize, SUPER+CTRL+SHIFT fine resize.
        let arrows: [(UIKeyboardHIDUsage,String,Direction)] = [
            (.keyboardLeftArrow,UIKeyCommand.inputLeftArrow,.left), (.keyboardDownArrow,UIKeyCommand.inputDownArrow,.down),
            (.keyboardUpArrow,UIKeyCommand.inputUpArrow,.up), (.keyboardRightArrow,UIKeyCommand.inputRightArrow,.right)]
        for (arrow, symbol, dir) in arrows {
            keys.append(.init(code:arrow,input:symbol,action:dir.rawValue))
            keys.append(.init(code:arrow,input:symbol,action:"swap-"+dir.rawValue,flags:[.alternate,.shift]))
            keys.append(.init(code:arrow,input:symbol,action:"resize-"+dir.rawValue,flags:[.alternate,.control]))
            keys.append(.init(code:arrow,input:symbol,action:"resize-fine-"+dir.rawValue,flags:[.alternate,.control,.shift]))
        }
        for i in 1...9 {
            let code = UIKeyboardHIDUsage(rawValue: UIKeyboardHIDUsage.keyboard1.rawValue+i-1)!
            keys.append(.init(code:code,input:String(i),action:"ws\(i)"))
            keys.append(.init(code:code,input:String(i),action:"send\(i)",flags:[.alternate,.shift]))
        }
        return keys
    }()
}

/// Focused-terminal Command shortcuts (`Cmd+=`, `Cmd++`, `Cmd+-`, `Cmd+0`).
/// Kept separate from `BindingKey.all` so Option-leader WM bindings remain strictly Option-prefixed.
enum TerminalZoomShortcut {
    static func action(code: UIKeyboardHIDUsage, flags: UIKeyModifierFlags) -> String? {
        switch (code, flags) {
        case (.keyboardEqualSign, .command),
             (.keyboardEqualSign, [.command, .shift]),
             (.keypadPlus, .command):
            return "terminal-zoom-in"
        case (.keyboardHyphen, .command),
             (.keypadHyphen, .command):
            return "terminal-zoom-out"
        case (.keyboard0, .command),
             (.keypad0, .command):
            return "terminal-zoom-reset"
        default:
            return nil
        }
    }

    static let keyCommands: [BindingKey] = [
        .init(code: .keyboardEqualSign, input: "=", action: "terminal-zoom-in", flags: .command),
        .init(code: .keyboardEqualSign, input: "+", action: "terminal-zoom-in", flags: [.command, .shift]),
        .init(code: .keyboardHyphen, input: "-", action: "terminal-zoom-out", flags: .command),
        .init(code: .keyboard0, input: "0", action: "terminal-zoom-reset", flags: .command)
    ]
}

/// Translation result for `.keyboardGraveAccentAndTilde` (`0x35`) when `keyboard.graveAsEscape` is active.
enum GraveEscapeAction: Equatable, Sendable {
    case passThrough
    case escape
    case literalBacktick
}

/// Maps bare backtick (`` ` ``) to Escape and `Option+` `` to literal backtick while preserving `Shift+` `` as `~`.
enum GraveEscapePolicy {
    static let preferenceKey = "keyboard.graveAsEscape"

    static func translate(code: UIKeyboardHIDUsage, flags: UIKeyModifierFlags, enabled: Bool) -> GraveEscapeAction {
        guard enabled, code == .keyboardGraveAccentAndTilde else { return .passThrough }
        let relevant = flags.intersection([.shift, .control, .alternate, .command])
        if relevant.isEmpty { return .escape }
        if relevant == .alternate { return .literalBacktick }
        return .passThrough
    }
}


/// Fixed `⌘⇧3`, `⌘⇧4`, and `⌘⇧5` capture & screen-recording hotkeys intercepted with
/// `wantsPriorityOverSystemBehavior = true` regardless of `WMLeader` mode.
enum SystemCaptureShortcut {
    static let keyCommands: [BindingKey] = [
        .init(code: .keyboard3, input: "3", action: "capture-workspace", flags: [.command, .shift]),
        .init(code: .keyboard4, input: "4", action: "capture-window", flags: [.command, .shift]),
        .init(code: .keyboard5, input: "5", action: "capture-record", flags: [.command, .shift])
    ]

    static func action(code: UIKeyboardHIDUsage, flags: UIKeyModifierFlags) -> String? {
        let relevant = flags.intersection([.shift, .control, .alternate, .command])
        guard relevant == [.command, .shift] else { return nil }
        switch code {
        case .keyboard3: return "capture-workspace"
        case .keyboard4: return "capture-window"
        case .keyboard5: return "capture-record"
        default: return nil
        }
    }
}
