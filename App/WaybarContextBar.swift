import SwiftUI

/// Crisp 1-row Omarchy contextual touch bar anchored right beneath Waybar when
/// the user taps the focused tile title. Zero permanent chrome when closed.
struct WaybarContextBarOverlay: View {
    @ObservedObject var wm: WindowManager

    private var theme: Theme { wm.theme }

    var body: some View {
        ZStack(alignment: .top) {
            if wm.contextBarOpen, let tile = wm.currentTile, wm.panel == nil {
                Color.clear
                    .contentShape(Rectangle())
                    .ignoresSafeArea()
                    .onTapGesture {
                        wm.contextBarOpen = false
                    }
                    .accessibilityHidden(true)

                WaybarContextBarRow(
                    wm: wm,
                    tile: tile,
                    actions: WaybarContextBarModel.actions(
                        for: tile.kind,
                        showsHeaders: wm.showsHeaders,
                        isMonocle: wm.desk.scratchpad?.visible == true
                            ? (wm.desk.scratchpad?.monocle == true)
                            : wm.desk.current.monocle
                    )
                )
                .padding(.top, ShellGeometry.waybarHeight)
                .padding(.horizontal, ShellGeometry.outerGap)
                .transition(StockLayerTransition())
            }
        }
        .animation(wm.contextBarOpen ? StockMotion.fadeLayersIn : StockMotion.fadeLayersOut, value: wm.contextBarOpen)
        .zIndex(25)
    }
}

private struct WaybarContextBarRow: View {
    @ObservedObject var wm: WindowManager
    let tile: Tile
    let actions: [WaybarContextAction]

    private var theme: Theme { wm.theme }

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 0) {
                ForEach(Array(actions.enumerated()), id: \.element.id) { index, action in
                    if index > 0 {
                        Rectangle()
                            .fill(Color(theme.borderInactive))
                            .frame(width: 1, height: 16)
                    }
                    Button {
                        wm.performContextBarAction(action.kind, for: tile)
                    } label: {
                        Text(action.title)
                            .font(StockAppearance.font(size: 11, weight: action.isActive ? .semibold : .regular))
                            .foregroundStyle(Color(foreground(for: action)))
                            .padding(.horizontal, 12)
                            .frame(minHeight: 34)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(action.title)
                    .accessibilityIdentifier("context-bar-\(action.kind.rawValue)")
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .background(Color(theme.surface))
        .overlay {
            Rectangle()
                .strokeBorder(Color(theme.borderActive), lineWidth: ShellGeometry.borderWidth)
                .allowsHitTesting(false)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("waybar-context-bar")
    }

    private func foreground(for action: WaybarContextAction) -> UIColor {
        if action.isDestructive { return theme.err }
        if action.isActive { return theme.accent }
        return theme.fg
    }
}
