import SwiftUI
import UIKit

/// The Calculator tile's live state: `CalculatorState` (Core) behind an observable, so keys and the keypad share it.
@MainActor final class CalculatorController: ObservableObject {
    @Published var state = CalculatorState()
    /// The status line under the expression ("Copied 42").
    @Published var status = ""

    @discardableResult func apply(_ key: CalcKey) -> Bool {
        if key == .copy {
            guard let text = state.apply(.copy) else { return true }
            AppPasteboard.board.string = text
            status = "Copied \(text)"
            return true
        }
        state.apply(key)
        status = ""
        return true
    }

    func recall(_ entry: CalculatorState.Entry) { state.recall(entry); status = "" }
}

/// A compact calculator: the history tape (tap a line to reuse its result), the expression with its live result, and a
/// touch keypad. Sharp corners, the theme's colours, no text field (so no keyboard pill and no writing tools).
struct CalculatorTile: View {
    @ObservedObject var wm: WindowManager
    let tile: Tile
    let focused: Bool
    @StateObject private var calc = CalculatorController()

    private var theme: Theme { wm.theme }

    private static let rows: [[(label: String, key: CalcKey)]] = [
        [("C", .clear), ("(", .insert("(")), (")", .insert(")")), ("÷", .insert("/"))],
        [("√", .insert("sqrt(")), ("^", .insert("^")), ("%", .insert("%")), ("×", .insert("*"))],
        [("sin", .insert("sin(")), ("cos", .insert("cos(")), ("tan", .insert("tan(")), ("−", .insert("-"))],
        [("ln", .insert("ln(")), ("log", .insert("log(")), ("π", .insert("pi")), ("+", .insert("+"))],
        [("7", .insert("7")), ("8", .insert("8")), ("9", .insert("9")), ("⌫", .backspace)],
        [("4", .insert("4")), ("5", .insert("5")), ("6", .insert("6")), ("e", .insert("e"))],
        [("1", .insert("1")), ("2", .insert("2")), ("3", .insert("3")), ("=", .equals)],
        [("0", .insert("0")), (".", .insert(".")), ("00", .insert("00")), ("⧉", .copy)],
    ]

    var body: some View {
        VStack(spacing: 0) {
            tape
            Rectangle().fill(Color(theme.borderInactive)).frame(height: 1)
            display
            keypad
        }
        .font(StockAppearance.font(size: 14))
        .foregroundStyle(Color(theme.fg))
        .background(Color(theme.bg))
        .background(
            CalculatorKeyCatcher(calc: calc, tileID: tile.id, responders: wm.tileResponders,
                                 wants: focused && wm.panel == nil && !wm.lock.isLocked)
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("calculator-tile")
    }

    private var tape: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .trailing, spacing: 2) {
                    ForEach(calc.state.history) { entry in
                        Button { calc.recall(entry) } label: {
                            VStack(alignment: .trailing, spacing: 0) {
                                Text(pretty(entry.expression)).foregroundStyle(Color(theme.fgMuted)).font(StockAppearance.font(size: 11))
                                Text("= " + entry.result)
                            }
                            .frame(maxWidth: .infinity, alignment: .trailing)
                            .padding(.horizontal, 10).padding(.vertical, 3)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("\(pretty(entry.expression)) equals \(entry.result)")
                        .accessibilityHint("Puts the result back into the expression")
                        .id(entry.id)
                    }
                }
                .padding(.vertical, 6)
            }
            .onChange(of: calc.state.history.last?.id) { _, id in if let id { proxy.scrollTo(id, anchor: .bottom) } }
        }
        .frame(maxHeight: .infinity)
        .accessibilityIdentifier("calculator-tape")
    }

    private var display: some View {
        VStack(alignment: .trailing, spacing: 2) {
            Text(calc.state.expression.isEmpty ? "0" : pretty(calc.state.expression))
                .font(StockAppearance.font(size: 22, weight: .medium))
                .lineLimit(1).truncationMode(.head).minimumScaleFactor(0.5)
                .accessibilityIdentifier("calculator-expression")
            Text(calc.state.error ?? calc.state.preview.map { "= " + $0 } ?? (calc.status.isEmpty ? " " : calc.status))
                .font(StockAppearance.font(size: 13))
                .foregroundStyle(Color(calc.state.error != nil ? theme.ansi(1) : theme.fgMuted))
                .lineLimit(1)
                .accessibilityIdentifier("calculator-preview")
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .padding(.horizontal, 10).padding(.vertical, 8)
    }

    private func pretty(_ s: String) -> String { CalcFormat.pretty(s) }

    private var keypad: some View {
        VStack(spacing: 1) {
            ForEach(Self.rows.indices, id: \.self) { r in
                HStack(spacing: 1) {
                    ForEach(Self.rows[r].indices, id: \.self) { c in
                        let item = Self.rows[r][c]
                        Button { calc.apply(item.key) } label: {
                            Text(item.label)
                                .frame(maxWidth: .infinity, minHeight: 34)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(CalcKeyStyle(theme: theme, accent: item.key == .equals))
                        .accessibilityLabel(Self.voiceLabel(item.label))
                        .accessibilityIdentifier("calc-key-\(r)-\(c)")
                    }
                }
            }
        }
        .background(Color(theme.borderInactive))
    }

    private static func voiceLabel(_ label: String) -> String {
        switch label {
        case "÷": return "divide"
        case "×": return "multiply"
        case "−": return "minus"
        case "√": return "square root"
        case "⌫": return "delete"
        case "⧉": return "copy result"
        case "C": return "clear"
        default: return label
        }
    }
}

private struct CalcKeyStyle: ButtonStyle {
    let theme: Theme
    let accent: Bool
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(Color(accent ? theme.bg : theme.fg))
            .background(Color(accent ? theme.accent : (configuration.isPressed ? theme.borderInactive : theme.surface)))
    }
}

