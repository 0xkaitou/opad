import ImageIO
import SwiftUI

enum StockAppearance {
    static var launcher: Image { Image("OmarchyMark").renderingMode(.template) }

    /// Style → Font choice, set by ShellModel.applyFontPreferences().
    nonisolated(unsafe) static var family: FontFamily = .jetBrainsMono
    nonisolated(unsafe) static var sizeDelta = 0

    static func font(size: CGFloat, weight: Font.Weight = .regular) -> Font {
        let face: String
        switch weight {
        case .bold, .heavy, .black: face = "Bold"
        case .medium, .semibold: face = "SemiBold"
        default: face = "Regular"
        }
        let size = max(8, size + CGFloat(sizeDelta))
        let nerd = "JetBrainsMonoNF-" + face
        let bold = face == "Bold" || face == "SemiBold"
        let name: String
        switch family {
        case .jetBrainsMono: return .custom(nerd, fixedSize: size)
        case .systemMono: return .system(size: size, weight: weight, design: .monospaced)
        case .menlo: name = bold ? "Menlo-Bold" : "Menlo-Regular"
        case .courierNew: name = bold ? "CourierNewPS-BoldMT" : "CourierNewPSMT"
        }
        // Nerd Font glyphs (menu icons) fall back to the bundled face.
        let cascade = UIFontDescriptor(name: nerd, size: size)
        let descriptor = UIFontDescriptor(name: name, size: size).addingAttributes([.cascadeList: [cascade]])
        return Font(UIFont(descriptor: descriptor, size: size))
    }
}

/// Omarchy 4.6 slanted diagonal curtain-cut clip shape (`Background.qml:595-612`).
struct SlantedCutShape: Shape {
    var progress: CGFloat

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let points = WallpaperTransition.polygon(in: rect.size, progress: progress)
        var path = Path()
        guard points.count == 4 else { return path }
        path.move(to: CGPoint(x: rect.minX + points[0].x, y: rect.minY + points[0].y))
        path.addLine(to: CGPoint(x: rect.minX + points[1].x, y: rect.minY + points[1].y))
        path.addLine(to: CGPoint(x: rect.minX + points[2].x, y: rect.minY + points[2].y))
        path.addLine(to: CGPoint(x: rect.minX + points[3].x, y: rect.minY + points[3].y))
        path.closeSubpath()
        return path
    }
}

struct StockWallpaper: View {
    private struct Snapshot {
        let identity: String
        let image: CGImage?
        let bg: UIColor
        let accent: UIColor
    }

