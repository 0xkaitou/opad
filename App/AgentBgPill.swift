import SwiftUI
import UIKit

/// Stable UIKit pointer-hover sensor (`UIHoverGestureRecognizer`) that claims ONLY `.hover` events
/// (passing all touches and clicks straight through to SwiftUI buttons underneath) and NEVER emits
/// spurious `false` glitches when `@ObservedObject var wm` re-renders during rapid agent API bursts.
struct AgentBgHoverSensor: UIViewRepresentable {
    let onHover: (Bool) -> Void

    final class SensorView: UIView {
        var onHover: (Bool) -> Void = { _ in }
        private var hovering = false

        override init(frame: CGRect) {
            super.init(frame: frame)
            backgroundColor = .clear
            isAccessibilityElement = false
            addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(handleHover(_:))))
        }

        required init?(coder: NSCoder) { nil }

        override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
            guard event?.type == .hover else { return nil }
            return super.hitTest(point, with: event)
        }

        @objc private func handleHover(_ g: UIHoverGestureRecognizer) {
            switch g.state {
            case .began, .changed:
                if !hovering {
                    hovering = true
                    onHover(true)
                }
            case .ended, .cancelled, .failed:
                if hovering {
                    hovering = false
                    onHover(false)
                }
            default:
                break
            }
        }
    }

    func makeUIView(context: Context) -> SensorView {
        let v = SensorView()
        v.onHover = onHover
        return v
    }

    func updateUIView(_ view: SensorView, context: Context) {
        view.onHover = onHover
    }
}

/// Identifies a live preview target inside the `OPad Use` Waybar hover-peek card:
/// either a hidden offscreen `opad-ctl bg` session or an active background workspace (0-based index).
enum AgentPeekTarget: Hashable {
    case bgSession(String)
    case workspace(Int)

    var pillTitle: String {
        switch self {
        case .bgSession(let name): return name
        case .workspace(let ws): return "ws \(ws + 1)"
        }
    }

    var motionKey: AgentPeekMotionKey {
        switch self {
        case .bgSession(let name): return .bgSession(name)
        case .workspace(let ws): return .workspace(ws)
        }
    }
}

/// Coordinates trackpad hover-peek (110 ms smooth hover-intent open, 380 ms leave grace between
/// the Waybar eye icon and the popup card via zero-gap bridge) alongside touch tap pin/unpin —
/// never steals keyboard focus and pauses background workspace expiry while hovered/open.
@MainActor final class AgentBgHoverCoordinator: ObservableObject {
    static let shared = AgentBgHoverCoordinator()
    static let hoverOpenMs: UInt64 = 110
    static let leaveGraceMs: UInt64 = 380

    @Published private(set) var pillHovered = false
    @Published private(set) var cardHovered = false
    @Published private(set) var pinnedByTap = false

    var isHovering: Bool { pillHovered || cardHovered }

    private var openTask: Task<Void, Never>?
    private var leaveTask: Task<Void, Never>?

    private init() {}

    func setPillHovered(_ hovering: Bool, wm: WindowManager) {
        pillHovered = hovering
        if hovering {
            leaveTask?.cancel()
            leaveTask = nil
            guard wm.hasAnyAgentActivity, !wm.agentBgPeekOpen else { return }
            openTask?.cancel()
            openTask = Task { @MainActor [weak self, weak wm] in
                try? await Task.sleep(for: .milliseconds(Self.hoverOpenMs))
                guard !Task.isCancelled, let self, let wm else { return }
                if self.pillHovered && wm.hasAnyAgentActivity {
                    wm.agentBgPeekOpen = true
                }
            }
        } else {
            openTask?.cancel()
            openTask = nil
            scheduleLeaveClose(wm: wm)
        }
    }

    func setCardHovered(_ hovering: Bool, wm: WindowManager) {
        cardHovered = hovering
        if hovering {
            leaveTask?.cancel()
            leaveTask = nil
        } else {
            scheduleLeaveClose(wm: wm)
        }
    }

