import Foundation
import GameController
import SwiftUI

@MainActor final class KeyboardPresence: ObservableObject {
    static let shared = KeyboardPresence()
    @Published private(set) var attached: Bool

    /// R22b d-N6: GameController reports the keyboard a few frames after launch, so a cold start trusts the last launch's
    /// answer until it does (or until `KeyboardPresenceLaunch.grace` passes), instead of flashing QuickKeys.
    static let lastKey = "keyboard.lastAttached"
    private init() {
        let defaults = UserDefaults.standard
        attached = KeyboardPresenceLaunch.initial(coalesced: GCKeyboard.coalesced != nil, lastKnown: defaults.bool(forKey: Self.lastKey))
        let notifications = NotificationCenter.default
        notifications.addObserver(self, selector: #selector(connected), name: .GCKeyboardDidConnect, object: nil)
        notifications.addObserver(self, selector: #selector(refresh), name: .GCKeyboardDidDisconnect, object: nil)
        notifications.addObserver(self, selector: #selector(refresh), name: UIApplication.didBecomeActiveNotification, object: nil)
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(KeyboardPresenceLaunch.grace))
            self?.settled = true
            self?.refresh()
        }
    }

    @objc private func connected() { set(true) }
    /// Until the grace passes, "no keyboard" is not trusted (didBecomeActive fires before GameController has looked).
    private var settled = false
    @objc private func refresh() {
        let present = GCKeyboard.coalesced != nil
        if !settled && !present { return }
        set(present)
    }
    private func set(_ value: Bool) {
        attached = value
        UserDefaults.standard.set(value, forKey: Self.lastKey)
    }
}

private enum QuickKey: String, CaseIterable {
    case escape = "ESC"
    case tab = "TAB"
    case left = "←"
    case down = "↓"
    case up = "↑"
    case right = "→"
    case enter = "Return"
    case space = "Space"
    case c = "C"
    case d = "D"
    case l = "L"
    case z = "Z"

    var direction: Direction? {
        switch self {
        case .left: return .left
        case .down: return .down
        case .up: return .up
        case .right: return .right
        default: return nil
        }
    }