    let theme: Theme
    var documents: URL = .documentsDirectory
    var animated: Bool = false
    @State private var reload = 0
    @Environment(\.displayScale) private var scale
    @State private var current: Snapshot?
    @State private var outgoing: Snapshot?
    @State private var revealProgress: CGFloat = 1
    @State private var transitionState = WallpaperTransition.State()
    @State private var transitionID = 0
    @State private var revealTask: Task<Void, Never>?

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            let pixels = min(5120, max(256, Int(ceil(max(size.width, size.height) * scale / 256)) * 256))
            ZStack {
                if let outgoing {
                    wallpaperLayer(outgoing, in: size)
                }
                if let current {
                    wallpaperLayer(current, in: size)
                        .clipShape(SlantedCutShape(progress: outgoing == nil ? 1 : revealProgress))
                        .id(transitionID)
                } else {
                    fallbackLayer(bg: theme.bg, accent: theme.accent, in: size)
                }
            }
            .frame(width: size.width, height: size.height).clipped()
            .onReceive(NotificationCenter.default.publisher(for: UIScene.willEnterForegroundNotification)) { _ in reload += 1 }
            .onReceive(NotificationCenter.default.publisher(for: Notification.Name("opad.hostThemeUpdated"))) { event in
                if let key = event.object as? String, theme.hostStorageID == key { reload += 1 }
            }
            .onReceive(NotificationCenter.default.publisher(for: WallpaperCycler.changedNotification)) { event in
                if let id = event.object as? String, id == theme.id { reload += 1 }
            }
            .onDisappear {
                revealTask?.cancel()
                revealTask = nil
            }
            .task(id: "\(theme.id)-\(pixels)-\(reload)") {
                let id = theme.id
                let bg = theme.bg
                let accent = theme.accent
                let root = documents
                let storageID = theme.hostStorageID
                let hostDir = Theme.hostDirectory
                let bundleURL = Bundle.main.bundleURL
                let selectedIndex = UserDefaults.standard.integer(forKey: WallpaperCatalog.preferenceKey(for: id))
                let result = await Task.detached(priority: .userInitiated) {
                    Self.load(id: id, storageID: storageID, hostDirectory: hostDir, documents: root, bundleURL: bundleURL, selectedIndex: selectedIndex, pixels: pixels)
                }.value
                guard !Task.isCancelled else { return }
                let identity = WallpaperTransition.identity(themeID: id, path: result?.path, stamp: result?.stamp)
                let next = Snapshot(identity: identity, image: result?.image, bg: bg, accent: accent)
                applyLoaded(next)
            }
        }.allowsHitTesting(false).accessibilityHidden(true)
    }

    @ViewBuilder
    private func wallpaperLayer(_ snapshot: Snapshot, in size: CGSize) -> some View {
        ZStack {
            Color(uiColor: snapshot.bg)
            if let image = snapshot.image {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .scaledToFill()
                    .frame(width: size.width, height: size.height)
                    .clipped()
            } else {
                StockAppearance.launcher.resizable().scaledToFit()
                    .frame(width: 432 * max(size.width / 3840, size.height / 2160))
                    .foregroundStyle(Color(uiColor: snapshot.accent))
            }
        }
        .frame(width: size.width, height: size.height)
        .clipped()
    }

    @ViewBuilder
    private func fallbackLayer(bg: UIColor, accent: UIColor, in size: CGSize) -> some View {
        ZStack {
            Color(uiColor: bg)
            StockAppearance.launcher.resizable().scaledToFit()
                .frame(width: 432 * max(size.width / 3840, size.height / 2160))
                .foregroundStyle(Color(uiColor: accent))
        }
        .frame(width: size.width, height: size.height)
        .clipped()
    }

    @MainActor
    private func applyLoaded(_ next: Snapshot) {
        let previous = current
        var nextState = transitionState
        let decision = WallpaperTransition.apply(
            next.identity,
            to: &nextState,
            animated: animated,
            motionEnabled: StockMotion.enabled
        )
        transitionState = nextState

        if !decision.animate {
            if previous?.identity == next.identity {
                current = next
            } else {
                revealTask?.cancel()
                revealTask = nil
                var reset = Transaction()
                reset.disablesAnimations = true
                withTransaction(reset) {
                    outgoing = nil
                    current = next
                    revealProgress = 1
                }
            }
            return
        }

        revealTask?.cancel()
        let token = decision.generation
        var reset = Transaction()
        reset.disablesAnimations = true
        withTransaction(reset) {
            outgoing = previous
            current = next
            revealProgress = 0
            transitionID = token
        }

        revealTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(WallpaperTransition.startDelayMilliseconds))
            guard !Task.isCancelled, transitionState.generation == token else { return }
            withAnimation(StockMotion.wallpaperCut) {
                revealProgress = 1
            }
            try? await Task.sleep(for: .milliseconds(WallpaperTransition.settleMilliseconds))
            guard !Task.isCancelled, WallpaperTransition.settle(generation: token, in: &transitionState) else { return }
            outgoing = nil
        }
    }

    nonisolated private static func load(
        id: String,
        storageID: String?,
        hostDirectory: URL,
        documents: URL,
        bundleURL: URL,
        selectedIndex: Int,
        pixels: Int
    ) -> (path: String, stamp: String, image: CGImage)? {
        let wallpapers = WallpaperCatalog.discover(
            themeID: id,
            hostStorageID: storageID,
            hostDirectory: hostDirectory,
            documents: documents,
            bundleURL: bundleURL
        )
        guard !wallpapers.isEmpty else { return nil }
        let start = selectedIndex >= 0 ? selectedIndex % wallpapers.count : 0
        let ordered = Array(wallpapers[start...]) + Array(wallpapers[..<start])
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                         kCGImageSourceThumbnailMaxPixelSize: pixels,
                                         kCGImageSourceCreateThumbnailWithTransform: true,
                                         kCGImageSourceShouldCacheImmediately: true]
        for file in ordered {
            if let source = CGImageSourceCreateWithURL(file as CFURL, nil),
               let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
                let values = try? file.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
                let mtime = Int64((values?.contentModificationDate?.timeIntervalSince1970 ?? 0) * 1000)
                let size = values?.fileSize ?? 0
                return (file.path, "\(mtime):\(size)", image)
            }
        }
        return nil
    }
}