    func toggleTap(wm: WindowManager) {
        openTask?.cancel()
        openTask = nil
        leaveTask?.cancel()
        leaveTask = nil
        if pinnedByTap {
            pinnedByTap = false
            wm.agentBgPeekOpen = false
        } else if wm.agentBgPeekOpen && pillHovered {
            pinnedByTap = true
        } else if wm.agentBgPeekOpen {
            wm.agentBgPeekOpen = false
        } else if wm.hasAnyAgentActivity {
            pinnedByTap = true
            wm.agentBgPeekOpen = true
        }
    }

    func dismiss(wm: WindowManager) {
        openTask?.cancel()
        openTask = nil
        leaveTask?.cancel()
        leaveTask = nil
        pinnedByTap = false
        pillHovered = false
        cardHovered = false
        if wm.agentBgPeekOpen {
            wm.agentBgPeekOpen = false
        }
    }

    private func scheduleLeaveClose(wm: WindowManager) {
        leaveTask?.cancel()
        guard !pinnedByTap else { return }
        leaveTask = Task { @MainActor [weak self, weak wm] in
            try? await Task.sleep(for: .milliseconds(Self.leaveGraceMs))
            guard !Task.isCancelled, let self, let wm else { return }
            if !self.pillHovered && !self.cardHovered && !self.pinnedByTap {
                wm.agentBgPeekOpen = false
            }
        }
    }
}

/// Borderless ambient Waybar icon for active background agent activity (`opad-ctl bg` sessions
/// OR background workspace mutations such as silent Sketchpad opens & PencilKit drawing).
/// Auto-hidden when idle; hovering opens the live `oma-use`-style peek card beneath Waybar
/// and tapping pins/unpins it on touch — zero box, zero text, zero focus steal.
struct AgentBgPill: View {
    @ObservedObject var wm: WindowManager
    let theme: Theme
    @ObservedObject private var hover = AgentBgHoverCoordinator.shared

    private var activeWorkspaces: [Int] {
        wm.activeAgentWorkspaces.keys.sorted()
    }

    private var accessibilityDetail: String {
        var parts: [String] = []
        if wm.desk.totalAgentTileCount > 0 {
            let n = wm.desk.totalAgentTileCount
            parts.append("\(n) hidden \(n == 1 ? "window" : "windows")")
        }
        if !activeWorkspaces.isEmpty {
            let wsList = activeWorkspaces.map { "WS \($0 + 1)" }.joined(separator: ", ")
            parts.append("active on \(wsList)")
        }
        return parts.isEmpty ? "background agent active" : parts.joined(separator: " · ")
    }

