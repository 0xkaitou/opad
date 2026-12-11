import SwiftUI
import UIKit

/// Pure bridge from OPad's `Workspace` state into Rust `opad_core::workspace_preview`.
enum WorkspacePreviewBuilder {
    @MainActor
    static func buildLayout(
        workspace: Workspace,
        workspaceIndex: Int,
        stageSize: CGSize,
        wm: WindowManager? = nil
    ) -> WorkspacePreviewLayout {
        let safeStage = CGRect(
            origin: .zero,
            size: CGSize(
                width: max(stageSize.width, 320),
                height: max(stageSize.height, 200)
            )
        )
        let tiles = workspace.root?.tiles ?? []
        let minimizedIDs = workspace.floating?.minimized ?? []
        let normalizedRects: [UUID: CGRect] = {
            if workspace.isFloating {
                var frames = Dictionary(uniqueKeysWithValues: workspace.floatingFrames(in: safeStage).map { ($0.0.id, $0.1) })
                let tiled = Dictionary(uniqueKeysWithValues: workspace.floatingTiledFrames(in: safeStage).map { ($0.0.id, $0.1) })
                frames.merge(tiled) { _, new in new }
                return frames.mapValues { r in
                    CGRect(
                        x: r.minX / safeStage.width,
                        y: r.minY / safeStage.height,
                        width: r.width / safeStage.width,
                        height: r.height / safeStage.height
                    )
                }
            }
            if workspace.isScrolling {
                let count = max(tiles.count, 1)
                let colW = 1.0 / CGFloat(count)
                var map: [UUID: CGRect] = [:]
                for (i, tile) in tiles.enumerated() {
                    map[tile.id] = CGRect(x: CGFloat(i) * colW, y: 0, width: colW, height: 1)
                }
                return map
            }
            let pairs = workspace.root?.layout(in: .unit) ?? []
            return Dictionary(uniqueKeysWithValues: pairs.map { ($0.0.id, $0.1) })
        }()

        let inputs: [PreviewTileInput] = tiles.map { tile in
            let rect = normalizedRects[tile.id] ?? .unit
            return PreviewTileInput(
                id: tile.id.uuidString,
                x: Double(rect.minX),
                y: Double(rect.minY),
                w: Double(rect.width),
                h: Double(rect.height),
                kind: tile.kind.rawValue,
                title: displayTitle(for: tile, wm: wm),
                iconKey: iconKey(for: tile),
                focused: tile.id == workspace.focus,
                minimized: minimizedIDs.contains(tile.id)
            )
        }

        let input = WorkspacePreviewInput(
            workspaceId: UInt32(workspaceIndex + 1),
            layoutMode: workspace.mode.rawValue,
            stageWidth: Double(safeStage.width),
            stageHeight: Double(safeStage.height),
            tiles: inputs
        )
        return computeWorkspacePreviewLayout(input: input)
    }

    @MainActor
    static func displayTitle(for tile: Tile, wm: WindowManager? = nil) -> String {
        if tile.isPrivate { return "Private" }
        if tile.kind == .web {
            let surfaces = wm?.webSurfaces.object(forKey: tile.id as NSUUID)
            let activeWeb = surfaces?.browserContainer?.activeWebView ?? surfaces?.web
            let liveURL = activeWeb?.url?.absoluteString
            let liveTitle = activeWeb?.title ?? wm?.tileContexts[tile.id]?.title
            return WorkspacePreviewTitle.resolveWebTitle(
                address: tile.address,
                liveURL: liveURL,
                livePageTitle: liveTitle,
                explicitTitle: tile.tuiTitle,
                isWebApp: tile.webApp == true,
                isIncognito: tile.isIncognito,
                configuredWebApps: wm?.config.webApps ?? [],
                stockWebApps: StockWebApps.bundled
            )
        }
        if let tui = tile.tuiTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !tui.isEmpty {
            return tui
        }
        if let addr = tile.address?.trimmingCharacters(in: .whitespacesAndNewlines), !addr.isEmpty {
            return addr
        }
        switch tile.kind {
        case .terminal: return "Terminal"
        case .web: return tile.isIncognito ? "Private Web" : "Browser"
        case .pencil: return "Sketch"
        case .notes: return "Notes"
        case .files: return "Files"
        case .calculator: return "Calculator"
        case .settings: return "Settings"
        case .remoteDisplay: return "Linux GUI"
        case .gameStream: return "Game Stream"
        case .share: return "Shared"
        case .viewer: return "Viewer"
        case .codex: return "Codex"
        }
    }

