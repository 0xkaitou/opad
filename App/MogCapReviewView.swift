import AVFoundation
import SwiftUI
import UIKit

// MARK: - Live Video Player Backing View

private struct MogCapVideoPlayerView: UIViewRepresentable {
    let player: AVPlayer

    final class PlayerContainerView: UIView {
        override static var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    }

    func makeUIView(context: Context) -> PlayerContainerView {
        let view = PlayerContainerView()
        view.backgroundColor = .clear
        view.playerLayer.videoGravity = .resizeAspect
        view.playerLayer.player = player
        return view
    }

    func updateUIView(_ uiView: PlayerContainerView, context: Context) {
        if uiView.playerLayer.player !== player {
            uiView.playerLayer.player = player
        }
    }
}

// MARK: - Touch & Apple Pencil Canvas Gesture Capture

/// Captures finger/trackpad and Apple Pencil touches directly so Pencil can draw immediately even in Pin mode
/// (lifting returns cleanly to Pin), while touch pins in Pin mode, draws in Draw mode, and sweeps in Erase mode.
private struct MogCapInkGestureView: UIViewRepresentable {
    let mode: MogCapMode
    let isErasing: Bool
    let onTapPin: (MogCapPoint) -> Void
    let onBeginStroke: (MogCapPoint, Bool) -> Void
    let onMoveStroke: (MogCapPoint) -> Void
    let onEndStroke: () -> Void
    let onCancelStroke: () -> Void
    let onBeginErase: (MogCapPoint) -> Void
    let onMoveErase: (MogCapPoint) -> Void
    let onEndErase: () -> Void

    final class TouchCanvasView: UIView {
        enum ActiveGesture {
            case none
            case pinTap(startView: CGPoint)
            case draw
            case erase
        }

        var mode: MogCapMode = .pin
        var isErasing: Bool = false
        var onTapPin: ((MogCapPoint) -> Void)?
        var onBeginStroke: ((MogCapPoint, Bool) -> Void)?
        var onMoveStroke: ((MogCapPoint) -> Void)?
        var onEndStroke: (() -> Void)?
        var onCancelStroke: (() -> Void)?
        var onBeginErase: ((MogCapPoint) -> Void)?
        var onMoveErase: ((MogCapPoint) -> Void)?
        var onEndErase: (() -> Void)?

        private var activeTouch: UITouch?
        private var gesture: ActiveGesture = .none

        override init(frame: CGRect) {
            super.init(frame: frame)
            backgroundColor = .clear
            isMultipleTouchEnabled = false
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) not implemented") }

        private func normalized(_ point: CGPoint) -> MogCapPoint {
            let w = max(1, bounds.width)
            let h = max(1, bounds.height)
            return MogCapPoint(x: Double(point.x / w), y: Double(point.y / h))
        }

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
            guard activeTouch == nil, let touch = touches.first else { return }
            activeTouch = touch
            let loc = touch.location(in: self)
            let norm = normalized(loc)
            let isPencil = touch.type == .pencil

            if isErasing {
                gesture = .erase
                onBeginErase?(norm)
            } else if mode == .draw || isPencil {
                gesture = .draw
                onBeginStroke?(norm, isPencil)
            } else {
                gesture = .pinTap(startView: loc)
            }
        }

        override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
            guard let activeTouch, touches.contains(activeTouch) else { return }
            let loc = activeTouch.location(in: self)
            let norm = normalized(loc)

            switch gesture {
            case .draw:
                if let coalesced = event?.coalescedTouches(for: activeTouch), !coalesced.isEmpty {
                    for sample in coalesced {
                        onMoveStroke?(normalized(sample.location(in: self)))
                    }
                } else {
                    onMoveStroke?(norm)
                }
            case .erase:
                onMoveErase?(norm)
            case .pinTap, .none:
                break
            }
        }

        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
            guard let activeTouch, touches.contains(activeTouch) else { return }
            let loc = activeTouch.location(in: self)
            let norm = normalized(loc)
            let current = gesture
            self.activeTouch = nil
            self.gesture = .none

            switch current {
            case .draw:
                onMoveStroke?(norm)
                onEndStroke?()
            case .erase:
                onMoveErase?(norm)
                onEndErase?()
            case .pinTap(let startView):
                if hypot(loc.x - startView.x, loc.y - startView.y) < 8 {
                    onTapPin?(norm)
                }
            case .none:
                break
            }
        }

        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
            guard let activeTouch, touches.contains(activeTouch) else { return }
            let current = gesture
            self.activeTouch = nil
            self.gesture = .none

            switch current {
            case .draw:
                onCancelStroke?()
            case .erase:
                onEndErase?()
            case .pinTap, .none:
                break
            }
        }
    }

    func makeUIView(context: Context) -> TouchCanvasView {
        let view = TouchCanvasView()
        sync(view)
        return view
    }

    func updateUIView(_ uiView: TouchCanvasView, context: Context) {
        sync(uiView)
    }

    private func sync(_ view: TouchCanvasView) {
        view.mode = mode
        view.isErasing = isErasing
        view.onTapPin = onTapPin
        view.onBeginStroke = onBeginStroke
        view.onMoveStroke = onMoveStroke
        view.onEndStroke = onEndStroke
        view.onCancelStroke = onCancelStroke
        view.onBeginErase = onBeginErase
        view.onMoveErase = onMoveErase
        view.onEndErase = onEndErase
    }
}

// MARK: - Astra v3 Native SwiftUI Review & Annotate View

