import SwiftUI

/// swayosd-style pill: sharp rectangle, 2 px active border, bottom-centre. Fades only (no springs or slides).
/// Geometry and content come from `Core/OSDModel.swift`; this view only draws them.
struct OSDView: View {
    let content: OSDContent
    let theme: Theme
    let bounds: CGSize

    var body: some View {
        let frame = OSDMetrics.frame(for: content, in: bounds)
        let hasBar = content.progress != nil
        HStack(spacing: hasBar ? OSDMetrics.gap : OSDMetrics.messageGap) {
            NerdIcon(content.glyph, size: OSDMetrics.glyphSize)
                .foregroundStyle(content.tone == .error ? Color(theme.err) : Color(theme.fg))
                .frame(width: OSDMetrics.glyphColumn)
            if let progress = content.progress {
                ZStack(alignment: .leading) {
                    Rectangle().fill(Color(theme.fg).opacity(OSDMetrics.trackAlpha))
                    Rectangle().fill(Color(theme.accent)).frame(width: OSDMetrics.barWidth * CGFloat(min(1, max(0, progress))))
                }
                .frame(width: OSDMetrics.barWidth, height: OSDMetrics.barHeight)
            }
            if let label = content.label, !label.isEmpty {
                Text(label).lineLimit(1)
                    .font(StockAppearance.font(size: OSDMetrics.labelSize, weight: .bold))
                    .foregroundStyle(Color(theme.fg))
                    .frame(maxWidth: .infinity, alignment: hasBar ? .trailing : .leading)
            }
        }
        .padding(.horizontal, OSDMetrics.padding)
        .frame(width: frame.width, height: frame.height)
        .background(Color(theme.bg).opacity(OSDMetrics.backgroundAlpha), ignoresSafeAreaEdges: [])
        .overlay(Rectangle().strokeBorder(Color(theme.accent), lineWidth: OSDMetrics.borderWidth))
        .padding(.bottom, bounds.height - frame.maxY)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(content.label ?? content.glyph)
    }
}