    static func iconKey(for tile: Tile) -> String {
        tile.kind.rawValue
    }

    static func glyph(for iconKey: String) -> String {
        switch iconKey {
        case "terminal": return "󰆍"
        case "web": return "󰖟"
        case "pencil": return "󰏪"
        case "notes": return "󰠮"
        case "files": return "󰉋"
        case "calculator": return "󰃬"
        case "settings": return "󰒓"
        case "remote-display": return "󰍹"
        case "game-stream": return BarGlyph.g(0xF0EB5)
        case "viewer": return "󰋩"
        default: return "󰖯"
        }
    }
}

/// Hover-intent state machine for Waybar workspace buttons (1–9).
/// - 180 ms hover-intent delay on first enter prevents flicker when sweeping across the bar.
/// - Instant 0 ms switch when moving from one workspace pill to another while a preview is already open.
/// - 160 ms grace delay on pill exit lets the pointer glide smoothly onto the preview card.
/// - Instant dismiss on primary press-down so direct workspace clicks have zero latency regression.
@MainActor final class WorkspaceHoverController: ObservableObject {
    static let hoverIntentMilliseconds: UInt64 = 180
    static let dismissGraceMilliseconds: UInt64 = 160

    @Published private(set) var visibleWorkspace: Int? = nil
    @Published var anchorFrames: [Int: CGRect] = [:]

    private var hoveredPill: Int? = nil
    private var hoveringCard = false
    private var showTask: Task<Void, Never>?
    private var hideTask: Task<Void, Never>?
    private let hoverIntentNs: UInt64
    private let dismissGraceNs: UInt64

    init(
        hoverIntentMilliseconds: UInt64 = WorkspaceHoverController.hoverIntentMilliseconds,
        dismissGraceMilliseconds: UInt64 = WorkspaceHoverController.dismissGraceMilliseconds
    ) {
        self.hoverIntentNs = hoverIntentMilliseconds * 1_000_000
        self.dismissGraceNs = dismissGraceMilliseconds * 1_000_000
    }

    func pointerEnteredPill(_ index: Int, occupied: Bool, enabled: Bool) {
        guard enabled, occupied, (0..<9).contains(index) else {
            hoveredPill = nil
            showTask?.cancel()
            showTask = nil
            if visibleWorkspace != nil && !hoveringCard {
                scheduleHide()
            }
            return
        }
        hoveredPill = index
        hideTask?.cancel()
        hideTask = nil

        if visibleWorkspace != nil {
            // Instant switch between occupied workspace pills once preview is open.
            showTask?.cancel()
            showTask = nil
            visibleWorkspace = index
            return
        }

        showTask?.cancel()
        showTask = Task { [weak self] in
            guard let self else { return }
            if hoverIntentNs > 0 {
                try? await Task.sleep(nanoseconds: hoverIntentNs)
            }
            guard !Task.isCancelled, self.hoveredPill == index else { return }
            self.visibleWorkspace = index
        }
    }

    func pointerExitedPill(_ index: Int) {
        if hoveredPill == index {
            hoveredPill = nil
        }
        showTask?.cancel()
        showTask = nil
        if visibleWorkspace != nil && !hoveringCard {
            scheduleHide()
        }
    }

    func pointerEnteredCard() {
        hoveringCard = true
        hideTask?.cancel()
        hideTask = nil
    }

    func pointerExitedCard() {
        hoveringCard = false
        if hoveredPill == nil {
            scheduleHide()
        }
    }

    func showImmediately(_ index: Int) {
        guard (0..<9).contains(index) else { return }
        showTask?.cancel()
        hideTask?.cancel()
        showTask = nil
        hideTask = nil
        visibleWorkspace = index
    }

    func dismissImmediately() {
        hoveredPill = nil
        hoveringCard = false
        showTask?.cancel()
        hideTask?.cancel()
        showTask = nil
        hideTask = nil
        visibleWorkspace = nil
    }

    private func scheduleHide() {
        hideTask?.cancel()
        hideTask = Task { [weak self] in
            guard let self else { return }
            if dismissGraceNs > 0 {
                try? await Task.sleep(nanoseconds: dismissGraceNs)
            }
            guard !Task.isCancelled, self.hoveredPill == nil, !self.hoveringCard else { return }
            self.visibleWorkspace = nil
        }
    }
}