    var body: some View {
        if wm.hasAnyAgentActivity {
            Button {
                hover.toggleTap(wm: wm)
            } label: {
                BarIcon(
                    glyph: BarGlyph.agentBg,
                    color: (hover.pillHovered || wm.agentBgPeekOpen) ? theme.accent : theme.fg
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(BarPressStyle())
            .hoverEffectDisabled(true)
            .overlay {
                AgentBgHoverSensor { hovering in
                    hover.setPillHovered(hovering, wm: wm)
                }
            }
            .accessibilityLabel("OPad Use background activity")
            .accessibilityValue(accessibilityDetail)
            .accessibilityIdentifier("waybar-agent-bg-pill")
            .onChange(of: wm.hasAnyAgentActivity) { _, active in
                if !active {
                    hover.dismiss(wm: wm)
                }
            }
        }
    }
}

/// Lightweight 30 FPS live-motion Canvas layered over the 336×202 hover-peek preview ONLY while open:
///   - During a 2.6 s stroke-draw burst: glowing agent pen cursor + fading live ink trail gliding along polylines.
///   - During a 1.2 s tile-open event: fading accent highlight border around the newly opened tile + cursor landing.
///   - While idle/thinking between API calls: gentle drifting/breathing agent cursor + subtle scan-line shimmer.
private struct AgentPeekLiveMotionLayer: View {
    let wm: WindowManager
    let target: AgentPeekTarget
    let theme: Theme

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { timeline in
            let now = timeline.date
            let motion = wm.agentPeekMotion[target.motionKey]
            Canvas { ctx, size in
                let accentColor = Color(theme.accent)
                let w = size.width
                let h = size.height
                let t = now.timeIntervalSinceReferenceDate

                // 1. Subtle live scan-line shimmer across the frame so motion is unmistakable while open
                let scanPhase = (t * 0.42).truncatingRemainder(dividingBy: 1.0)
                let scanY = CGFloat(scanPhase) * h
                let shimmerRect = CGRect(x: 0, y: scanY - 12, width: w, height: 24)
                let shimmerGrad = Gradient(colors: [
                    accentColor.opacity(0),
                    accentColor.opacity(0.08),
                    accentColor.opacity(0)
                ])
                ctx.fill(
                    Path(shimmerRect),
                    with: .linearGradient(
                        shimmerGrad,
                        startPoint: CGPoint(x: 0, y: shimmerRect.minY),
                        endPoint: CGPoint(x: 0, y: shimmerRect.maxY)
                    )
                )

                // 2. Tile-open highlight border pulse (1.2 s)
                var cursorPoint: CGPoint?
                var cursorTint = accentColor
                if let hl = motion?.activeTileHighlight(at: now) {
                    let tileRect = CGRect(
                        x: hl.rect.minX * w,
                        y: hl.rect.minY * h,
                        width: hl.rect.width * w,
                        height: hl.rect.height * h
                    ).insetBy(dx: 1, dy: 1)
                    ctx.fill(Path(tileRect), with: .color(accentColor.opacity(0.10 * hl.opacity)))
                    ctx.stroke(Path(tileRect), with: .color(accentColor.opacity(0.90 * hl.opacity)), lineWidth: 2)
                    cursorPoint = CGPoint(x: tileRect.midX, y: tileRect.midY)
                }

                // 3. Active PencilKit stroke-draw playback (2.6 s): fading trail + glowing pen tip
                if let sample = motion?.sampleStrokeCursor(at: now) {
                    let strokeColor: Color = {
                        if let hex = sample.colorHex, let rgba = PencilRGBA.parseHex(hex) {
                            return Color(red: rgba.r, green: rgba.g, blue: rgba.b, opacity: rgba.a)
                        }
                        return accentColor
                    }()
                    cursorTint = strokeColor
                    cursorPoint = CGPoint(x: sample.point.x * w, y: sample.point.y * h)
                    if sample.trail.count >= 2 {
                        var trailPath = Path()
                        let first = CGPoint(x: sample.trail[0].x * w, y: sample.trail[0].y * h)
                        trailPath.move(to: first)
                        for pt in sample.trail.dropFirst() {
                            trailPath.addLine(to: CGPoint(x: pt.x * w, y: pt.y * h))
                        }
                        ctx.stroke(trailPath, with: .color(strokeColor.opacity(0.35)), lineWidth: 4.5)
                        ctx.stroke(trailPath, with: .color(strokeColor.opacity(0.95)), lineWidth: 2.0)
                    }
                }

                // 4. Ambient breathing/drifting glowing agent cursor when between API calls
                let tip: CGPoint = cursorPoint ?? CGPoint(
                    x: w * (0.50 + 0.24 * CGFloat(sin(t * 0.95))),
                    y: h * (0.50 + 0.16 * CGFloat(cos(t * 1.35)))
                )
                let pulse = 0.5 + 0.5 * sin(t * 5.2)
                let haloRadius: CGFloat = 7.0 + CGFloat(pulse) * 4.0
                let haloRect = CGRect(x: tip.x - haloRadius, y: tip.y - haloRadius, width: haloRadius * 2, height: haloRadius * 2)
                ctx.fill(Path(ellipseIn: haloRect), with: .color(cursorTint.opacity(0.26 - 0.10 * pulse)))
                ctx.stroke(Path(ellipseIn: haloRect), with: .color(cursorTint.opacity(0.60)), lineWidth: 1)

                let dotRadius: CGFloat = 3.0
                let dotRect = CGRect(x: tip.x - dotRadius, y: tip.y - dotRadius, width: dotRadius * 2, height: dotRadius * 2)
                ctx.fill(Path(ellipseIn: dotRect), with: .color(cursorTint))
            }
            .allowsHitTesting(false)
        }
    }
}

/// Non-focus-stealing Omarchy popup card matching `oma-use` `BarWidget.qml` 1:1:
/// clean `OPad Use` + animated `LIVE` badge, meta subtitle, optional switcher pills (both `bg` sessions
/// and background workspaces `ws N`), 220 ms live composite preview + 30 FPS motion layer, up to 3 plain
/// `· <title>` rows, and a subtle equal-width 28 pt bottom action bar.
struct AgentBgPeekOverlay: View {
    @ObservedObject var wm: WindowManager
    @ObservedObject private var hover = AgentBgHoverCoordinator.shared

