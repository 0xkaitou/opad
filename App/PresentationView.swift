import SwiftUI
import UIKit

/// Hype: a note's slides over the whole display, one at a time. Left / Right / Space / Esc (and Page Up/Down,
/// Home/End); a tap on the right half goes on, the left half goes back. No transition: slides cut, as Hype's do.
struct PresentationView: View {
    @ObservedObject var wm: WindowManager

    private var theme: Theme { wm.theme }

    var body: some View {
        GeometryReader { geo in
            let deck = wm.presentation
            let base = max(14, min(geo.size.width / 34, geo.size.height / 20))
            ZStack {
                Color(theme.bg).ignoresSafeArea()
                if let deck {
                    SlideView(blocks: MarkdownSlides.blocks(deck.current), base: base, theme: theme)
                        .padding(.horizontal, geo.size.width * 0.08)
                        .padding(.vertical, geo.size.height * 0.08)
                        .frame(width: geo.size.width, height: geo.size.height)
                        .accessibilityIdentifier("presentation-slide")
                }
                HStack(spacing: 0) {
                    Color.clear.contentShape(Rectangle()).onTapGesture { apply(.previous) }
                        .accessibilityLabel("Previous slide").accessibilityAddTraits(.isButton)
                    Color.clear.contentShape(Rectangle()).onTapGesture { apply(.next) }
                        .accessibilityLabel("Next slide").accessibilityAddTraits(.isButton)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                Text(deck?.counter ?? "")
                    .font(StockAppearance.font(size: max(11, base * 0.45)))
                    .foregroundStyle(Color(theme.fgMuted))
                    .padding(18)
                    .accessibilityIdentifier("presentation-counter")
            }
            .overlay(alignment: .topTrailing) {
                Button { apply(.close) } label: {
                    NerdIcon(BarGlyph.close, size: 16).foregroundStyle(Color(theme.fgMuted)).frame(width: 40, height: 40).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("End presentation")
                .accessibilityIdentifier("presentation-close")
            }
        }
        .ignoresSafeArea()
        .background(PresentationKeyCatcher { key in apply(key) })
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .accessibilityIdentifier("presentation")
    }

    private func apply(_ key: SlideDeck.Key) { wm.presentationKey(key) }
}

/// One slide's Markdown: headings, bullets, numbered items, quotes, code and paragraphs (inline Markdown kept).
private struct SlideView: View {
    let blocks: [MarkdownSlides.Block]
    let base: CGFloat
    let theme: Theme

    /// A slide that is only a heading (a title slide) sits in the middle; anything longer reads from the top.
    private var titleOnly: Bool { blocks.allSatisfy { if case .heading = $0 { return true }; return false } }

    var body: some View {
        VStack(alignment: titleOnly ? .center : .leading, spacing: base * 0.6) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                view(for: block)
            }
            if !titleOnly { Spacer(minLength: 0) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: titleOnly ? .center : .topLeading)
        .multilineTextAlignment(titleOnly ? .center : .leading)
        .minimumScaleFactor(0.4)
        .foregroundStyle(Color(theme.fg))
    }

    @ViewBuilder private func view(for block: MarkdownSlides.Block) -> some View {
        switch block {
        case let .heading(level, text):
            inline(text)
                .font(StockAppearance.font(size: base * [2.4, 1.8, 1.4, 1.2, 1.1, 1.0][min(5, level - 1)], weight: .bold))
                .foregroundStyle(Color(level == 1 ? theme.accent : theme.fg))
        case let .bullet(text):
            HStack(alignment: .firstTextBaseline, spacing: base * 0.5) {
                Text("•").foregroundStyle(Color(theme.accent))
                inline(text)
            }
            .font(StockAppearance.font(size: base))
        case let .numbered(number, text):
            HStack(alignment: .firstTextBaseline, spacing: base * 0.5) {
                Text(number + ".").foregroundStyle(Color(theme.accent))
                inline(text)
            }
            .font(StockAppearance.font(size: base))
        case let .quote(text):
            HStack(spacing: base * 0.6) {
                Rectangle().fill(Color(theme.accent)).frame(width: 3)
                inline(text).italic().foregroundStyle(Color(theme.fgMuted))
            }
            .font(StockAppearance.font(size: base))
            .fixedSize(horizontal: false, vertical: true)
        case let .code(text):
            Text(text)
                .font(StockAppearance.font(size: base * 0.75))
                .padding(base * 0.6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(theme.surface))
        case let .paragraph(text):
            inline(text).font(StockAppearance.font(size: base))
        }
    }

    private func inline(_ text: String) -> Text {
        if let attributed = try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) {
            return Text(attributed)
        }
        return Text(text)
    }
}

/// Takes the keyboard while the deck is up, so arrows and Space never reach the note underneath.
private struct PresentationKeyCatcher: UIViewRepresentable {
    let onKey: (SlideDeck.Key) -> Void

    func makeUIView(context: Context) -> PresentationKeyView {
        let view = PresentationKeyView()
        view.onKey = onKey
        DispatchQueue.main.async { [weak view] in _ = view?.becomeFirstResponder() }
        return view
    }

    func updateUIView(_ view: PresentationKeyView, context: Context) {
        view.onKey = onKey
        guard !view.isFirstResponder else { return }
        DispatchQueue.main.async { [weak view] in
            guard let view, view.window != nil, !view.isFirstResponder else { return }
            view.becomeFirstResponder()
        }
    }
}

final class PresentationKeyView: UIView {
    var onKey: ((SlideDeck.Key) -> Void)?
    override var canBecomeFirstResponder: Bool { true }
    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil { DispatchQueue.main.async { [weak self] in _ = self?.becomeFirstResponder() } }
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        var handled = false
        for press in presses {
            guard let key = press.key, key.modifierFlags.intersection([.command, .control, .alternate]).isEmpty,
                  let name = Self.name(key.keyCode),
                  let mapped = SlideDeck.key(named: name, shift: key.modifierFlags.contains(.shift)) else { continue }
            onKey?(mapped)
            handled = true
        }
        if !handled { super.pressesBegan(presses, with: event) }
    }

    static func name(_ code: UIKeyboardHIDUsage) -> String? {
        switch code {
        case .keyboardLeftArrow: return "left"
        case .keyboardRightArrow: return "right"
        case .keyboardUpArrow: return "up"
        case .keyboardDownArrow: return "down"
        case .keyboardSpacebar: return "space"
        case .keyboardEscape: return "escape"
        case .keyboardPageUp: return "pageup"
        case .keyboardPageDown: return "pagedown"
        case .keyboardHome: return "home"
        case .keyboardEnd: return "end"
        case .keyboardReturnOrEnter: return "return"
        case .keyboardDeleteOrBackspace: return "backspace"
        default: return nil
        }
    }
}
