import AVFoundation
import Foundation
import Photos
import SwiftUI
import UIKit

/// The bottom-right capture card: one capture at a time, gone after `lifetime` unless an action is running.
@MainActor final class CapturePreviewController: ObservableObject {
    @Published private(set) var current: CapturedMedia?
    @Published private(set) var thumbnail: UIImage?
    /// The running action's label ("Uploading…"); the card stays while it is set.
    @Published private(set) var busy: String?
    /// When the preview's current life started (the countdown line runs from it); nil while an action holds the card.
    @Published private(set) var shownAt: Date?
    /// The open mode list (held capture key, or "Capture modes"); the only shape that takes the keyboard.
    @Published var picker: CaptureModePicker?
    /// When the host recording started, for the pill's clock; nil when nothing records.
    @Published private(set) var recordingSince: Date?
    /// The user's `capture-skin.json`, read again each time the card appears; nil is the Omarchy default.
    @Published var skin: CaptureSkin?
    let lifetime: TimeInterval
    private var expiry: Task<Void, Never>?

    init(lifetime: TimeInterval = 8) { self.lifetime = lifetime }

    func show(_ media: CapturedMedia) {
        current = media
        busy = nil
        if media.kind == .image {
            thumbnail = Self.thumbnail(media.data)
        } else {
            thumbnail = nil
            let mediaID = media.id
            let fileURL = media.fileURL
            let rawData = media.data
            Task.detached(priority: .userInitiated) { [weak self] in
                let thumb = Self.videoThumbnail(fileURL: fileURL, data: rawData)
                await MainActor.run { [weak self] in
                    guard let self, self.current?.id == mediaID else { return }
                    self.thumbnail = thumb
                }
            }
        }
        restartTimer()
    }

    private nonisolated static func videoThumbnail(fileURL: URL?, data: Data) -> UIImage? {
        var tempURL: URL?
        let assetURL: URL
        if let fileURL, FileManager.default.fileExists(atPath: fileURL.path) {
            assetURL = fileURL
        } else {
            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("opad-thumb-\(UUID().uuidString).mp4")
            guard (try? data.write(to: tmp)) != nil else { return nil }
            tempURL = tmp
            assetURL = tmp
        }
        defer { if let tempURL { try? FileManager.default.removeItem(at: tempURL) } }
        let asset = AVURLAsset(url: assetURL)
        let gen = AVAssetImageGenerator(asset: asset)
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: 560, height: 320)
        guard let cg = try? gen.copyCGImage(at: CMTime(seconds: 0.05, preferredTimescale: 600), actualTime: nil) else {
            return nil
        }
        return UIImage(cgImage: cg)
    }

    func dismiss() {
        expiry?.cancel()
        expiry = nil
        current = nil
        thumbnail = nil
        busy = nil
        shownAt = nil
        picker = nil
    }

    var shape: CaptureCardShape {
        CaptureCardShape.of(preview: current != nil, picking: picker != nil, recording: recordingSince != nil)
    }

    func recording(_ on: Bool, at now: Date = Date()) {
        if on { if recordingSince == nil { recordingSince = now } } else { recordingSince = nil }
    }

    /// An action started: hold the card until `finish`.
    func begin(_ label: String) {
        expiry?.cancel()
        expiry = nil
        busy = label
        shownAt = nil
    }

    /// An action ended: the card gets a fresh full lifetime.
    func finish() {
        busy = nil
        if current != nil { restartTimer() }
    }

    private func restartTimer() {
        expiry?.cancel()
        let id = current?.id
        let seconds = lifetime
        shownAt = Date()
        expiry = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(Int(seconds * 1000))) } catch { return }
            guard let self, self.current?.id == id, self.busy == nil else { return }
            withAnimation(StockMotion.layersOut) { self.dismiss() }
        }
    }

    static func thumbnail(_ data: Data, side: CGFloat = 240) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: side,
            kCGImageSourceCreateThumbnailWithTransform: true
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: cg)
    }
}