    @State private var selectedTarget: AgentPeekTarget?
    @State private var previewImage: UIImage?
    @State private var hoveredAction: String?

    private static let cardWidth: CGFloat = 360
    private static let cardPadding: CGFloat = 12
    private static let previewWidth: CGFloat = cardWidth - cardPadding * 2   // 336
    private static let previewHeight: CGFloat = (previewWidth * 0.60).rounded() // 202
    private static let previewIntervalMs: UInt64 = 220
    private static let hoverBridgeHeight: CGFloat = 8

    private var theme: Theme { wm.theme }

    private var activeSessions: [String] {
        wm.desk.agentSessionNames.filter { (wm.desk.agentSpaces[$0]?.root?.tiles.count ?? 0) > 0 }
    }

    private var activeWorkspaces: [Int] {
        wm.activeAgentWorkspaces.keys.sorted()
    }

    private var allTargets: [AgentPeekTarget] {
        activeSessions.map { .bgSession($0) } + activeWorkspaces.map { .workspace($0) }
    }

    private var effectiveTarget: AgentPeekTarget? {
        if let selectedTarget, allTargets.contains(selectedTarget) { return selectedTarget }
        return allTargets.first
    }

    private var isVisible: Bool { wm.agentBgPeekOpen && effectiveTarget != nil }

