import CoreGraphics
import Foundation

/// Pure font-size clamping, discrete step logic, and pinch quantization for terminal zoom.
enum TerminalZoom {
    static let preferenceKey = "terminal.fontSize"
    static let defaultSize = 13
    static let minSize = 9
    static let maxSize = 24
    static let changedNotification = Notification.Name("opad.terminalFontSizeChanged")

    static func clamp(_ value: Int) -> Int {
        min(maxSize, max(minSize, value))
    }

    static func currentSize(defaults: UserDefaults = .standard) -> Int {
        guard let raw = defaults.object(forKey: preferenceKey) else { return defaultSize }
        if let number = raw as? NSNumber {
            return clamp(Int(number.doubleValue.rounded()))
        }
        return defaultSize
    }

    static func stepped(from current: Int, delta: Int) -> Int {
        clamp(current + delta)
    }

    static func reset() -> Int {
        defaultSize
    }

    /// Maps a continuous pinch scale onto discrete 1pt steps with zero bounce beyond bounds.
    static func pinchTargetSize(startSize: Int, scale: CGFloat) -> Int {
        guard scale.isFinite, scale > 0 else { return clamp(startSize) }
        let base = Double(clamp(startSize))
        let raw = (base * Double(scale)).rounded()
        return clamp(Int(raw))
    }

    static func label(for size: Int) -> String {
        "Terminal \(clamp(size)) pt"
    }
}

/// C1: a focused terminal claims first responder whether or not GameController has noticed a hardware keyboard yet
/// (its `inputView` is empty, so no soft keyboard rises). Re-asserted on focus, spawn and when onboarding finishes.
/// What the browser address bar shows: a failed load's attempted URL wins over the page still in front (a typo can be edited),
/// otherwise the page; non-web schemes show nothing.
enum AddressDisplay {
    static func text(page: URL?, failed: URL?) -> String {
        guard let url = failed ?? page, ["http", "https", "file"].contains(url.scheme?.lowercased() ?? "") else { return "" }
        return url.absoluteString
    }
}

enum TerminalFocusPolicy {
    static let refocusNotification = Notification.Name("opad.terminalRefocus")
    /// Which tile a terminal session answers quick input (Clipboard / Emoji paste) for. Always its own tile: the paste is posted
    /// while the picking panel is still open, i.e. while the tile is not `focused`, and is addressed by tile id anyway.
    static func quickInputOwner(tileID: UUID?, focused: Bool) -> UUID? { tileID }
    static func claimsFirstResponder(focused: Bool, isFirstResponder: Bool = false) -> Bool { focused && !isFirstResponder }
}

/// C2: rows of the quick-keys overflow menu (shown as a stock popup behind the Nerd `dots-horizontal` glyph).
enum QuickCommandMenu {
    static let glyph = "\u{F01D8}"
    enum Item: Equatable { case key(String), command(String) }
    struct Entry: Equatable {
        var title: String
        var item: Item?
        var submenu: [Entry]? = nil
    }
    static let terminalKeys = ["Return", "Space", "C", "D", "L", "Z"]
    static func entries(panelOpen: Bool, terminal: Bool, control: Bool = false, option: Bool = false) -> [Entry] {
        var out: [Entry] = []
        if panelOpen {
            out += [Entry(title: "Select highlighted row", item: .key("Return")), Entry(title: "Dismiss", item: .key("ESC"))]
        } else if terminal {
            let prefix = (control ? "Ctrl+" : "") + (option ? "Option+" : "")
            out += terminalKeys.map { Entry(title: prefix + $0, item: .key($0)) }
        }
        out += [
            Entry(title: "Command palette", item: .command("Command palette")),
            Entry(title: "New terminal", item: .command("terminal")),
            Entry(title: "New browser", item: .command("web")),
            Entry(title: "New sketch", item: .command("pencil")),
            Entry(title: "Linux GUI app", item: .command("gui-app")),
            Entry(title: "New notes", item: .command("notes")),
            Entry(title: "Monocle", item: .command("monocle")),
            Entry(title: "True fullscreen", item: .command("fullscreen")),
            Entry(title: "Switch workspace", item: nil,
                  submenu: (1...9).map { Entry(title: "Workspace \($0)", item: .command("ws\($0)")) }),
        ]
        return out
    }
}