/// Takes the keyboard while the Calculator is focused: digits and operators, Return / =, Backspace, C / Esc, ⌘C.
struct CalculatorKeyCatcher: UIViewRepresentable {
    let calc: CalculatorController
    let tileID: UUID
    let responders: TileResponders
    let wants: Bool

    final class Coordinator { var token: UUID?; var tile: UUID?; weak var responders: TileResponders? }
    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> CalculatorKeyView {
        let view = CalculatorKeyView()
        view.onKey = { [weak calc] key in calc?.apply(key) ?? false }
        context.coordinator.tile = tileID
        context.coordinator.responders = responders
        context.coordinator.token = responders.register(tileID, claim: { [weak view] in
            guard let view, view.window != nil else { return false }
            return view.becomeFirstResponder()
        }, holds: { [weak view] in view?.isFirstResponder == true })
        return view
    }

    func updateUIView(_ view: CalculatorKeyView, context: Context) {
        view.onKey = { [weak calc] key in calc?.apply(key) ?? false }
        guard wants, !view.isFirstResponder else { return }
        DispatchQueue.main.async { [weak view] in
            guard let view, view.window != nil, !view.isFirstResponder else { return }
            view.becomeFirstResponder()
        }
    }

    static func dismantleUIView(_ view: CalculatorKeyView, coordinator: Coordinator) {
        if let tile = coordinator.tile, let token = coordinator.token { coordinator.responders?.unregister(tile, token: token) }
    }
}

final class CalculatorKeyView: UIView {
    var onKey: ((CalcKey) -> Bool)?

    override var canBecomeFirstResponder: Bool { true }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        var handled = false
        for press in presses {
            if let key = press.key, let mapped = Self.map(key), onKey?(mapped) == true { handled = true }
        }
        if !handled { super.pressesBegan(presses, with: event) }
    }

    // ⌘C can arrive as an edit action rather than a press.
    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool { action == #selector(copy(_:)) }
    override func copy(_ sender: Any?) { _ = onKey?(.copy) }

    static func map(_ key: UIKey) -> CalcKey? {
        let flags = key.modifierFlags.intersection([.command, .control, .alternate])
        if flags == .command { return CalculatorState.key(characters: key.charactersIgnoringModifiers, command: true) }
        guard flags.isEmpty else { return nil }    // leader chords stay the window manager's
        switch key.keyCode {
        case .keyboardReturnOrEnter, .keypadEnter: return .equals
        case .keyboardDeleteOrBackspace: return .backspace
        case .keyboardEscape: return .clear
        default: return CalculatorState.key(characters: key.characters)
        }
    }
}