extension View {
    /// Grows the touch area by `dx`/`dy` on each side without changing the layout size, so a small glyph or text
    /// button reaches the 44 pt touch target while the chrome around it looks the same (R24 P2).
    func expandedHitArea(_ dx: CGFloat, _ dy: CGFloat) -> some View {
        padding(.horizontal, dx).padding(.vertical, dy).contentShape(Rectangle())
            .padding(.horizontal, -dx).padding(.vertical, -dy)
    }
}

/// A Nerd Font Material glyph in place of an SF Symbol: same icon family as the bar, colour inherited from the
/// surrounding `foregroundStyle`.
/// Drawn as the glyph's own outline (`GlyphInkShape`), never as Text: a Material glyph's ink is wider than the font's
/// one-cell advance, so a bare `Text(glyph)` sliced its right side off. The ink keeps its natural size for `size` pt,
/// sits dead centre, and its box is the ink plus `NerdIcon.margin` on every side, so nothing is ever cut.
struct NerdIcon: View {
    let glyph: String
    var size: CGFloat = 13
    init(_ glyph: String, size: CGFloat = 13) { self.glyph = glyph; self.size = size }

    static let margin: CGFloat = 1

    /// The glyph's ink at `size` pt and the box it is drawn in; nil for a glyph the font does not have.
    static func layout(_ glyph: String, size: CGFloat) -> (ink: CGSize, box: CGSize)? {
        guard let shape = NerdIconOutlines.shape(glyph) else { return nil }
        let b = shape.outline.boundingBoxOfPath
        let k = size / NerdIconOutlines.unit
        let ink = CGSize(width: b.width * k, height: b.height * k)
        let box = CGSize(width: (ink.width + margin * 2).rounded(.up), height: max(size, (ink.height + margin * 2).rounded(.up)))
        return (ink, box)
    }

    var body: some View {
        if let shape = NerdIconOutlines.shape(glyph), let l = Self.layout(glyph, size: size) {
            CentredOutline(outline: shape.outline, scale: size / NerdIconOutlines.unit)
                .frame(width: l.box.width, height: l.box.height)
                .accessibilityHidden(true)
        } else {
            Text(glyph + " ").font(.custom(BarGlyph.fontName, fixedSize: size)).lineLimit(1).fixedSize().accessibilityHidden(true)  // nerd-icons: fallback (the font lacks this glyph, so there is no ink to clip)
        }
    }
}

/// A glyph outline at a fixed scale, its ink centred in the rect (never stretched to fit it).
struct CentredOutline: Shape {
    let outline: CGPath
    let scale: CGFloat
    func path(in rect: CGRect) -> Path {
        let b = outline.boundingBoxOfPath
        // Font units are y-up: flip, scale, then centre the ink.
        var t = CGAffineTransform(translationX: rect.midX, y: rect.midY).scaledBy(x: scale, y: -scale).translatedBy(x: -b.midX, y: -b.midY)
        return Path(outline.copy(using: &t) ?? outline)
    }
}