/// Full-screen native AI Note & Annotate surface.
/// Default style is Astra 6.3's Omarchy Theme-Aware UI (`.omarchy`, adapting automatically to all 24 stock themes);
/// switches live to the optional cozy pixel `.mognet` stationery look when `wm.mogCap.style == .mognet`.
struct MogCapReviewView: View {
    @ObservedObject var wm: WindowManager
    @ObservedObject private var mogCap: MogCapController
    let presentation: MogCapReviewPresentation
    let theme: Theme

    @State private var session: MogCapReviewSession
    @State private var player: AVPlayer?
    @State private var timeObserver: Any?
    @State private var endObserver: NSObjectProtocol?
    @State private var isExporting = false
    @State private var exportReceipt: MogCapExportReceipt?
    @State private var exportPreviewImage: UIImage?
    @State private var draggingPinID: UUID?
    @State private var dragStartPosition: MogCapPoint?
    @FocusState private var commentFieldFocused: Bool

    private let inkColor = Color(red: 0x1e / 255.0, green: 0x22 / 255.0, blue: 0x30 / 255.0)

    init(wm: WindowManager, presentation: MogCapReviewPresentation, theme: Theme) {
        self.wm = wm
        self._mogCap = ObservedObject(wrappedValue: wm.mogCap)
        self.presentation = presentation
        self.theme = theme
        _session = State(
            initialValue: MogCapReviewSession(
                mediaWidth: presentation.mediaWidth,
                mediaHeight: presentation.mediaHeight,
                isVideo: presentation.media.kind == .video,
                durationSec: presentation.durationSec
            )
        )
    }

    private var palette: MogCapResolvedThemePalette {
        theme.mogCapPalette(style: mogCap.style, mogNetPalette: mogCap.mogNetPalette)
    }

    private func font(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        StockAppearance.font(size: size, weight: weight)
    }

