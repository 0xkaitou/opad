import SwiftUI
import UIKit

/// Renders built-in host telemetry and portable `custom/*` Waybar pills in the bar's right group (Section 13.1).
struct WaybarWidgetPills: View {
    @ObservedObject var wm: WindowManager
    @ObservedObject var runner: WaybarWidgetRunner
    /// Only these widgets (lowercased names), for a `custom/<name>` or command module drawn in its own bar zone.
    var only: Set<String>? = nil
    /// Widgets drawn in a bar zone of their own, left out of the tray drawer.
    var excluding: Set<String> = []
    /// A command module's static tooltip, used when its output gives none.
    var fallbackTooltip: String? = nil

    private var theme: Theme { wm.theme }

    private var shown: [WaybarWidgetPillModel] {
        runner.pills.compactMap { pill in
            let name = pill.name.lowercased()
            if let only, !only.contains(name) { return nil }
            if excluding.contains(name) { return nil }
            var out = pill
            if (out.output.tooltip ?? "").isEmpty, let fallbackTooltip { out.output.tooltip = fallbackTooltip }
            return out
        }
    }

    var body: some View {
        let pills = shown
        if !pills.isEmpty {
            HStack(spacing: 6) {
                ForEach(pills) { pill in
                    WaybarWidgetPillButton(wm: wm, runner: runner, pill: pill, theme: theme)
                }
            }
        }
    }
}

private struct WaybarWidgetPillButton: View {
    @ObservedObject var wm: WindowManager
    @ObservedObject var runner: WaybarWidgetRunner
    let pill: WaybarWidgetPillModel
    let theme: Theme
    @State private var hovered = false

    private var foreground: UIColor {
        switch pill.output.tone {
        case .ok: return theme.ok
        case .warn: return theme.warn
        case .err: return theme.err
        case .muted: return theme.fgMuted
        case .fg: return theme.fg
        }
    }

    var body: some View {
        Button {
            runner.trigger(pill, inScratchpad: false)
        } label: {
            Text(pill.output.text)
                .lineLimit(1)
                .foregroundStyle(Color(foreground))
                .padding(.horizontal, 6)
                .frame(height: 20)
                .background(hovered ? Color(theme.borderInactive) : Color.clear)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverEffectDisabled(true)
        .focusEffectDisabled(true)
        .onHover { inside in
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) { hovered = inside }
            if inside, let tooltip = pill.output.tooltip, !tooltip.isEmpty {
                wm.widgetTooltip = WaybarTooltipState(
                    id: pill.id,
                    title: pill.name,
                    text: tooltip,
                    onClickRight: pill.onClickRight,
                    hostAlias: pill.hostAlias
                )
            } else if !inside, wm.widgetTooltip?.id == pill.id {
                wm.widgetTooltip = nil
            }
        }
        .simultaneousGesture(
            LongPressGesture(minimumDuration: 0.45).onEnded { _ in
                if let tooltip = pill.output.tooltip, !tooltip.isEmpty {
                    if wm.widgetTooltip?.id == pill.id {
                        wm.widgetTooltip = nil
                    } else {
                        wm.widgetTooltip = WaybarTooltipState(
                            id: pill.id,
                            title: pill.name,
                            text: tooltip,
                            onClickRight: pill.onClickRight,
                            hostAlias: pill.hostAlias
                        )
                    }
                } else if pill.onClickRight != nil {
                    runner.trigger(pill, inScratchpad: true)
                }
            }
        )
        .gesture(
            SecondaryClickDetector {
                if pill.onClickRight != nil {
                    runner.trigger(pill, inScratchpad: true)
                }
            }
        )
        .accessibilityLabel(pill.name)
        .accessibilityValue(pill.output.text)
        .accessibilityIdentifier("waybar-widget-\(pill.id)")
    }
}

/// Captures trackpad / mouse secondary (right) clicks for `on-click-right` -> scratchpad (Section 13.1).
private struct SecondaryClickDetector: UIGestureRecognizerRepresentable {
    let action: () -> Void

    func makeUIGestureRecognizer(context: Context) -> UITapGestureRecognizer {
        let tap = UITapGestureRecognizer()
        tap.buttonMaskRequired = .secondary
        tap.cancelsTouchesInView = false
        return tap
    }

    func handleUIGestureRecognizerAction(_ recognizer: UITapGestureRecognizer, context: Context) {
        if recognizer.state == .ended { action() }
    }
}

/// Stock fade-only tooltip surface rendered beneath the Waybar (Section 1.4 layersIn/layersOut).
struct WaybarTooltipOverlay: View {
    @ObservedObject var wm: WindowManager

    private var theme: Theme { wm.theme }

    var body: some View {
        ZStack(alignment: .topTrailing) {
            if let tip = wm.widgetTooltip {
                VStack(alignment: .leading, spacing: 6) {
                    Text(tip.text)
                        .font(StockAppearance.font(size: 11, weight: .regular))
                        .foregroundStyle(Color(theme.fg))
                        .fixedSize(horizontal: false, vertical: true)
                    if let rightCommand = tip.onClickRight, !rightCommand.isEmpty {
                        Button("Open in scratchpad") {
                            wm.widgetTooltip = nil
                            wm.openTUI(command: rightCommand, title: tip.title, hostAlias: tip.hostAlias, inScratchpad: true)
                        }
                        .font(StockAppearance.font(size: 11, weight: .semibold))
                        .foregroundStyle(Color(theme.accent))
                        .hoverEffectDisabled(true)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .frame(maxWidth: 320, alignment: .leading)
                .background(Color(theme.surface))
                .overlay {
                    Rectangle().strokeBorder(Color(theme.borderActive), lineWidth: ShellGeometry.borderWidth)
                }
                .transition(StockLayerTransition())
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
        .padding(.top, ShellGeometry.waybarHeight + 4)
        .padding(.trailing, 10)
        .animation(wm.widgetTooltip == nil ? StockMotion.layersOut : StockMotion.layersIn, value: wm.widgetTooltip != nil)
    }
}