/// Glyph outlines read once per glyph (CoreText at `unit` pt).
enum NerdIconOutlines {
    static let unit: CGFloat = 100
    private static let lock = NSLock()
    nonisolated(unsafe) private static var cache: [String: GlyphInkShape?] = [:]

    static func shape(_ glyph: String) -> GlyphInkShape? {
        lock.lock(); defer { lock.unlock() }
        if let hit = cache[glyph] { return hit }
        let shape = GlyphInkShape(glyph, fontName: BarGlyph.fontName)
        cache[glyph] = shape
        return shape
    }
}

// MARK: - Omarchy 4.6 sharp settings controls (0px corners, monochrome + accent, Nerd glyphs)

extension UIColor {
    /// Qt `Qt.darker(c, f)`: HSV value divided by `f`.
    func qtDarker(_ factor: CGFloat) -> UIColor {
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        guard factor > 0, getHue(&h, saturation: &s, brightness: &b, alpha: &a) else { return self }
        return UIColor(hue: h, saturation: s, brightness: b / factor, alpha: a)
    }
}

/// Upstream `Ui/ToggleSwitch.qml` at the stock 28 pt control height: a 42x22 track, 16 pt knob inset 3, square on
/// Omarchy's sharp (rounding 0) theme. Off: fg @ 0.04 fill, fg @ 0.4 border, knob fg darkened 1.25. On: accent fill.
/// `trackHeight` gives the compact switch upstream rows use (power panel: round(11 * 1.2) = 13), with the same
/// derived width (x1.9), knob inset and knob size as the QML.
struct StockToggleSwitch: View {
    static let trackWidth: CGFloat = 42, trackHeight: CGFloat = 22, knobSize: CGFloat = 16, knobInset: CGFloat = 3
    let isOn: Bool
    let theme: Theme
    var trackHeight: CGFloat = StockToggleSwitch.trackHeight
    /// Upstream `trackWidth`, `knobInset`, `knobSize` for a given track height (1 pt border).
    static func geometry(trackHeight h: CGFloat) -> (width: CGFloat, inset: CGFloat, knob: CGFloat) {
        let inset = max(2, ((h - (h * 0.72).rounded()) / 2).rounded())
        return ((h * 1.9).rounded(), inset, max(4, h - inset * 2))
    }
    var body: some View {
        let g = Self.geometry(trackHeight: trackHeight)
        ZStack(alignment: isOn ? .trailing : .leading) {
            Rectangle().fill(isOn ? Color(theme.accent) : Color(theme.fg).opacity(0.04))
            Rectangle().strokeBorder(isOn ? Color(theme.accent) : Color(theme.fg).opacity(0.4), lineWidth: 1)
            Rectangle().fill(isOn ? Color(theme.bg) : Color(theme.fg.qtDarker(1.25)))
                .frame(width: g.knob, height: g.knob)
                .padding(g.inset)
        }
        .frame(width: g.width, height: trackHeight)
        .accessibilityHidden(true)
    }
}

/// Upstream `Ui/Toggle.qml` row: bordered, at least 54 pt tall, 12 pt horizontal padding, bold title, switch trailing.
struct SharpToggleStyle: ToggleStyle {
    let theme: Theme
    func makeBody(configuration: Configuration) -> some View {
        SharpToggleBody(theme: theme, configuration: configuration)
    }
}

