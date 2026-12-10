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
        default: label = input.uppercased()
        }
        parts.append(label)
        return parts.joined(separator: " ")
    }

    static let all: [BindingKey] = {
        var keys: [BindingKey] = [
            .init(code: .keyboardReturnOrEnter,input:"\r",action:"terminal"), .init(code:.keyboardB,input:"b",action:"web"),
            .init(code:.keyboardP,input:"p",action:"pencil"), .init(code:.keyboardSpacebar,input:" ",action:"Omarchy Menu"),
            .init(code:.keyboardSpacebar,input:" ",action:"AppGrid",flags:[.alternate,.shift]),
            .init(code:.keyboardE,input:"e",action:"Emojis",flags:[.alternate,.control]),
            .init(code:.keyboardF,input:"f",action:"fullscreen"), .init(code:.keyboardW,input:"w",action:"close"),
            .init(code:.keyboardT,input:"t",action:"Themes"), .init(code:.keyboardN,input:"n",action:"Wi-Fi"),
            .init(code:.keyboardComma,input:",",action:"Settings / Hosts"), .init(code:.keyboardU,input:"u",action:"minimal"),
            .init(code:.keyboardS,input:"s",action:"scratchpad"), .init(code:.keyboardS,input:"s",action:"move-scratchpad",flags:[.alternate,.shift]),
            .init(code:.keyboardSlash,input:"/",action:"Keybindings",flags:[.alternate,.shift])
        ]
        keys.append(.init(code:.keyboardG,input:"g",action:"gui-app"))
        keys.append(.init(code:.keyboardI,input:"i",action:"web-console"))
        keys.append(.init(code:.keyboardM,input:"m",action:"display-focus"))
        keys.append(.init(code:.keyboardM,input:"m",action:"display-move",flags:[.alternate,.shift]))
        // S9 Omarchy Signature Delight chords (reconciled per SPEC-S9-S11 Section 0)
        keys.append(.init(code:.keyboardC,input:"c",action:"capture-annotate",flags:[.alternate,.shift]))
        keys.append(.init(code:.keyboardA,input:"a",action:"capture-pencil",flags:[.alternate,.shift]))
        keys.append(.init(code:.keyboardSpacebar,input:" ",action:"cycle-wallpaper",flags:[.alternate,.control]))
        keys.append(.init(code:.keyboardV,input:"v",action:"Clipboard",flags:[.alternate,.shift]))
        keys.append(.init(code:.keyboardD,input:"d",action:"toggle-dnd",flags:[.alternate,.shift]))
        keys.append(.init(code:.keyboardN,input:"n",action:"replay-notifications",flags:[.alternate,.shift]))
        keys.append(.init(code:.keyboardX,input:"x",action:"voice-dictation",flags:[.alternate,.shift]))
        // S10 Power-user & compact iPhone chords (reconciled per SPEC-S9-S11 Section 0)
        // Omarchy tiling.lua: SUPER+F true fullscreen (bar hidden), SUPER+CTRL+F the tiled/monocle fullscreen (bar kept).
        keys.append(.init(code:.keyboardF,input:"f",action:"monocle",flags:[.alternate,.control]))
        keys.append(.init(code:.keyboardBackslash,input:"\\",action:"togglesplit"))
        // Omarchy 4.6 floating layout (upstream SUPER+L / SUPER+M); ⌥L is taken by focus-right, so the cycle sits on ⌥⇧T.
        keys.append(.init(code:.keyboardT,input:"t",action:"layout",flags:[.alternate,.shift]))
        // Single-window float on a tiled workspace (⌥T is Themes, ⌥O is Notes, so the pop-out chords carry ⌃).
        keys.append(.init(code:.keyboardT,input:"t",action:"popout-toggle",flags:[.alternate,.control]))
        keys.append(.init(code:.keyboardO,input:"o",action:"popout-pin",flags:[.alternate,.control]))
        // Upstream lock is SUPER+CTRL+L; here ⌥⌃L is resize-right, so the lock chord is ⌥⌃Q.
        keys.append(.init(code:.keyboardQ,input:"q",action:"lock",flags:[.alternate,.control]))
        keys.append(.init(code:.keyboardD,input:"d",action:"dock",flags:[.alternate,.control]))
        keys.append(.init(code:.keyboardM,input:"m",action:"minimize",flags:[.alternate,.control]))
        keys.append(.init(code:.keyboardM,input:"m",action:"unminimize",flags:[.alternate,.control,.shift]))
        keys.append(.init(code:.keyboardO,input:"o",action:"notes"))
        // Omarchy 4.5 Folio (SUPER+SHIFT+F): the native Files tile.
        keys.append(.init(code:.keyboardF,input:"f",action:"files",flags:[.alternate,.shift]))
        // A Private (incognito) browser: SUPER+SHIFT+CTRL+B.
        keys.append(.init(code:.keyboardB,input:"b",action:"browser-private",flags:[.alternate,.shift,.control]))
        // Omarchy's calculator (SUPER+SHIFT+Q in our leader terms): a compact floating Calculator tile.
        keys.append(.init(code:.keyboardQ,input:"q",action:"calculator",flags:[.alternate,.shift]))
        // Omarchy's toggle-bar (SUPER+SHIFT+SPACE upstream; ⌥⇧Space is the AppGrid here): shows or hides the bar.
        keys.append(.init(code:.keyboardSpacebar,input:" ",action:"toggle-bar",flags:[.alternate,.shift,.control]))
        keys.append(.init(code:.keyboardCloseBracket,input:"]",action:"cycle-next"))
        keys.append(.init(code:.keyboardOpenBracket,input:"[",action:"cycle-prev"))
        let moves: [(UIKeyboardHIDUsage,String,UIKeyboardHIDUsage,String,Direction)] = [
            (.keyboardH,"h",.keyboardLeftArrow,UIKeyCommand.inputLeftArrow,.left), (.keyboardJ,"j",.keyboardDownArrow,UIKeyCommand.inputDownArrow,.down),
            (.keyboardK,"k",.keyboardUpArrow,UIKeyCommand.inputUpArrow,.up), (.keyboardL,"l",.keyboardRightArrow,UIKeyCommand.inputRightArrow,.right)]
        for (code, input, arrow, symbol, dir) in moves {
            keys.append(.init(code:code,input:input,action:dir.rawValue))
            keys.append(.init(code:arrow,input:symbol,action:dir.rawValue))
            keys.append(.init(code:code,input:input,action:"swap-"+dir.rawValue,flags:[.alternate,.shift]))
            keys.append(.init(code:code,input:input,action:"resize-"+dir.rawValue,flags:[.alternate,.control]))
            keys.append(.init(code:code,input:input,action:"resize-fine-"+dir.rawValue,flags:[.alternate,.control,.shift]))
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