    var body: some View {
        let targets = allTargets
        let target = effectiveTarget
        let align: Alignment = wm.barPosition == .bottom ? .bottomTrailing : .topTrailing
        let isBottomBar = wm.barPosition == .bottom

        ZStack(alignment: align) {
            if isVisible, let target {
                let tiles: [Tile] = {
                    switch target {
                    case .bgSession(let session):
                        return wm.desk.agentSpaces[session]?.root?.tiles ?? []
                    case .workspace(let ws):
                        return wm.desk.spaces.indices.contains(ws) ? (wm.desk.spaces[ws].root?.tiles ?? []) : []
                    }
                }()
                let windowWord = tiles.count == 1 ? "window" : "windows"
                let metaLine: String = {
                    switch target {
                    case .bgSession(let session):
                        let stageW = Int(AgentSpacePolicy.stageSize.width)
                        let stageH = Int(AgentSpacePolicy.stageSize.height)
                        return "\(session) · \(stageW)×\(stageH) · \(tiles.count) \(windowWord)"
                    case .workspace(let ws):
                        return "Workspace \(ws + 1) · \(tiles.count) \(windowWord)"
                    }
                }()

                VStack(spacing: 0) {
                    // Invisible zero-gap hover bridge connecting the Waybar eye icon straight to the card (top bar)
                    if !isBottomBar {
                        Color.clear
                            .frame(width: Self.cardWidth, height: Self.hoverBridgeHeight)
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        // 1. Header row ONLY: icon + "OPad Use" + animated LIVE badge
                        HStack(spacing: 8) {
                            HStack(spacing: 6) {
                                NerdIcon(BarGlyph.agentBg, size: 13)
                                    .foregroundStyle(Color(theme.fg))
                                Text("OPad Use")
                                    .font(StockAppearance.font(size: 13, weight: .bold))
                                    .foregroundStyle(Color(theme.fg))
                                    .lineLimit(1)
                            }
                            TimelineView(.animation(minimumInterval: 1.0 / 15.0)) { tl in
                                let pulse = 0.45 + 0.55 * (0.5 + 0.5 * sin(tl.date.timeIntervalSinceReferenceDate * 4.2))
                                HStack(spacing: 4) {
                                    Circle()
                                        .fill(Color(theme.accent).opacity(pulse))
                                        .frame(width: 5, height: 5)
                                    Text("LIVE")
                                        .font(StockAppearance.font(size: 10, weight: .bold))
                                        .foregroundStyle(Color(theme.accent))
                                }
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color(theme.accent).opacity(0.18))
                                .overlay(Rectangle().strokeBorder(Color(theme.accent).opacity(0.65), lineWidth: 1))
                            }
                            Spacer(minLength: 0)
                        }

                        // 2. Meta subtitle
                        Text(metaLine)
                            .font(StockAppearance.font(size: 11))
                            .foregroundStyle(Color(theme.fg).opacity(0.72))
                            .lineLimit(1)
                            .truncationMode(.tail)

                        // 3. Switcher pills (only when >1 bg session / background workspace is active)
                        if targets.count > 1 {
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 6) {
                                    ForEach(targets, id: \.self) { item in
                                        let selected = item == target
                                        Button {
                                            selectedTarget = item
                                        } label: {
                                            Text(item.pillTitle)
                                                .font(StockAppearance.font(size: 11, weight: selected ? .bold : .regular))
                                                .foregroundStyle(Color(theme.fg))
                                                .padding(.horizontal, 8)
                                                .padding(.vertical, 3)
                                                .background(selected ? Color(theme.accent).opacity(0.22) : Color(theme.fg).opacity(0.06))
                                                .overlay(Rectangle().strokeBorder(
                                                    selected ? Color(theme.accent) : Color(theme.borderInactive),
                                                    lineWidth: 1
                                                ))
                                        }
                                        .buttonStyle(.plain)
                                        .hoverEffectDisabled(true)
                                    }
                                }
                            }
                        }

                        // 4. Live preview frame (336 × 202, refreshing every 220 ms + 30 FPS motion overlay)
                        ZStack {
                            Color(theme.surface)
                            if let previewImage {
                                Image(uiImage: previewImage)
                                    .resizable()
                                    .aspectRatio(contentMode: .fit)
                                    .padding(1)
                            } else {
                                Text("Capturing live preview…")
                                    .font(StockAppearance.font(size: 11))
                                    .foregroundStyle(Color(theme.fg).opacity(0.6))
                            }
                            AgentPeekLiveMotionLayer(wm: wm, target: target, theme: theme)
                        }
                        .frame(width: Self.previewWidth, height: Self.previewHeight)
                        .clipped()
                        .overlay(Rectangle().strokeBorder(Color(theme.borderInactive), lineWidth: 1))

                        // 5. Open window titles (up to 3, plain muted `· <title>`)
                        if !tiles.isEmpty {
                            VStack(alignment: .leading, spacing: 2) {
                                ForEach(tiles.prefix(3), id: \.id) { tile in
                                    let title = WorkspacePreviewBuilder.displayTitle(for: tile, wm: wm)
                                    Text("· \(title)")
                                        .font(StockAppearance.font(size: 11))
                                        .foregroundStyle(Color(theme.fg).opacity(0.78))
                                        .lineLimit(1)
                                        .truncationMode(.tail)
                                }
                            }
                        }

                        // 6. Clean subtle equal-width bottom action bar (height: 28, spacing: 6)
                        HStack(spacing: 6) {
                            switch target {
                            case .bgSession(let session):
                                actionButton(id: "stop", label: "Stop") {
                                    let isLast = targets.count <= 1
                                    Task {
                                        _ = await wm.cleanAgentSpace(session: session, all: false)
                                        if isLast || !wm.hasAnyAgentActivity {
                                            hover.dismiss(wm: wm)
                                        }
                                    }
                                }
                                .accessibilityIdentifier("agent-bg-clean")

                                if activeSessions.count > 1 {
                                    actionButton(id: "stop-all", label: "Stop All") {
                                        Task {
                                            _ = await wm.cleanAgentSpace(session: nil, all: true)
                                            if !wm.hasAnyAgentActivity {
                                                hover.dismiss(wm: wm)
                                            }
                                        }
                                    }
                                }

                            case .workspace(let ws):
                                actionButton(id: "switch-ws", label: "Switch to WS \(ws + 1)") {
                                    wm.run("ws\(ws + 1)")
                                    hover.dismiss(wm: wm)
                                }
                                .accessibilityIdentifier("agent-bg-switch-ws")

                                actionButton(id: "dismiss-ws", label: "Dismiss") {
                                    wm.clearBackgroundWorkspaceActivity(workspaceIndex: ws)
                                    if !wm.hasAnyAgentActivity {
                                        hover.dismiss(wm: wm)
                                    }
                                }
                                .accessibilityIdentifier("agent-bg-dismiss-ws")
                            }
                        }
                    }
                    .padding(Self.cardPadding)
                    .frame(width: Self.cardWidth, alignment: .leading)
                    .background(Color(theme.bg))
                    .overlay {
                        Rectangle().strokeBorder(Color(theme.accent), lineWidth: 2)
                    }

                    // Invisible zero-gap hover bridge connecting the card to a bottom Waybar
                    if isBottomBar {
                        Color.clear
                            .frame(width: Self.cardWidth, height: Self.hoverBridgeHeight)
                    }
                }
                .contentShape(Rectangle())
                .overlay {
                    AgentBgHoverSensor { hovering in
                        hover.setCardHovered(hovering, wm: wm)
                    }
                }
                .padding(.trailing, 8)
                .padding(isBottomBar ? .bottom : .top, max(0, ShellGeometry.waybarHeight + 5 - Self.hoverBridgeHeight))
                .transition(StockLayerTransition())
                .accessibilityIdentifier("agent-bg-peek-card")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: align)
        .animation(isVisible ? StockMotion.layersIn : StockMotion.layersOut, value: isVisible)
        .task(id: "\(isVisible)-\(String(describing: target))") {
            guard isVisible, let target else { previewImage = nil; return }
            while !Task.isCancelled && wm.agentBgPeekOpen {
                let img: UIImage?
                switch target {
                case .bgSession(let session):
                    img = await ShellSight.compositeAgentImage(wm: wm, session: session, scale: 1.0)
                case .workspace(let ws):
                    img = await ShellSight.compositeImage(wm: wm, index: ws, scale: 1.0)
                }
                if let img {
                    previewImage = img
                }
                try? await Task.sleep(for: .milliseconds(Self.previewIntervalMs))
            }
        }
    }

    private func actionButton(id: String, label: String, action: @escaping () -> Void) -> some View {
        let isHovered = hoveredAction == id
        return Button(action: action) {
            Text(label)
                .font(StockAppearance.font(size: 11))
                .foregroundStyle(Color(theme.fg))
                .frame(maxWidth: .infinity)
                .frame(height: 28)
                .background(Color(theme.fg).opacity(isHovered ? 0.14 : 0.07))
                .overlay(Rectangle().strokeBorder(Color(theme.borderInactive), lineWidth: 1))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverEffectDisabled(true)
        .overlay {
            AgentBgHoverSensor { hovering in
                if hovering {
                    hoveredAction = id
                } else if hoveredAction == id {
                    hoveredAction = nil
                }
            }
        }
    }
}