private struct SharpToggleBody: View {
    let theme: Theme
    let configuration: ToggleStyleConfiguration
    @Environment(\.isEnabled) private var isEnabled
    var body: some View {
        let on = configuration.isOn
        Button { configuration.isOn.toggle() } label: {
            HStack(spacing: 12) {
                configuration.label
                    .font(StockAppearance.font(size: 13, weight: .bold))
                    .frame(maxWidth: .infinity, alignment: .leading)
                StockToggleSwitch(isOn: on, theme: theme)
            }
            .padding(.horizontal, 12)
            .frame(minHeight: 54)
            .background(Color(theme.fg).opacity(0.04))
            .overlay { Rectangle().strokeBorder(Color(theme.fg).opacity(0.4), lineWidth: 1) }
            .opacity(isEnabled ? 1 : 0.45)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityRepresentation { Toggle(isOn: configuration.$isOn) { configuration.label } }
    }
}

/// Upstream `Ui/PanelSectionHeader.qml`: caption 10 pt bold, foreground darkened 1.4, no glyph, 2 pt overshoot pad.
struct PanelSectionHeader: View {
    let text: String
    let theme: Theme
    init(_ text: String, theme: Theme) { self.text = text; self.theme = theme }
    var body: some View {
        Text(text)
            .font(StockAppearance.font(size: 10, weight: .bold))
            .foregroundStyle(Color(theme.fg.qtDarker(1.4)))
            .padding(.top, 2)
            .lineLimit(1)
            .accessibilityAddTraits(.isHeader)
    }
}

/// Upstream `Ui/PanelSeparator.qml`: a 1 pt rule, foreground at 0.12.
struct PanelSeparator: View {
    let theme: Theme
    var body: some View { Rectangle().fill(Color(theme.fg).opacity(0.12)).frame(height: 1).accessibilityHidden(true) }
}

/// Upstream `Ui/PanelSlider.qml`: 4 pt track (radius 2, fg @ 0.18) inset by half the knob, fg fill, 14 pt round fg knob
/// with a 2 pt bg ring. Drag or tap sets the value; the caller applies it.
struct PanelSlider: View {
    static let trackHeight: CGFloat = 4, knobSize: CGFloat = 14
    let value: Double
    let theme: Theme
    var enabled = true
    let onChange: (Double) -> Void
    var body: some View {
        GeometryReader { g in
            let inset = Self.knobSize / 2
            let track = max(1, g.size.width - Self.knobSize)
            let progress = CGFloat(max(0, min(1, value)))
            ZStack(alignment: .leading) {
                Capsule().fill(Color(theme.fg).opacity(0.18)).frame(width: track, height: Self.trackHeight).offset(x: inset)
                Capsule().fill(Color(theme.fg)).frame(width: track * progress, height: Self.trackHeight).offset(x: inset)
                Circle().fill(Color(theme.fg)).frame(width: Self.knobSize, height: Self.knobSize)
                    .overlay { Circle().strokeBorder(Color(theme.bg), lineWidth: 2) }
                    .offset(x: track * progress)
            }
            .frame(width: g.size.width, height: g.size.height, alignment: .leading)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                guard enabled else { return }
                onChange(Double(max(0, min(1, (drag.location.x - inset) / track))))
            })
        }
        .frame(height: 22)
        .accessibilityElement()
        .accessibilityValue("\(Int((value * 100).rounded()))%")
        .accessibilityAdjustableAction { direction in
            guard enabled else { return }
            onChange(AudioPanelModel.stepped(value, by: direction == .increment ? 1 : -1))
        }
    }
}

/// A 0px outlined button: 1px fg border on bg, surface while pressed.
struct SharpButtonStyle: ButtonStyle {
    let theme: Theme
    func makeBody(configuration: Configuration) -> some View {
        SharpButtonBody(theme: theme, configuration: configuration)
    }
}

private struct SharpButtonBody: View {
    let theme: Theme
    let configuration: ButtonStyleConfiguration
    @Environment(\.isEnabled) private var isEnabled
    var body: some View {
        configuration.label
            .font(StockAppearance.font(size: 13, weight: .medium))
            // R24c n-N8: no one-line limit; "Reset site mic/camera permissions" wraps at 292 pt instead of truncating.
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .foregroundStyle(Color(isEnabled ? theme.fg : theme.fgMuted))
            .background(Color(configuration.isPressed ? theme.surface : theme.bg))
            .overlay { Rectangle().strokeBorder(Color(isEnabled ? theme.fg : theme.borderInactive), lineWidth: 1) }
            .contentShape(Rectangle())
    }
}