enum CaptureCardAction: String, CaseIterable {
    case annotate, copy
    case savePhotos = "photos"
    case systemShare = "export"
    case folio
    case terminal, close
    var title: String {
        switch self {
        case .annotate: return "Annotate"
        case .copy: return "Copy"
        case .savePhotos: return "Save to Photos"
        case .systemShare: return "Share"
        case .folio: return "Open in Folio"
        case .terminal: return "Send to terminal"
        case .close: return "Dismiss"
        }
    }
    /// The card's text label (the middle row is text, Omarchy style).
    var short: String {
        switch self {
        case .annotate: return "Annotate"
        case .copy: return "Copy"
        case .savePhotos: return "Photos"
        case .systemShare: return "Share"
        case .folio: return "Folio"
        case .terminal: return "→ Term"
        case .close: return "✕"
        }
    }
    var glyph: String {
        switch self {
        case .annotate: return BarGlyph.draw
        case .copy: return BarGlyph.copy
        case .savePhotos: return BarGlyph.fileVideo
        case .systemShare: return BarGlyph.g(0xF0496)
        case .folio: return BarGlyph.folderOutline
        case .terminal: return BarGlyph.console
        case .close: return BarGlyph.close
        }
    }
}

extension WindowManager {
    /// Card actions this capture can take with the current config.
    func captureActions(for media: CapturedMedia) -> [CaptureCardAction] {
        var actions: [CaptureCardAction] = []
        if media.kind == .image {
            actions += [.annotate, .copy]
        } else {
            actions += [.savePhotos, .systemShare, .folio]
        }
        if media.kind == .image { actions.append(.terminal) }
        let picked = CaptureActionList.resolve(configured: config.capture?.actions, available: actions.map(\.rawValue))
        return picked.compactMap(CaptureCardAction.init(rawValue:)) + [.close]
    }

    var captureModes: [CaptureMode] { CaptureMode.available(hostEnabled: config.capture?.hostEnabled == true) }

    /// Opens the mode list in the card's corner (the held capture key, or "Capture modes").
    func openCaptureModes() {
        capturePreview.skin = CaptureSkin.load(from: documents)
        withAnimation(StockMotion.layersIn) { capturePreview.picker = CaptureModePicker(modes: captureModes) }
    }

    /// A key while the mode list is open; every key is the list's until it closes.
    func captureModeKey(_ key: CaptureModePicker.Key) {
        guard var picker = capturePreview.picker else { return }
        let outcome = picker.press(key)
        switch outcome {
        case .stay: capturePreview.picker = picker
        case .cancel: withAnimation(StockMotion.layersOut) { capturePreview.picker = nil }
        case .run(let mode): runCaptureMode(mode)
        }
    }

    /// Captures again another way. The list (or the preview) is hidden for the shot by the capture itself.
    func runCaptureMode(_ mode: CaptureMode) {
        if mode.needsHost { capturePreview.picker = nil }
        run(mode.action)
    }

    /// Any capture ends here: the corner card, with focus left where it was.
    func showCapture(_ media: CapturedMedia) {
        capturePreview.skin = CaptureSkin.load(from: documents)
        withAnimation(StockMotion.layersIn) { capturePreview.show(media) }
    }