    func bytes(control: Bool, option: Bool) -> Data {
        if let direction {
            let final: String
            switch direction {
            case .up: final = "A"
            case .down: final = "B"
            case .right: final = "C"
            case .left: final = "D"
            }
            // xterm's CSI modifier parameter adds 2 for Alt and 4 for Control.
            let modifier = 1 + (control ? 4 : 0) + (option ? 2 : 0)
            let prefix = modifier == 1 ? "\u{1b}[" : "\u{1b}[1;\(modifier)"
            return Data((prefix + final).utf8)
        }

        let code: UInt8
        switch self {
        case .escape: code = 0x1b
        case .tab: code = 0x09
        case .enter: code = 0x0d
        case .space: code = control ? 0 : 0x20
        case .c, .d, .l, .z:
            let character = rawValue.lowercased().utf8.first!
            code = control ? character & 0x1f : character
        default: preconditionFailure("Arrows are encoded as a cursor sequence")
        }
        return Data(option ? [0x1b, code] : [code])
    }
}

struct QuickKeys: View {
    @ObservedObject var wm: WindowManager
    @ObservedObject private var keyboard = KeyboardPresence.shared
    @State private var control = false
    @State private var option = false
    @State private var showMenu = false
    private let inputs = Notification.Name("opad.quickTerminalInput")
    var body: some View {
        if !keyboard.attached {
            HStack(spacing: 0) {
                key(.escape)
                key(.tab)
                modifier("CTRL", active: control) { control.toggle() }
                modifier("OPT", active: option) { option.toggle() }
                ForEach([QuickKey.left, .down, .up, .right], id: \.self) { key($0) }
                Button { showMenu.toggle() } label: {
                    NerdIcon(QuickCommandMenu.glyph, size: 15).frame(width: 44, height: 36)
                        .foregroundStyle(Color(showMenu ? wm.theme.accent : wm.theme.fg)).contentShape(Rectangle())
                }
                .accessibilityLabel("Quick commands").accessibilityIdentifier("quick-commands")
            }
            .font(StockAppearance.font(size:12,weight:.medium))
            .foregroundStyle(Color(wm.theme.fg))
            .background(Color(wm.theme.surface))
            .clipShape(RoundedRectangle(cornerRadius: wm.theme.radius))
            .frame(maxWidth: .infinity)
            .frame(height: 36)
            .buttonStyle(.plain)
            .accessibilityElement(children: .contain)
            // Stock popup (sharp, 1 px accent border) above the glyph; submenus open beside it, growing leftward.
            .overlay(alignment: .bottomTrailing) {
                if showMenu {
                    StockPopupMenu(theme: wm.theme, rows: menuRows) { showMenu = false }
                        .padding(.trailing, 4)
                        .alignmentGuide(.bottom) { $0[.bottom] + ShellGeometry.quickKeysHeight + 4 }
                        .transition(.opacity)
                        .accessibilityIdentifier("quick-commands-menu")
                }
            }
            .animation(showMenu ? StockMotion.fadeLayersIn : StockMotion.fadeLayersOut, value: showMenu)
            .onChange(of: wm.currentTile?.id) { reset(); showMenu = false }
            .onChange(of: wm.panel) { reset(); showMenu = false }
            .onDisappear { reset(); showMenu = false }
        }
    }
    private var menuRows: [StockMenuRow] {
        QuickCommandMenu.entries(panelOpen: wm.panel != nil, terminal: wm.currentTile?.kind == .terminal,
                                 control: control, option: option).map(row)
    }
    private func row(_ entry: QuickCommandMenu.Entry) -> StockMenuRow {
        StockMenuRow(entry.title, submenu: entry.submenu?.map(row)) {
            switch entry.item {
            case .key(let raw): if let key = QuickKey(rawValue: raw) { press(key) }
            case .command(let action): command(action)
            case nil: break
            }
        }
    }
    private func key(_ key: QuickKey) -> some View {
        Button { press(key) } label: {
            Text(key.rawValue).frame(width: 44, height: 36).contentShape(Rectangle())
        }.accessibilityLabel(key.direction?.rawValue.capitalized ?? key.rawValue)
    }
    private func modifier(_ title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).frame(width: 44, height: 36)
                .foregroundStyle(Color(active ? wm.theme.accent : wm.theme.fg))
                .background(Color(active ? wm.theme.bg : wm.theme.surface))
        }.accessibilityValue(active ? "On for next key" : "Off")
    }
    private func reset() { control = false; option = false }
    private func command(_ action: String) { reset(); wm.run(action) }
    private func press(_ key: QuickKey) {
        defer { reset() }
        if wm.panel != nil {
            switch key {
            case .escape: wm.run("escape")
            case .up: wm.run("modal-up")
            case .down, .tab: wm.run("modal-down")
            case .enter: wm.run("modal-return")
            default: break
            }
            return
        }
        let terminal = wm.currentTile?.kind == .terminal
        if let direction = key.direction {
            let passOptionArrows = UserDefaults.standard.bool(forKey: "keyboard.optionArrows")
            if !terminal || (option && !control && !passOptionArrows) { wm.run(direction.rawValue); return }
        }
        if option && !control {
            if key == .space { wm.run("Command palette"); return }
            if key == .enter { wm.run("terminal"); return }
            if key == .l { wm.run("right"); return }
        }
        if terminal, let tile = wm.currentTile {
            NotificationCenter.default.post(name: inputs, object: tile.id, userInfo: ["data": key.bytes(control: control, option: option)])
        } else if key == .escape && wm.currentTile?.kind == .web {
            wm.run("web-escape")
        }
    }
}