/// A 0px text field: 1px border, accent-free so the focus ring is the caret alone.
struct SharpFieldStyle: TextFieldStyle {
    let theme: Theme
    func _body(configuration: TextField<Self._Label>) -> some View {
        configuration
            .font(StockAppearance.font(size: 13))
            .foregroundStyle(Color(theme.fg))
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(Color(theme.bg))
            .overlay { Rectangle().strokeBorder(Color(theme.borderInactive), lineWidth: 1) }
    }
}

/// A sharp segmented choice: accent fill marks the selection. VoiceOver/UI tests see a segmented picker.
struct SharpChoice<Value: Hashable>: View {
    let title: String
    let theme: Theme
    let options: [(label: String, value: Value)]
    @Binding var selection: Value
    var body: some View {
        // One row while every label fits at full size; a narrow window stacks the choices instead of truncating
        // them ("Command + Opt…", R24 P2).
        // R24b n-N7: only the one-row layout reports as a segmented picker; the stacked layout exposes its own rows,
        // so VoiceOver focus rings land on the stacked choices instead of a hidden side-by-side row.
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 0) { segments(vertical: false) }
                .accessibilityRepresentation {
                    Picker(title, selection: $selection) {
                        ForEach(options.indices, id: \.self) { index in Text(options[index].label).tag(options[index].value) }
                    }
                    .pickerStyle(.segmented)
                }
            VStack(spacing: 0) { segments(vertical: true) }
                .accessibilityElement(children: .contain)
                .accessibilityLabel(title)
        }
        .fixedSize(horizontal: false, vertical: true)
        .overlay { Rectangle().strokeBorder(Color(theme.fg), lineWidth: 1) }
    }

    @ViewBuilder private func segments(vertical: Bool) -> some View {
        ForEach(options.indices, id: \.self) { index in
            let option = options[index]
            let on = option.value == selection
            Button { selection = option.value } label: {
                Text(option.label)
                    .font(StockAppearance.font(size: 12, weight: on ? .semibold : .regular))
                    .lineLimit(1)
                    .padding(.horizontal, 6)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    .foregroundStyle(Color(on ? theme.bg : theme.fg))
                    .background(Color(on ? theme.accent : theme.bg))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(on ? .isSelected : [])
            if index < options.count - 1 {
                if vertical { Rectangle().fill(Color(theme.borderInactive)).frame(height: 1) }
                else { Rectangle().fill(Color(theme.borderInactive)).frame(width: 1) }
            }
        }
    }
}

/// A settings group after upstream panel sections: a 1 px PanelSeparator above a PanelSectionHeader (no glyph,
/// fg darkened 1.4, 10 pt bold), rows below. Replaces iOS rounded Form cards.
struct SettingsGroup<Content: View>: View {
    let title: String
    let theme: Theme
    @ViewBuilder var content: Content
    init(_ title: String, theme: Theme, @ViewBuilder content: () -> Content) {
        self.title = title; self.theme = theme; self.content = content()
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            PanelSeparator(theme: theme)
            PanelSectionHeader(title.uppercased(), theme: theme)
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Theme colour chips with a crisp 1px outline so a dark chip never melts into a dark background.
struct ThemeSwatchChips: View {
    let colors: [UIColor]
    let outline: UIColor
    var size: CGFloat = 12
    var body: some View {
        HStack(spacing: 2) {
            ForEach(colors.indices, id: \.self) { index in
                Rectangle().fill(Color(colors[index]))
                    .frame(width: size, height: size)
                    .overlay { Rectangle().strokeBorder(Color(outline), lineWidth: 1) }
            }
        }
        .accessibilityHidden(true)
    }
}