    func performCaptureAction(_ action: CaptureCardAction) {
        guard let media = capturePreview.current else { return }
        switch action {
        case .close:
            withAnimation(StockMotion.layersOut) { capturePreview.dismiss() }
        case .annotate:
            guard let image = UIImage(data: media.data) else { return }
            capturePreview.dismiss()
            do {
                let address = try CaptureAnnotate.saveUnderlay(image, in: documents)
                if open(.pencil, address, overflow: true) == nil {
                    CaptureAnnotate.removeUnderlay(for: Tile(kind: .pencil, address: address), in: documents)
                }
            } catch {
                notifications.post(title: "Could not save capture", kind: .error)
            }
        case .copy:
            AppPasteboard.board.setData(media.data, forPasteboardType: "public.png")
            notifications.post(title: "Copied PNG to clipboard", kind: .confirmation)
            capturePreview.finish()
        case .savePhotos:
            capturePreview.begin("Saving to Photos…")
            let fileURL = media.fileURL
            let rawData = media.data
            let fileName = media.name
            Task { @MainActor [weak self] in
                guard let self else { return }
                let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
                guard status == .authorized || status == .limited else {
                    self.notifications.post(title: "Photos permission needed", body: "Allow Photos access in Settings", kind: .warning)
                    self.capturePreview.finish()
                    return
                }
                var tempURL: URL?
                let urlToSave: URL
                if let fileURL, FileManager.default.fileExists(atPath: fileURL.path) {
                    urlToSave = fileURL
                } else {
                    let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(fileName)
                    do {
                        try rawData.write(to: tmp, options: .atomic)
                        tempURL = tmp
                        urlToSave = tmp
                    } catch {
                        self.notifications.post(title: "Could not save video", body: error.localizedDescription, kind: .error)
                        self.capturePreview.finish()
                        return
                    }
                }
                do {
                    try await PHPhotoLibrary.shared().performChanges {
                        PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: urlToSave)
                    }
                    self.notifications.post(title: "Saved recording to Photos", body: fileName, kind: .confirmation)
                } catch {
                    self.notifications.post(title: "Could not save to Photos", body: error.localizedDescription, kind: .error)
                }
                if let tempURL { try? FileManager.default.removeItem(at: tempURL) }
                self.capturePreview.finish()
            }
        case .systemShare:
            let shareURL: URL
            if let fileURL = media.fileURL, FileManager.default.fileExists(atPath: fileURL.path) {
                shareURL = fileURL
            } else {
                let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(media.name)
                try? media.data.write(to: tmp, options: .atomic)
                shareURL = tmp
            }
            if let root = sceneWindow?.rootViewController {
                var presenter = root
                while let next = presenter.presentedViewController { presenter = next }
                let sheet = UIActivityViewController(activityItems: [shareURL], applicationActivities: nil)
                if let pop = sheet.popoverPresentationController {
                    pop.sourceView = presenter.view
                    pop.sourceRect = CGRect(x: presenter.view.bounds.maxX - 180, y: presenter.view.bounds.maxY - 120, width: 1, height: 1)
                }
                presenter.present(sheet, animated: StockMotion.enabled)
            }
            capturePreview.finish()
        case .folio:
            capturePreview.dismiss()
            let capturesDir = ScreenRecorderPolicy.capturesDirectory(in: documents)
            try? FileManager.default.createDirectory(at: capturesDir, withIntermediateDirectories: true)
            _ = open(.files, capturesDir.path, overflow: true)
        case .terminal:
            guard let image = UIImage(data: media.data) else { return }
            capturePreview.dismiss()
            remote.send(image)
        }
    }

}

/// The card itself, in the shape the controller asks for. Preview: thumbnail, one line, the actions, the W F L R strip and
/// a 2 pt countdown along the bottom. Modes: the list by key. Recording: one line with the clock and Stop. Buttons never
/// take keyboard focus, so typing keeps going to the window that had it; ⌥⇧A (`capture-pencil`) reaches Annotate.
struct CapturePreviewCard: View {
    @ObservedObject var wm: WindowManager
    @ObservedObject var preview: CapturePreviewController
    let theme: Theme

    private struct Look {
        var bg, fg, muted, accent, border, red: Color
        var width, radius: CGFloat
        var hairline: Color { fg.opacity(0.14) }
    }

    private var look: Look {
        let skin = preview.skin
        func pick(_ hex: String?, _ fallback: UIColor) -> Color {
            guard let c = CaptureSkin.rgba(hex) else { return Color(fallback) }
            return Color(red: c.0, green: c.1, blue: c.2, opacity: c.3)
        }
        return Look(bg: pick(skin?.background, theme.bg), fg: pick(skin?.foreground, theme.fg), muted: pick(skin?.muted, theme.fgMuted),
                    accent: pick(skin?.accent, theme.accent), border: pick(skin?.border, theme.borderActive), red: Color(theme.err),
                    width: CGFloat(skin?.width ?? ShellGeometry.borderWidth), radius: CGFloat(skin?.radius ?? 0))
    }