    var body: some View {
        let p = palette
        ZStack {
            p.bg.swiftUIColor.opacity(p.isMogNet ? 0.94 : 0.96).ignoresSafeArea()

            VStack(spacing: 12) {
                if let receipt = exportReceipt {
                    exportConfirmationBody(receipt, p)
                } else {
                    editorBody(p)
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 14)
        }
        .onAppear {
            mogCap.isEditingReviewComment = false
            mogCap.isReviewShowingExportSheet = false
            setupVideoIfNeeded()
        }
        .onDisappear {
            mogCap.isEditingReviewComment = false
            mogCap.isReviewShowingExportSheet = false
            teardownVideo()
        }
        .onChange(of: exportReceipt != nil) { _, showing in
            mogCap.isReviewShowingExportSheet = showing
        }
        .onChange(of: session.editingPinID) { _, newValue in
            mogCap.isEditingReviewComment = newValue != nil
        }
        .onChange(of: commentFieldFocused) { _, focused in
            mogCap.isEditingReviewComment = focused || session.editingPinID != nil
        }
        .onChange(of: mogCap.reviewKeyEvent?.0) { _, _ in
            guard let key = mogCap.reviewKeyEvent?.1 else { return }
            handleReviewKey(key)
        }
        .accessibilityElement(children: .contain)
        .accessibilityValue("\(mogCap.style.rawValue)-\(mogCap.mogNetPalette.rawValue)")
        .accessibilityIdentifier("mogcap-review-overlay")
    }

    // MARK: Integrated Stage Header Bar (Astra 6.3 `.frame > .bar`)

    private func stageHeaderBar(_ p: MogCapResolvedThemePalette) -> some View {
        HStack(spacing: 10) {
            Text(session.isVideo ? "Recording" : "Screenshot")
                .font(font(12, .bold))
                .foregroundStyle(p.bfg.swiftUIColor)

            Text(presentation.media.name)
                .font(font(11))
                .foregroundStyle(p.soft.swiftUIColor)
                .lineLimit(1)
                .truncationMode(.middle)

            Text("\(session.mediaWidth)×\(session.mediaHeight)")
                .font(font(10))
                .foregroundStyle(p.soft.swiftUIColor)

            Spacer(minLength: 8)

            if exportReceipt == nil && !session.pins.isEmpty {
                Text("\(session.pins.count) \(session.pins.count == 1 ? "pin" : "pins")")
                    .font(font(11, .semibold))
                    .foregroundStyle(p.hi.swiftUIColor)
            }
            if exportReceipt == nil && !session.strokes.isEmpty {
                Text("\(session.strokes.count) \(session.strokes.count == 1 ? "sketch" : "sketches")")
                    .font(font(11))
                    .foregroundStyle(p.soft.swiftUIColor)
            }

            Button {
                teardownVideo()
                wm.mogCap.closeReview()
            } label: {
                HStack(spacing: 5) {
                    NerdIcon(BarGlyph.close, size: 11)
                    Text("Esc")
                        .font(font(11, .semibold))
                }
                .foregroundStyle(p.bfg.swiftUIColor)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(p.normal.swiftUIColor)
                .overlay { Rectangle().strokeBorder(p.edge.swiftUIColor, lineWidth: 1) }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .hoverEffectDisabled(true)
            .accessibilityLabel("Close review")
            .accessibilityIdentifier("mogcap-review-close")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(p.isMogNet ? p.normal.swiftUIColor : p.bg.swiftUIColor)
        .overlay(alignment: .bottom) { p.line.swiftUIColor.frame(height: 1) }
    }

    // MARK: Main Editor Body (Unified Docked Footer matching Omarchy 18441c8)

    private func editorBody(_ p: MogCapResolvedThemePalette) -> some View {
        VStack(spacing: 0) {
            stageHeaderBar(p)

            stageFrame(p)
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            if session.isVideo {
                videoTransportRow(p)
            }

            // Docked footer divider (`2pt` rule in MogNet, `1pt` hairline in Omarchy)
            p.line.swiftUIColor
                .frame(height: p.isMogNet ? 2 : 1)
                .padding(.horizontal, p.isMogNet ? 8 : 0)

            // Docked footer: mode pill + fixed-height Draw sub-tray + pin chips
            VStack(spacing: 7) {
                floatingModePill(p)
                subTrayBand(p)
                if !session.numberedPins.isEmpty {
                    pinChipsStrip(p)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity)
            .background(p.bg.swiftUIColor)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("mogcap-docked-footer")
        }
        .mogCapFramedBox(p)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: Interactive Review Stage

    private func stageFrame(_ p: MogCapResolvedThemePalette) -> some View {
        GeometryReader { outer in
            let aspect = CGFloat(max(1, session.mediaWidth)) / CGFloat(max(1, session.mediaHeight))
            let fitted = fittedSize(in: outer.size, aspect: aspect)

            ZStack {
                ZStack(alignment: .topLeading) {
                    // Underlying media (video player or screenshot image)
                    if session.isVideo, let player {
                        MogCapVideoPlayerView(player: player)
                            .frame(width: fitted.width, height: fitted.height)
                    } else if let image = presentation.initialImage {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFit()
                            .frame(width: fitted.width, height: fitted.height)
                    } else {
                        p.normal.swiftUIColor
                            .frame(width: fitted.width, height: fitted.height)
                    }

                    // Crisp 120Hz SwiftUI Canvas for committed strokes + live stroke
                    Canvas { context, size in
                        let scaleK = max(0.5, size.width / 1280.0)
                        for stroke in session.visibleStrokes {
                            let alpha = session.opacity(for: stroke)
                            guard alpha > 0.001 else { continue }
                            drawStroke(stroke, in: &context, size: size, scaleK: scaleK, opacity: alpha)
                        }
                        if session.liveStrokePoints.count > 1 {
                            let live = MogCapStroke(
                                points: session.liveStrokePoints,
                                shape: .freehand,
                                boundingBox: MogCapNormRect(minX: 0, minY: 0, maxX: 1, maxY: 1),
                                colorIndex: session.liveStrokeColorIndex,
                                timestampSec: session.liveStrokeTimestampSec
                            )
                            drawStroke(live, in: &context, size: size, scaleK: scaleK, opacity: 1.0)
                        }
                    }
                    .frame(width: fitted.width, height: fitted.height)
                    .allowsHitTesting(false)

                    // Touch & Apple Pencil gesture capture surface
                    MogCapInkGestureView(
                        mode: session.mode,
                        isErasing: session.isErasing,
                        onTapPin: { point in
                            pausePlayerIfNeeded()
                            _ = session.beginNewPin(at: point)
                            commentFieldFocused = true
                        },
                        onBeginStroke: { point, _ in
                            pausePlayerIfNeeded()
                            session.beginStroke(at: point)
                        },
                        onMoveStroke: { point in
                            session.appendStrokePoint(point)
                        },
                        onEndStroke: {
                            _ = session.endStroke()
                        },
                        onCancelStroke: {
                            session.cancelStroke()
                        },
                        onBeginErase: { point in
                            pausePlayerIfNeeded()
                            _ = session.beginEraseSweep(at: point)
                        },
                        onMoveErase: { point in
                            _ = session.continueEraseSweep(to: point)
                        },
                        onEndErase: {
                            session.endEraseSweep()
                        }
                    )
                    .frame(width: fitted.width, height: fitted.height)

                    // Numbered Figma-style pins (interactive in Pin mode; pass-through in Draw/Erase mode)
                    ForEach(session.visiblePins) { item in
                        pinBadge(item, stageSize: fitted)
                    }
                    .allowsHitTesting(session.mode == .pin)

                    // Tightly packed comment popover beside active pin
                    if let activeID = session.editingPinID,
                       let activePin = session.pin(withID: activeID) {
                        commentPopover(
                            pin: activePin,
                            number: session.number(for: activeID) ?? 1,
                            isNew: session.editingPinIsNew,
                            stageSize: fitted,
                            palette: p
                        )
                    }
                }
                .frame(width: fitted.width, height: fitted.height)
                .background(p.bg.swiftUIColor)
                .clipped()
            }
            .frame(width: outer.size.width, height: outer.size.height)
        }
    }

    private func fittedSize(in container: CGSize, aspect: CGFloat) -> CGSize {
        let safeW = max(1, container.width)
        let safeH = max(1, container.height)
        if safeW / safeH > aspect {
            return CGSize(width: max(1, (safeH * aspect).rounded()), height: safeH)
        } else {
            return CGSize(width: safeW, height: max(1, (safeW / aspect).rounded()))
        }
    }

    // MARK: Canvas Stroke Painting

    private func drawStroke(
        _ stroke: MogCapStroke,
        in context: inout GraphicsContext,
        size: CGSize,
        scaleK: CGFloat,
        opacity: Double
    ) {
        var path = Path()
        let w = size.width
        let h = size.height

        switch stroke.shape {
        case .circle(let cx, let cy, let rx, let ry):
            let rect = CGRect(
                x: CGFloat(cx - rx) * w,
                y: CGFloat(cy - ry) * h,
                width: max(2, CGFloat(rx * 2) * w),
                height: max(2, CGFloat(ry * 2) * h)
            )
            path.addEllipse(in: rect)

        case .arrow(let from, let to):
            let a = CGPoint(x: CGFloat(from.x) * w, y: CGFloat(from.y) * h)
            let b = CGPoint(x: CGFloat(to.x) * w, y: CGFloat(to.y) * h)
            let angle = atan2(b.y - a.y, b.x - a.x)
            let wing = 24.0 * scaleK
            path.move(to: a)
            path.addLine(to: b)
            path.move(to: CGPoint(x: b.x - wing * cos(angle - 0.5), y: b.y - wing * sin(angle - 0.5)))
            path.addLine(to: b)
            path.addLine(to: CGPoint(x: b.x - wing * cos(angle + 0.5), y: b.y - wing * sin(angle + 0.5)))

        case .freehand:
            let pts = stroke.points.map { CGPoint(x: CGFloat($0.x) * w, y: CGFloat($0.y) * h) }
            guard let first = pts.first else { return }
            path.move(to: first)
            if pts.count == 2 {
                path.addLine(to: pts[1])
            } else if pts.count > 2 {
                for i in 1..<(pts.count - 1) {
                    let mid = CGPoint(x: (pts[i].x + pts[i + 1].x) * 0.5, y: (pts[i].y + pts[i + 1].y) * 0.5)
                    path.addQuadCurve(to: mid, control: pts[i])
                }
                if let last = pts.last {
                    path.addLine(to: last)
                }
            }
        }

        let swatch = stroke.swatch
        let haloStyle = StrokeStyle(lineWidth: 9.0 * scaleK, lineCap: .round, lineJoin: .round)
        let inkStyle = StrokeStyle(lineWidth: 5.0 * scaleK, lineCap: .round, lineJoin: .round)
        context.opacity = opacity
        context.stroke(path, with: .color(swatch.haloSwiftUIColor), style: haloStyle)
        context.stroke(path, with: .color(swatch.swiftUIColor), style: inkStyle)
        context.opacity = 1.0
    }

    // MARK: Numbered Pin Badge (Tap to Edit, Drag to Reposition)

    private func pinBadge(_ item: MogCapNumberedPin, stageSize: CGSize) -> some View {
        let swatch = item.pin.swatch
        let side: CGFloat = 30
        let rawX = CGFloat(item.pin.position.x) * stageSize.width
        let rawY = CGFloat(item.pin.position.y) * stageSize.height
        let clampedLeft = max(4, min(stageSize.width - side - 4, rawX - 3))
        let clampedTop = max(4, min(stageSize.height - side - 4, rawY - side))

        return ZStack(alignment: .bottomLeading) {
            Text("\(item.number)")
                .font(font(14, .bold))
                .foregroundStyle(swatch.pinForegroundSwiftUIColor)
                .frame(width: side, height: side)
                .background(swatch.swiftUIColor)
                .overlay { Rectangle().strokeBorder(inkColor, lineWidth: 2) }
                .padding(2)
                .background(Color.white)

            // Crisp bottom-left pin nub (matches Astra v3 `.pin:after`)
            Rectangle()
                .fill(inkColor)
                .frame(width: 6, height: 4)
                .offset(x: 2, y: 3)
        }
        .position(x: clampedLeft + (side + 4) / 2, y: clampedTop + (side + 4) / 2)
        .onTapGesture {
            pausePlayerIfNeeded()
            session.beginEditPin(id: item.id)
            commentFieldFocused = (session.editingPinID == item.id)
        }
        .simultaneousGesture(
            DragGesture(minimumDistance: 5)
                .onChanged { value in
                    if draggingPinID != item.id {
                        pausePlayerIfNeeded()
                        draggingPinID = item.id
                        dragStartPosition = item.pin.position
                        session.beginDragPin(id: item.id)
                    }
                    if let start = dragStartPosition {
                        let nx = start.x + Double(value.translation.width / max(1, stageSize.width))
                        let ny = start.y + Double(value.translation.height / max(1, stageSize.height))
                        session.dragPin(id: item.id, to: MogCapPoint(x: nx, y: ny))
                    }
                }
                .onEnded { _ in
                    if draggingPinID == item.id {
                        session.endDragPin(id: item.id)
                        draggingPinID = nil
                        dragStartPosition = nil
                    }
                }
        )
        .accessibilityLabel("Pin \(item.number)\(item.pin.text.isEmpty ? "" : ": \(item.pin.text)")")
        .accessibilityIdentifier("mogcap-pin-\(item.number)")
    }

    // MARK: Tightly Packed Comment Popover (6pt Button Gap)

    private func commentPopover(
        pin: MogCapPin,
        number: Int,
        isNew: Bool,
        stageSize: CGSize,
        palette p: MogCapResolvedThemePalette
    ) -> some View {
        let popW = min(264, max(180, stageSize.width - 16))
        let popH: CGFloat = 88
        let px = CGFloat(pin.position.x) * stageSize.width
        let py = CGFloat(pin.position.y) * stageSize.height
        var left = px + 38
        if left + popW > stageSize.width - 8 {
            left = px - popW - 10
        }
        left = max(8, min(stageSize.width - popW - 8, left))
        let top = max(8, min(max(8, stageSize.height - popH - 8), py - 40))

        return VStack(alignment: .leading, spacing: 6) {
            TextField(
                "Add a comment…",
                text: Binding(
                    get: { session.editingDraftText },
                    set: { session.updateDraftText($0) }
                )
            )
            .font(font(12))
            .foregroundStyle(p.bfg.swiftUIColor)
            .padding(.horizontal, 7)
            .padding(.vertical, 6)
            .background(p.isMogNet ? Color.white : p.normal.swiftUIColor)
            .overlay {
                Rectangle().strokeBorder(p.isMogNet ? p.hi.swiftUIColor : p.edge.swiftUIColor, lineWidth: p.isMogNet ? 2 : 1)
            }
            .focused($commentFieldFocused)
            .hardwareKeyboardQuiet()
            .submitLabel(.done)
            .onSubmit {
                session.saveEditingPin()
                commentFieldFocused = false
            }
            .accessibilityLabel("Comment for pin \(number)")
            .accessibilityIdentifier("mogcap-pin-comment-input")

            // Tightly packed popover buttons (exact 6pt gap per Astra 6.3 / v3)
            HStack(spacing: 6) {
                Spacer(minLength: 0)
                if !isNew {
                    Button {
                        session.deletePin(id: pin.id)
                        commentFieldFocused = false
                    } label: {
                        Text("Delete")
                            .font(font(11, .semibold))
                            .foregroundStyle(p.warn.swiftUIColor)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(p.isMogNet ? p.normal.swiftUIColor : p.bg.swiftUIColor)
                            .overlay { Rectangle().strokeBorder(p.edge.swiftUIColor, lineWidth: 1) }
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .hoverEffectDisabled(true)
                    .accessibilityIdentifier("mogcap-pin-delete")
                }

                Button {
                    session.cancelEditingPin()
                    commentFieldFocused = false
                } label: {
                    Text("Cancel")
                        .font(font(11, .semibold))
                        .foregroundStyle(p.fg.swiftUIColor)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(p.isMogNet ? p.normal.swiftUIColor : p.bg.swiftUIColor)
                        .overlay { Rectangle().strokeBorder(p.edge.swiftUIColor, lineWidth: 1) }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .hoverEffectDisabled(true)
                .accessibilityIdentifier("mogcap-pin-cancel")

                Button {
                    session.saveEditingPin()
                    commentFieldFocused = false
                } label: {
                    Text("Save ↵")
                        .font(font(11, .bold))
                        .foregroundStyle(p.isMogNet ? p.hi.swiftUIColor : p.hi.swiftUIColor)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(p.isMogNet ? p.normal.swiftUIColor : p.bg.swiftUIColor)
                        .overlay { Rectangle().strokeBorder(p.edge.swiftUIColor, lineWidth: 1) }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .hoverEffectDisabled(true)
                .accessibilityIdentifier("mogcap-pin-save")
            }
        }
        .padding(6)
        .frame(width: popW)
        .mogCapFramedBox(p)
        .position(x: left + popW / 2, y: top + popH / 2)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("mogcap-pin-popover")
    }

    // MARK: Video Transport & Scrubber (Single Centered Horizontal Row)

    private func videoTransportRow(_ p: MogCapResolvedThemePalette) -> some View {
        HStack(alignment: .center, spacing: 18) {
            Button {
                toggleVideoPlayback()
            } label: {
                NerdIcon(session.isPlaying ? BarGlyph.pause : BarGlyph.play, size: 15)
                    .foregroundStyle(p.onPrimary.swiftUIColor)
                    .frame(width: 44, height: 38)
                    .background(p.hi.swiftUIColor)
                    .overlay { Rectangle().strokeBorder(p.isMogNet ? inkColor : p.hi.swiftUIColor, lineWidth: 1) }
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .hoverEffectDisabled(true)
            .accessibilityLabel(session.isPlaying ? "Pause" : "Play")
            .accessibilityIdentifier("mogcap-video-playpause")

            GeometryReader { geo in
                videoScrubberTrack(width: max(1, geo.size.width), palette: p)
            }
            .frame(height: 62)
            .accessibilityIdentifier("mogcap-video-scrubber")

            Text("\(MogCapReviewSession.formatTimestamp(session.currentTimeSec)) / \(MogCapReviewSession.formatDurationShort(session.durationSec))")
                .font(font(12, .semibold))
                .foregroundStyle(p.bfg.swiftUIColor)
                .monospacedDigit()
                .fixedSize()
                .frame(height: 36)
                .accessibilityIdentifier("mogcap-video-time")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(p.bg.swiftUIColor)
        .overlay(alignment: .top) { p.line.swiftUIColor.frame(height: 1) }
    }

    private func videoScrubberTrack(width: CGFloat, palette p: MogCapResolvedThemePalette) -> some View {
        let progress = session.durationSec > 0 ? CGFloat(session.currentTimeSec / session.durationSec) : 0
        let fillWidth = max(0, width * progress)
        let headX = max(4, min(width - 4, width * progress))
        let railHeight: CGFloat = p.isMogNet ? 10 : 6
        let headW: CGFloat = p.isMogNet ? 8 : 5
        let headH: CGFloat = p.isMogNet ? 22 : 20

        return ZStack(alignment: .leading) {
            Rectangle()
                .fill(p.isMogNet ? p.normal.swiftUIColor : p.edge.swiftUIColor)
                .frame(width: width, height: railHeight)
                .overlay {
                    if p.isMogNet {
                        Rectangle().strokeBorder(inkColor, lineWidth: 1.5)
                    }
                }
                .position(x: width / 2, y: 31)

            Rectangle()
                .fill(p.hi.swiftUIColor)
                .frame(width: fillWidth, height: railHeight)
                .position(x: fillWidth / 2, y: 31)

            ForEach(session.timelineStrokeRanges) { range in
                videoStrokeRangeBar(range, width: width, isMogNet: p.isMogNet)
            }

            ForEach(session.timelineTicks) { tick in
                videoTimelineTickButton(tick, width: width)
            }

            Rectangle()
                .fill(p.playhead.swiftUIColor)
                .frame(width: headW, height: headH)
                .overlay {
                    if p.isMogNet {
                        Rectangle().strokeBorder(inkColor, lineWidth: 1.5)
                    }
                }
                .position(x: headX, y: 31)
        }
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { value in
                    let frac = Double(max(0, min(1, value.location.x / width)))
                    seekVideo(to: frac * session.durationSec)
                }
        )
    }

    private func videoStrokeRangeBar(_ range: MogCapTimelineStrokeRange, width: CGFloat, isMogNet: Bool) -> some View {
        let swatch = MogCapColorSwatch.clamped(range.colorIndex)
        let rx = CGFloat(range.startFraction) * width
        let rw = max(5, CGFloat(range.widthFraction) * width)
        return Rectangle()
            .fill(swatch.swiftUIColor)
            .frame(width: rw, height: 6)
            .overlay {
                if isMogNet {
                    Rectangle().strokeBorder(inkColor, lineWidth: 1)
                }
            }
            .position(x: min(width - rw / 2, rx + rw / 2), y: 42)
    }

    private func videoTimelineTickButton(_ tick: MogCapTimelineTick, width: CGFloat) -> some View {
        let swatch = MogCapColorSwatch.clamped(tick.colorIndex)
        let tx = max(12, min(width - 12, CGFloat(tick.fraction) * width))
        return Button {
            seekVideo(to: tick.timestampSec)
        } label: {
            Text(tick.label)
                .font(font(10, .bold))
                .foregroundStyle(swatch.pinForegroundSwiftUIColor)
                .padding(.horizontal, 4)
                .frame(minWidth: 22, minHeight: 22, maxHeight: 22)
                .background(swatch.swiftUIColor)
                .overlay { Rectangle().strokeBorder(inkColor, lineWidth: 1) }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverEffectDisabled(true)
        .position(x: tx, y: 12)
        .accessibilityLabel("Jump to pin \(tick.label)")
    }

    // MARK: Pure 2-Mode Floating Pill (`.barbox`): [ Pin ] · [ Draw ] · [ Undo ] · [ Done ↵ ]

    private func floatingModePill(_ p: MogCapResolvedThemePalette) -> some View {
        HStack(spacing: 6) {
            modePillButton(
                id: "mogcap-mode-pin",
                glyph: BarGlyph.pin,
                label: "Pin",
                active: session.mode == .pin,
                palette: p
            ) {
                session.setMode(.pin)
            }

            modePillButton(
                id: "mogcap-mode-draw",
                glyph: BarGlyph.draw,
                label: "Draw",
                active: session.mode == .draw,
                palette: p
            ) {
                session.setMode(.draw)
            }

            Button {
                _ = session.undo()
            } label: {
                HStack(spacing: 6) {
                    NerdIcon(BarGlyph.undo, size: 13)
                    Text("Undo")
                        .font(font(12, .semibold))
                }
                .foregroundStyle(session.canUndo ? p.bfg.swiftUIColor : p.soft.swiftUIColor.opacity(0.5))
                .padding(.horizontal, 12)
                .frame(minHeight: 42)
                .background(p.bg.swiftUIColor)
                .overlay { Rectangle().strokeBorder(p.edge.swiftUIColor, lineWidth: 1) }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .hoverEffectDisabled(true)
            .disabled(!session.canUndo)
            .accessibilityIdentifier("mogcap-act-undo")

            Button {
                runDoneExport()
            } label: {
                HStack(spacing: 6) {
                    NerdIcon(BarGlyph.check, size: 13)
                    Text(isExporting ? "Saving…" : "Done ↵")
                        .font(font(12, .bold))
                }
                .foregroundStyle(p.onPrimary.swiftUIColor)
                .padding(.horizontal, 12)
                .frame(minHeight: 42)
                .background(p.hi.swiftUIColor)
                .overlay { Rectangle().strokeBorder(p.isMogNet ? inkColor : p.hi.swiftUIColor, lineWidth: 1) }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .hoverEffectDisabled(true)
            .disabled(isExporting)
            .accessibilityIdentifier("mogcap-act-done")
        }
        .padding(4)
        .mogCapFramedBox(p)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("mogcap-mode-pill")
    }

    private func modePillButton(
        id: String,
        glyph: String,
        label: String,
        active: Bool,
        palette p: MogCapResolvedThemePalette,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                NerdIcon(glyph, size: 13)
                Text(label)
                    .font(font(12, active ? .bold : .semibold))
            }
            .foregroundStyle(active ? p.strong.swiftUIColor : p.bfg.swiftUIColor)
            .padding(.horizontal, 12)
            .frame(minHeight: 42)
            .background(active ? p.sel.swiftUIColor : p.bg.swiftUIColor)
            .overlay {
                Rectangle().strokeBorder(
                    active ? p.accent.swiftUIColor : p.edge.swiftUIColor,
                    lineWidth: active ? 1.5 : 1
                )
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverEffectDisabled(true)
        .accessibilityAddTraits(active ? .isSelected : [])
        .accessibilityIdentifier(id)
    }

    // MARK: Fixed-Height Draw Sub-Tray Band (0 Top-Bar Shift!)

    private func subTrayBand(_ p: MogCapResolvedThemePalette) -> some View {
        ZStack {
            if session.isDrawTrayVisible {
                HStack(spacing: 7) {
                    HStack(spacing: 1) {
                        ForEach(MogCapColorSwatch.spectrum) { swatch in
                            let selected = !session.isErasing && session.selectedColorIndex == swatch.index
                            Button {
                                session.selectColor(swatch.index)
                            } label: {
                                ZStack {
                                    Rectangle()
                                        .fill(swatch.swiftUIColor)
                                        .frame(width: 20, height: 20)
                                        .overlay {
                                            Rectangle().strokeBorder(
                                                p.isMogNet ? inkColor : p.fg.swiftUIColor,
                                                lineWidth: p.isMogNet ? 2 : 1
                                            )
                                        }
                                }
                                .frame(width: 32, height: 36)
                                .overlay {
                                    if selected {
                                        Rectangle()
                                            .strokeBorder(p.isMogNet ? inkColor : p.bfg.swiftUIColor, lineWidth: 2)
                                            .padding(3)
                                    }
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .hoverEffectDisabled(true)
                            .accessibilityLabel(swatch.name)
                            .accessibilityAddTraits(selected ? .isSelected : [])
                            .accessibilityIdentifier("mogcap-color-\(swatch.name)")
                        }
                    }

                    Button {
                        if session.isErasing {
                            session.selectColor(session.selectedColorIndex)
                        } else {
                            session.selectEraser()
                        }
                    } label: {
                        Image(systemName: session.isErasing ? "eraser.fill" : "eraser")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(session.isErasing ? p.strong.swiftUIColor : p.bfg.swiftUIColor)
                            .frame(width: 36, height: 36)
                            .background(session.isErasing ? p.sel.swiftUIColor : p.bg.swiftUIColor)
                            .overlay {
                                Rectangle().strokeBorder(
                                    session.isErasing ? p.accent.swiftUIColor : p.edge.swiftUIColor,
                                    lineWidth: session.isErasing ? 1.5 : 1
                                )
                            }
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .hoverEffectDisabled(true)
                    .help("Erase")
                    .accessibilityLabel("Erase")
                    .accessibilityAddTraits(session.isErasing ? .isSelected : [])
                    .accessibilityIdentifier("mogcap-tool-erase")
                }
                .padding(.horizontal, 5)
                .padding(.vertical, 5)
                .mogCapFramedBox(p)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("mogcap-draw-tray")
            } else {
                Text(session.statusMessage)
                    .font(font(11))
                    .foregroundStyle(p.soft.swiftUIColor)
                    .lineLimit(1)
                    .accessibilityIdentifier("mogcap-review-status")
            }
        }
        // Locked height guarantees 0 pt vertical shift when switching between Pin and Draw!
        .frame(height: 50)
    }

    // MARK: Pin Summary Chips Strip (`.rows`)

    private func pinChipsStrip(_ p: MogCapResolvedThemePalette) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(session.numberedPins) { item in
                    let swatch = item.pin.swatch
                    Button {
                        if session.isVideo, let t0 = item.pin.timestampSec {
                            seekVideo(to: t0)
                        }
                        session.setMode(.pin)
                        session.beginEditPin(id: item.id)
                        commentFieldFocused = true
                    } label: {
                        HStack(spacing: 8) {
                            Text("\(item.number)")
                                .font(font(11, .bold))
                                .foregroundStyle(swatch.pinForegroundSwiftUIColor)
                                .frame(width: 22, height: 22)
                                .background(swatch.swiftUIColor)
                                .overlay { Rectangle().strokeBorder(inkColor, lineWidth: 1) }

                            if session.isVideo, let t0 = item.pin.timestampSec {
                                Text(MogCapReviewSession.formatTimestamp(t0))
                                    .font(font(10, .semibold))
                                    .foregroundStyle(p.hi.swiftUIColor)
                                    .monospacedDigit()
                            }

                            Text(item.pin.text.isEmpty ? "no note" : item.pin.text)
                                .font(font(11))
                                .foregroundStyle(item.pin.text.isEmpty ? p.soft.swiftUIColor : p.fg.swiftUIColor)
                                .lineLimit(1)
                                .frame(maxWidth: 220, alignment: .leading)
                        }
                        .padding(.horizontal, 6)
                        .padding(.vertical, 4)
                        .background(p.bg.swiftUIColor)
                        .overlay { Rectangle().strokeBorder(p.isMogNet ? inkColor : p.line.swiftUIColor, lineWidth: 1) }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .hoverEffectDisabled(true)
                }
            }
            .padding(.horizontal, 2)
        }
        .frame(height: 34)
        .scrollClipDisabled(false)
        .clipped()
    }

    // MARK: Done Export Confirmation Body

    private func exportConfirmationBody(_ receipt: MogCapExportReceipt, _ p: MogCapResolvedThemePalette) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                NerdIcon(BarGlyph.checkCircle, size: 16)
                    .foregroundStyle(p.good.swiftUIColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text(session.isVideo ? "Self-contained storyboard PNG saved · Copied to clipboard" : "Self-contained AI Note PNG saved · Copied to clipboard")
                        .font(font(12, .bold))
                        .foregroundStyle(p.bfg.swiftUIColor)
                    Text("\(receipt.annotatedImageURL.lastPathComponent) · iTXt \(MogCapPNGMetadata.keyword) embedded")
                        .font(font(10))
                        .foregroundStyle(p.soft.swiftUIColor)
                }
                Spacer(minLength: 8)
                Button {
                    exportReceipt = nil
                } label: {
                    Text("Edit")
                        .font(font(11, .semibold))
                        .foregroundStyle(p.bfg.swiftUIColor)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(p.normal.swiftUIColor)
                        .overlay { Rectangle().strokeBorder(p.edge.swiftUIColor, lineWidth: 1) }
                }
                .buttonStyle(.plain)
                .hoverEffectDisabled(true)

                Button {
                    AppPasteboard.board.string = receipt.embeddedJSON
                    wm.notifications.post(title: "Copied ai_note JSON", kind: .confirmation)
                } label: {
                    HStack(spacing: 5) {
                        NerdIcon(BarGlyph.copy, size: 11)
                        Text("Copy JSON")
                            .font(font(11, .semibold))
                    }
                    .foregroundStyle(p.bfg.swiftUIColor)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(p.normal.swiftUIColor)
                    .overlay { Rectangle().strokeBorder(p.edge.swiftUIColor, lineWidth: 1) }
                }
                .buttonStyle(.plain)
                .hoverEffectDisabled(true)

                Button {
                    let dir = receipt.annotatedImageURL.deletingLastPathComponent().path
                    teardownVideo()
                    wm.mogCap.closeReview()
                    _ = wm.open(.files, dir, overflow: true)
                } label: {
                    HStack(spacing: 5) {
                        NerdIcon(BarGlyph.folderOutline, size: 11)
                        Text("Open in Folio")
                            .font(font(11, .semibold))
                    }
                    .foregroundStyle(p.bfg.swiftUIColor)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(p.normal.swiftUIColor)
                    .overlay { Rectangle().strokeBorder(p.edge.swiftUIColor, lineWidth: 1) }
                }
                .buttonStyle(.plain)
                .hoverEffectDisabled(true)

                Button {
                    teardownVideo()
                    wm.mogCap.closeReview()
                } label: {
                    Text("Done")
                        .font(font(11, .bold))
                        .foregroundStyle(p.onPrimary.swiftUIColor)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(p.hi.swiftUIColor)
                }
                .buttonStyle(.plain)
                .hoverEffectDisabled(true)
            }
            .padding(10)
            .mogCapFramedBox(p)

            HStack(alignment: .top, spacing: 12) {
                if let preview = exportPreviewImage {
                    Image(uiImage: preview)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(p.bg.swiftUIColor)
                        .overlay { Rectangle().strokeBorder(p.line.swiftUIColor, lineWidth: 1) }
                }

                ScrollView {
                    Text(receipt.markdown)
                        .font(font(11))
                        .foregroundStyle(p.fg.swiftUIColor)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                }
                .frame(width: 340)
                .background(p.bg.swiftUIColor)
                .scrollClipDisabled(false)
                .clipped()
                .overlay { Rectangle().strokeBorder(p.line.swiftUIColor, lineWidth: 1) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("mogcap-export-receipt")
    }

    // MARK: Actions & Video Player Lifecycle

    private func setupVideoIfNeeded() {
        guard session.isVideo, let url = presentation.videoURL else { return }
        let avPlayer = AVPlayer(url: url)
        avPlayer.actionAtItemEnd = .pause
        let interval = CMTime(seconds: 0.02, preferredTimescale: 600)
        let obs = avPlayer.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak avPlayer] time in
            guard let avPlayer, avPlayer.rate > 0 else { return }
            let sec = CMTimeGetSeconds(time)
            if sec.isFinite {
                MainActor.assumeIsolated {
                    if session.isPlaying {
                        let clamped = max(0, min(session.durationSec, sec))
                        let delta = clamped - session.currentTimeSec
                        if delta > 0 {
                            session.advancePlayback(by: delta)
                        }
                    }
                }
            }
        }
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: avPlayer.currentItem,
            queue: .main
        ) { _ in
            MainActor.assumeIsolated {
                session.pause()
                session.seek(to: session.durationSec)
            }
        }
        self.player = avPlayer
        self.timeObserver = obs
    }

    private func teardownVideo() {
        if let obs = timeObserver, let player {
            player.removeTimeObserver(obs)
        }
        timeObserver = nil
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
        }
        endObserver = nil
        player?.pause()
        player = nil
    }

    private func toggleVideoPlayback() {
        guard session.isVideo else { return }
        if session.isPlaying {
            pausePlayerIfNeeded()
        } else {
            if session.currentTimeSec >= session.durationSec - 0.01 {
                seekVideo(to: 0)
            }
            session.play()
            player?.play()
        }
    }

    private func pausePlayerIfNeeded() {
        guard session.isVideo else { return }
        if session.isPlaying {
            session.pause()
        }
        player?.pause()
    }

    private func seekVideo(to seconds: Double) {
        guard session.isVideo else { return }
        player?.pause()
        session.seek(to: seconds)
        let target = CMTime(seconds: session.currentTimeSec, preferredTimescale: 600)
        player?.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
    }

    private func handleReviewKey(_ key: MogCapReviewKey) {
        if exportReceipt != nil {
            if key == .escape {
                exportReceipt = nil
            }
            return
        }
        let effect = session.applyKey(key)
        switch effect {
        case .handled, .ignored:
            break
        case .triggerPlayPause:
            toggleVideoPlayback()
        case .triggerSeek(let targetSec):
            seekVideo(to: targetSec)
        case .triggerDone:
            runDoneExport()
        case .triggerEscape:
            if session.editingPinID != nil {
                session.cancelEditingPin()
                commentFieldFocused = false
            } else {
                teardownVideo()
                wm.mogCap.closeReview()
            }
        }
    }

    private func runDoneExport() {
        guard !isExporting else { return }
        pausePlayerIfNeeded()
        session.prepareForExport()
        commentFieldFocused = false
        isExporting = true
        let snapshot = session
        let media = presentation.media
        let baseImg = presentation.initialImage
        let docs = wm.documents
        let activeTheme = theme
        let activeStyle = mogCap.style
        let activeMogNetPalette = mogCap.mogNetPalette

        Task { @MainActor in
            do {
                let receipt = try await MogCapExporter.export(
                    media: media,
                    baseImage: baseImg,
                    session: snapshot,
                    documents: docs,
                    theme: activeTheme,
                    style: activeStyle,
                    mogNetPalette: activeMogNetPalette,
                    copyToClipboard: true
                )
                wm.mogCap.lastExport = receipt
                exportReceipt = receipt
                exportPreviewImage = UIImage(data: receipt.annotatedPNG)
                wm.notifications.post(
                    title: snapshot.isVideo ? "Copied storyboard PNG" : "Copied AI Note PNG",
                    body: receipt.annotatedImageURL.lastPathComponent,
                    kind: .confirmation
                )
            } catch {
                wm.notifications.post(
                    title: "Could not export review",
                    body: error.localizedDescription,
                    kind: .error
                )
            }
            isExporting = false
        }
    }
}