/// Anchored Waybar hover preview overlay displaying either a live cached workspace thumbnail
/// with interactive tile highlight overlays, or a crisp Omarchy schematic layout computed by Rust `opad-core`.
struct WorkspacePreviewOverlay: View {
    @ObservedObject var wm: WindowManager
    @ObservedObject var hover: WorkspaceHoverController
    @ObservedObject var snapshots: WorkspaceSnapshotCache
    let size: CGSize

    private var t: Theme { wm.theme }

    var body: some View {
        ZStack(alignment: .topLeading) {
            if wm.workspacePreviewEnabled,
               wm.panel == nil,
               let wsIndex = hover.visibleWorkspace,
               wm.desk.spaces.indices.contains(wsIndex),
               let space = Optional(wm.desk.spaces[wsIndex]),
               let tiles = space.root?.tiles, !tiles.isEmpty {
                let stageSize = wm.area.size.width > 10 ? wm.area.size : size
                let layout = WorkspacePreviewBuilder.buildLayout(
                    workspace: space,
                    workspaceIndex: wsIndex,
                    stageSize: stageSize,
                    wm: wm
                )
                let hasPrivateTile = tiles.contains(where: { $0.isPrivate || $0.isIncognito })
                let thumbnail = hasPrivateTile ? nil : snapshots.snapshot(for: wsIndex, expectedTileCount: tiles.count)
                let barBottom = wm.barPosition == .bottom
                let placement = WorkspacePreviewAnchor.resolve(
                    recorded: hover.anchorFrames[wsIndex],
                    workspaceIndex: wsIndex,
                    stageSize: size,
                    barBottom: barBottom,
                    barHeight: ShellGeometry.waybarHeight,
                    cellWidth: CGFloat(BarWorkspaces.cell),
                    cellSpacing: CGFloat(BarWorkspaces.spacing)
                )
                let cardWidth = CGFloat(layout.cardWidth)
                let originX = BarPanelLayout.originX(
                    iconMidX: placement.anchor.midX,
                    screenWidth: size.width,
                    width: cardWidth
                )
                let anchorUnitX = BarPanelLayout.scaleAnchorX(
                    iconMidX: placement.anchor.midX,
                    originX: originX,
                    width: cardWidth
                )

                WorkspacePreviewCard(
                    wm: wm,
                    workspaceIndex: wsIndex,
                    layout: layout,
                    thumbnail: thumbnail,
                    isActiveWorkspace: wm.desk.active == wsIndex
                )
                .onHover { inside in
                    if inside { hover.pointerEnteredCard() } else { hover.pointerExitedCard() }
                }
                .padding(.leading, originX)
                .padding(.top, placement.topPadding)
                .padding(.bottom, placement.bottomPadding)
                .frame(width: size.width, height: barBottom ? size.height : nil, alignment: barBottom ? .bottomLeading : .topLeading)
                .id("ws-preview-\(wsIndex)")
                .transition(BarPanelTransition(anchor: UnitPoint(x: anchorUnitX, y: barBottom ? 1 : 0)))
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .animation(hover.visibleWorkspace == nil ? StockMotion.barPanelOut : StockMotion.barPanelIn, value: hover.visibleWorkspace != nil)
    }
}

struct WorkspacePreviewCard: View {
    @ObservedObject var wm: WindowManager
    let workspaceIndex: Int
    let layout: WorkspacePreviewLayout
    let thumbnail: UIImage?
    let isActiveWorkspace: Bool

    private var t: Theme { wm.theme }

    var body: some View {
        let cardW = CGFloat(layout.cardWidth)
        let cardH = CGFloat(layout.cardHeight)
        VStack(alignment: .leading, spacing: 0) {
            // Header bar: clicking anywhere on header switches to this workspace.
            Button {
                wm.switchWorkspace(to: workspaceIndex)
            } label: {
                HStack(spacing: 6) {
                    Text("WORKSPACE \(workspaceIndex + 1)")
                        .font(StockAppearance.font(size: 10, weight: .bold))
                        .foregroundStyle(Color(isActiveWorkspace ? t.accent : t.fg))
                    Text(layout.layoutMode.uppercased())
                        .font(StockAppearance.font(size: 9, weight: .semibold))
                        .foregroundStyle(Color(t.fgMuted))
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .overlay { Rectangle().strokeBorder(Color(t.borderInactive), lineWidth: 1) }
                    Spacer()
                    Text("\(layout.totalTileCount) \(layout.totalTileCount == 1 ? "tile" : "tiles")")
                        .font(StockAppearance.font(size: 10))
                        .foregroundStyle(Color(t.fgMuted))
                }
                .padding(.horizontal, 8)
                .frame(height: 26)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .hoverEffectDisabled(true)
            .background(Color(t.surface))
            .accessibilityIdentifier("workspace-preview-header-\(workspaceIndex + 1)")

            Rectangle().fill(Color(t.borderInactive).opacity(0.6)).frame(height: 1)

            // Preview stage: live cached thumbnail OR crisp Omarchy schematic from Rust layout boxes.
            ZStack(alignment: .topLeading) {
                if let thumbnail {
                    Image(uiImage: thumbnail)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: cardW, height: cardH)
                        .clipped()
                        .overlay { Color(t.bg).opacity(0.22) }
                        .allowsHitTesting(false)
                } else {
                    Color(t.bg)
                        .overlay { Color(t.accent).opacity(0.06) }
                        .onTapGesture { wm.switchWorkspace(to: workspaceIndex) }
                }

                ForEach(Array(layout.tiles.enumerated()), id: \.element.id) { _, box in
                    miniatureTile(box, hasThumbnail: thumbnail != nil)
                }

                if layout.overflowCount > 0 {
                    Text("+\(layout.overflowCount) more")
                        .font(StockAppearance.font(size: 9, weight: .bold))
                        .foregroundStyle(Color(t.bg))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(Color(t.accent))
                        .frame(width: cardW - 8, height: cardH - 8, alignment: .bottomTrailing)
                        .allowsHitTesting(false)
                }
            }
            .frame(width: cardW, height: cardH, alignment: .topLeading)
            .clipped()
        }
        .frame(width: cardW)
        .background(Color(t.bg))
        .overlay { Rectangle().strokeBorder(Color(t.accent), lineWidth: 2) }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("workspace-preview-card-\(workspaceIndex + 1)")
    }

    private func miniatureTile(_ box: PreviewTileBox, hasThumbnail: Bool) -> some View {
        let w = CGFloat(box.width)
        let h = CGFloat(box.height)
        let showTitle = w >= 54 && h >= 28
        let borderColor = box.focused ? t.accent : t.borderInactive
        let borderWidth: CGFloat = box.focused ? 2 : 1

        return Button {
            wm.switchWorkspace(to: workspaceIndex, focusing: UUID(uuidString: box.id))
        } label: {
            ZStack(alignment: .center) {
                if hasThumbnail {
                    Color(box.focused ? t.accent : t.bg).opacity(box.focused ? 0.14 : 0.08)
                } else {
                    Color(t.surface).opacity(box.minimized ? 0.45 : 0.94)
                }

                VStack(spacing: 3) {
                    if showTitle {
                        HStack(spacing: 4) {
                            NerdIcon(WorkspacePreviewBuilder.glyph(for: box.iconKey), size: 11)
                                .foregroundStyle(Color(box.focused ? t.accent : t.fg))
                            Text(box.title)
                                .font(StockAppearance.font(size: 9, weight: box.focused ? .bold : .regular))
                                .foregroundStyle(Color(t.fg))
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(Color(t.bg).opacity(hasThumbnail ? 0.85 : 0.72))
                        .overlay { Rectangle().strokeBorder(Color(borderColor).opacity(0.6), lineWidth: 1) }
                    } else {
                        NerdIcon(WorkspacePreviewBuilder.glyph(for: box.iconKey), size: 11)
                            .foregroundStyle(Color(box.focused ? t.accent : t.fg))
                            .padding(3)
                            .background(Color(t.bg).opacity(hasThumbnail ? 0.85 : 0.72))
                    }
                }
                .padding(3)
            }
            .frame(width: w, height: h)
            .overlay { Rectangle().strokeBorder(Color(borderColor), lineWidth: borderWidth) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverEffectDisabled(true)
        .offset(x: CGFloat(box.x), y: CGFloat(box.y))
        .accessibilityLabel("\(box.title) in workspace \(workspaceIndex + 1)")
        .accessibilityIdentifier("workspace-preview-tile-\(box.id)")
    }
}
