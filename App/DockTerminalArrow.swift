import SwiftUI

/// First run without an SSH host: an accent arrow and callout over the Dock's Terminal slot. It never takes a tap.
struct DockTerminalArrow: View {
    let theme: Theme
    let leader: String
    let position: DockPosition
    @State private var bob = false

    static let size = CGSize(width: 300, height: 92)

    /// The entrance: it rises `TerminalOnboarding.arrowRise` (14 pt) out of the Dock's edge while fading in, over
    /// `StockMotion.arrowIn` (420 ms). Leaving is a plain fade. Reduce Motion: no travel, no animation.
    static func entrance(_ position: DockPosition) -> AnyTransition {
        let d = TerminalOnboarding.arrowRise(motion: StockMotion.enabled)
        let from: CGSize
        switch position {
        case .bottom: from = CGSize(width: 0, height: d)
        case .top: from = CGSize(width: 0, height: -d)
        case .left: from = CGSize(width: -d, height: 0)
        case .right: from = CGSize(width: d, height: 0)
        }
        let rise = AnyTransition.modifier(active: Rise(offset: from, opacity: 0), identity: Rise(offset: .zero, opacity: 1))
        return .asymmetric(insertion: rise.animation(StockMotion.arrowIn), removal: .opacity)
    }
    struct Rise: ViewModifier {
        let offset: CGSize, opacity: Double
        func body(content: Content) -> some View { content.offset(offset).opacity(opacity) }
    }

    /// Where the callout's box is centred for a dock `slot` on `position`, kept inside `bounds`.
    static func center(slot: CGRect, position: DockPosition, in bounds: CGRect) -> CGPoint {
        let w = size.width, h = size.height, gap: CGFloat = 4
        let x: CGFloat, y: CGFloat
        switch position {
        case .bottom: x = slot.midX; y = slot.minY - gap - h / 2
        case .top: x = slot.midX; y = slot.maxY + gap + h / 2
        case .left: x = slot.maxX + gap + w / 2; y = slot.midY
        case .right: x = slot.minX - gap - w / 2; y = slot.midY
        }
        return CGPoint(x: min(max(x, bounds.minX + w / 2), bounds.maxX - w / 2),
                       y: min(max(y, bounds.minY + h / 2), bounds.maxY - h / 2))
    }

    private var alignment: Alignment {
        switch position { case .bottom: return .bottom; case .top: return .top; case .left: return .leading; case .right: return .trailing }
    }
    private var bobOffset: CGSize {
        let d: CGFloat = bob ? 4 : 0
        switch position { case .bottom: return .init(width: 0, height: d); case .top: return .init(width: 0, height: -d)
        case .left: return .init(width: -d, height: 0); case .right: return .init(width: d, height: 0) }
    }

    var body: some View {
        let callout = VStack(alignment: .leading, spacing: 3) {
            Text(TerminalOnboarding.arrowTitle)
                .font(StockAppearance.font(size: 14, weight: .semibold))
                .foregroundStyle(Color(theme.accent))
            Text(TerminalOnboarding.arrowHint(leader: leader))
                .font(StockAppearance.font(size: 11))
                .foregroundStyle(Color(theme.fg))
        }
        .fixedSize()
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(Color(theme.bg).opacity(0.92))
        .overlay(Rectangle().strokeBorder(Color(theme.accent), lineWidth: 1))
        let arrow = OnboardingArrowShape(position: position)
            .stroke(Color(theme.accent), style: StrokeStyle(lineWidth: 2.5, lineCap: .square, lineJoin: .miter))
        Group {
            if position.isVertical {
                HStack(spacing: 6) {
                    if position == .right { callout; arrow.frame(width: 28, height: 18) }
                    else { arrow.frame(width: 28, height: 18); callout }
                }
            } else {
                VStack(spacing: 6) {
                    if position == .bottom { callout; arrow.frame(width: 18, height: 28) }
                    else { arrow.frame(width: 18, height: 28); callout }
                }
            }
        }
        .offset(bobOffset)
        .frame(width: Self.size.width, height: Self.size.height, alignment: alignment)
        .allowsHitTesting(false)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("dock-terminal-arrow")
        .onAppear {
            guard let motion = StockMotion.onboardingBob else { return }
            withAnimation(motion) { bob = true }
        }
    }
}

/// A straight arrow pointing at the dock edge (down for a bottom dock).
private struct OnboardingArrowShape: Shape {
    let position: DockPosition
    func path(in r: CGRect) -> Path {
        var p = Path()
        let head: CGFloat = 7
        switch position {
        case .bottom:
            p.move(to: .init(x: r.midX, y: r.minY)); p.addLine(to: .init(x: r.midX, y: r.maxY))
            p.move(to: .init(x: r.midX - head, y: r.maxY - head)); p.addLine(to: .init(x: r.midX, y: r.maxY)); p.addLine(to: .init(x: r.midX + head, y: r.maxY - head))
        case .top:
            p.move(to: .init(x: r.midX, y: r.maxY)); p.addLine(to: .init(x: r.midX, y: r.minY))
            p.move(to: .init(x: r.midX - head, y: r.minY + head)); p.addLine(to: .init(x: r.midX, y: r.minY)); p.addLine(to: .init(x: r.midX + head, y: r.minY + head))
        case .left:
            p.move(to: .init(x: r.maxX, y: r.midY)); p.addLine(to: .init(x: r.minX, y: r.midY))
            p.move(to: .init(x: r.minX + head, y: r.midY - head)); p.addLine(to: .init(x: r.minX, y: r.midY)); p.addLine(to: .init(x: r.minX + head, y: r.midY + head))
        case .right:
            p.move(to: .init(x: r.minX, y: r.midY)); p.addLine(to: .init(x: r.maxX, y: r.midY))
            p.move(to: .init(x: r.maxX - head, y: r.midY - head)); p.addLine(to: .init(x: r.maxX, y: r.midY)); p.addLine(to: .init(x: r.maxX - head, y: r.midY + head))
        }
        return p
    }
}