    private func font(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font { StockAppearance.font(size: size, weight: weight) }

    var body: some View {
        let look = look
        Group {
            switch preview.shape {
            case .hidden: EmptyView()
            case .preview: if let media = preview.current { framed(previewBody(media, look), look, width: 264) }
            case .modes: if let picker = preview.picker { framed(modesBody(picker, look), look, width: 264) }
            case .recording: if let since = preview.recordingSince { framed(pill(since, look), look, width: nil) }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("opad-capture-card")
    }

    private func framed<Content: View>(_ content: Content, _ look: Look, width: CGFloat?) -> some View {
        content
            .frame(width: width, alignment: .leading)
            .background(look.bg, ignoresSafeAreaEdges: [])
            .clipShape(RoundedRectangle(cornerRadius: look.radius))
            .overlay { RoundedRectangle(cornerRadius: look.radius).strokeBorder(look.border, lineWidth: look.width) }
            .transition(StockLayerTransition())
    }

    private func plain<Label: View>(_ id: String, _ label: String, action: @escaping () -> Void, @ViewBuilder content: () -> Label) -> some View {
        Button(action: action) { content().contentShape(Rectangle()) }
            .buttonStyle(.plain)
            .focusable(false)
            .focusEffectDisabled(true)
            .hoverEffectDisabled(true)
            .accessibilityLabel(label)
            .accessibilityIdentifier(id)
    }

    // MARK: Preview

    @ViewBuilder private func previewBody(_ media: CapturedMedia, _ look: Look) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            thumb(media, look).padding([.horizontal, .top], 6)
            HStack(spacing: 8) {
                Text(media.detail)
                    .font(font(12)).foregroundStyle(look.fg)
                    .lineLimit(1).minimumScaleFactor(0.7).layoutPriority(1)
                    .accessibilityIdentifier("opad-capture-detail")
                Text(media.host.map { "\($0) · \(media.name)" } ?? media.name)
                    .font(font(10)).foregroundStyle(look.muted)
                    .lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
                plain("opad-capture-close", CaptureCardAction.close.title, action: { wm.performCaptureAction(.close) }) {
                    Text("✕").font(font(12)).foregroundStyle(look.muted).padding(.horizontal, 2)
                }
            }
            .padding(.horizontal, 8).padding(.vertical, 7)
            let actions = wm.captureActions(for: media).filter { $0 != .close }
            if !actions.isEmpty {
                HStack(spacing: 0) {
                    ForEach(Array(actions.enumerated()), id: \.element) { index, action in
                        if index > 0 { look.hairline.frame(width: 1) }
                        plain("opad-capture-\(action.rawValue)", action.title, action: { wm.performCaptureAction(action) }) {
                            Text(action.short).font(font(11)).foregroundStyle(look.fg)
                                .lineLimit(1).minimumScaleFactor(0.7)
                                .frame(maxWidth: .infinity).padding(.vertical, 7)
                        }
                        .disabled(preview.busy != nil)
                        .accessibilityHint(action == .annotate ? "Option Shift A" : "")
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .overlay(alignment: .top) { look.hairline.frame(height: 1) }
            }
            // The busy line's room is always kept, so the card never jumps when an action starts.
            Text(preview.busy ?? " ")
                .font(font(11)).foregroundStyle(look.accent)
                .lineLimit(1)
                .padding(.horizontal, 8).padding(.top, 4)
                .opacity(preview.busy == nil ? 0 : 1)
                .accessibilityHidden(preview.busy == nil)
            strip(look)
            countdown(look)
        }
    }

    private func strip(_ look: Look) -> some View {
        HStack(spacing: 4) {
            ForEach(wm.captureModes, id: \.self) { mode in
                plain("opad-capture-mode-\(mode.rawValue)", "Capture \(mode.short)", action: { wm.runCaptureMode(mode) }) {
                    keycap(mode.key, look, side: 20, selected: false)
                }
            }
            Spacer(minLength: 0)
            Text("retake").font(font(10)).foregroundStyle(look.muted)
        }
        .padding(.horizontal, 8).padding(.vertical, 6)
    }

    private func keycap(_ key: String, _ look: Look, side: CGFloat, selected: Bool) -> some View {
        Text(key).font(font(11, .bold)).foregroundStyle(selected ? look.accent : look.fg)
            .frame(width: side, height: side)
            .background(look.fg.opacity(0.04))
            .overlay { Rectangle().strokeBorder(selected ? look.accent : look.fg.opacity(0.4), lineWidth: 1) }
    }

    @ViewBuilder private func countdown(_ look: Look) -> some View {
        if let start = preview.shownAt {
            TimelineView(.periodic(from: start, by: 0.1)) { context in
                GeometryReader { geometry in
                    look.accent.frame(width: geometry.size.width * CaptureCountdown.remaining(since: start, lifetime: preview.lifetime, now: context.date))
                }
            }
            .frame(height: 2)
            .accessibilityHidden(true)
        } else {
            Color.clear.frame(height: 2)
        }
    }

    @ViewBuilder private func thumb(_ media: CapturedMedia, _ look: Look) -> some View {
        plain("opad-capture-thumb", media.kind == .image ? CaptureCardAction.annotate.title : CaptureCardAction.folio.title, action: {
            wm.performCaptureAction(media.kind == .image ? .annotate : .folio)
        }) {
            ZStack(alignment: .bottomLeading) {
                Group {
                    if let image = preview.thumbnail {
                        Image(uiImage: image).resizable().scaledToFit()
                    } else {
                        NerdIcon(media.kind == .video ? BarGlyph.fileVideo : BarGlyph.fileImage, size: 22).foregroundStyle(look.muted)
                    }
                }
                .frame(maxWidth: .infinity)
                .frame(height: 140)
                .background(look.fg.opacity(0.04))
                if media.kind == .video {
                    Text("MP4")
                        .font(font(10, .bold))
                        .foregroundStyle(look.bg)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(look.accent)
                        .padding(6)
                }
            }
        }
        .accessibilityHidden(true)
    }

    // MARK: Modes

    private func modesBody(_ picker: CaptureModePicker, _ look: Look) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(spacing: 2) {
                ForEach(picker.modes, id: \.self) { mode in
                    let selected = mode == picker.current
                    plain("opad-capture-pick-\(mode.rawValue)", mode.title, action: { wm.runCaptureMode(mode) }) {
                        HStack(spacing: 10) {
                            keycap(mode.key, look, side: 22, selected: selected)
                            Text(mode.title).font(font(12)).foregroundStyle(look.fg).lineLimit(1)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 6).padding(.vertical, 4)
                        .background(selected ? look.fg.opacity(0.18) : .clear)
                    }
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            .padding(6)
            HStack {
                Text("↵ \(picker.current.short.lowercased())")
                Spacer(minLength: 0)
                Text("esc cancel")
            }
            .font(font(10)).foregroundStyle(look.muted)
            .padding(.horizontal, 8).padding(.vertical, 7)
            .overlay(alignment: .top) { look.hairline.frame(height: 1) }
        }
    }

    // MARK: Recording

    private func pill(_ since: Date, _ look: Look) -> some View {
        HStack(spacing: 8) {
            Circle().fill(look.red).frame(width: 8, height: 8)
            Text("REC").font(font(12, .bold)).foregroundStyle(look.red)
            TimelineView(.periodic(from: since, by: 1)) { context in
                Text(CaptureCountdown.clock(context.date.timeIntervalSince(since))).font(font(12)).foregroundStyle(look.fg).monospacedDigit()
            }
            plain("opad-capture-stop", "Stop recording", action: { wm.run(CaptureMode.hostRecordAction) }) {
                HStack(spacing: 6) {
                    Rectangle().fill(look.fg).frame(width: 7, height: 7)
                    Text("Stop").font(font(12)).foregroundStyle(look.fg)
                }
                .padding(.horizontal, 8).padding(.vertical, 4)
                .background(look.fg.opacity(0.04))
                .overlay { Rectangle().strokeBorder(look.fg.opacity(0.4), lineWidth: 1) }
            }
            .padding(.leading, 6)
        }
        .padding(EdgeInsets(top: 6, leading: 10, bottom: 6, trailing: 6))
        .fixedSize()
    }
}
