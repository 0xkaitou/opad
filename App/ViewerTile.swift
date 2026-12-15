import AVFoundation
import AVKit
import PDFKit
import PencilKit
import SwiftUI
import UIKit

/// One Viewer window's state: the file, its media, and what each kind of media is doing (image transform, player and
/// trim range, PDF view, signature canvas).
@MainActor final class ViewerController: ObservableObject {
    @Published private(set) var path = ""
    @Published private(set) var media: ViewerMedia?
    @Published private(set) var missing = false
    /// The file is there but its bytes do not decode as its media (a damaged image, PDF or clip).
    @Published private(set) var unreadable = false
    @Published var transform = ImageTransform()
    @Published private(set) var image: UIImage?
    @Published private(set) var player: AVPlayer?
    @Published var trim = TrimRange(duration: 0)
    @Published var trimming = false
    @Published private(set) var playhead: Double = 0
    @Published private(set) var playing = false
    @Published var findOpen = false
    @Published var findText = ""
    @Published var findMiss = false
    @Published var signing = false
    @Published var status = ""
    @Published private(set) var busy = false
    @Published private(set) var pageLabel = ""
    @Published private(set) var siblingCount = 1
    /// Bumped to hand the keyboard back to the key catcher (find closed).
    @Published var keyToken = 0

    let documents: URL
    /// Pure Omarchy anchored Share popover controller (Option A — zero Apple sheets).
    let shareController = OmarchyShareController()
    var boxSize: CGSize = .zero
    weak var pdfView: PDFView?
    let canvas = PKCanvasView()
    var onPathChange: ((String) -> Void)?
    private var siblings: [String] = []
    private var timeObserver: Any?
    private var findSelection: PDFSelection?
    private var pageObserver: NSObjectProtocol?

    init(documents: URL) {
        self.documents = documents
        canvas.backgroundColor = .clear
        canvas.isOpaque = false
        canvas.drawingPolicy = .anyInput
        // Ink goes on white paper: under a dark theme PencilKit would show black ink as white while drawing.
        canvas.overrideUserInterfaceStyle = .light
        canvas.tool = PKInkingTool(.pen, color: .black, width: 3)
    }

    deinit {
        if let pageObserver { NotificationCenter.default.removeObserver(pageObserver) }
    }

    var name: String { FilePath.name(path) }
    var isLocal: Bool { ViewerAddress.isLocal(path, documents: documents.path) }

    func load(_ newPath: String) {
        guard newPath != path || media == nil else { return }
        stopPlayer()
        path = newPath
        media = ViewerMedia.of(FilePath.name(newPath))
        transform = ImageTransform()
        image = nil
        signing = false
        canvas.drawing = PKDrawing()
        findOpen = false
        findSelection = nil
        findMiss = false
        trimming = false
        status = ""
        missing = !FileManager.default.fileExists(atPath: newPath)
        unreadable = false
        refreshSiblings()
        guard !missing, let media else { return }
        switch media {
        case .image:
            let url = URL(fileURLWithPath: newPath)
            Task {
                let data = await Task.detached { try? Data(contentsOf: url) }.value
                guard self.path == newPath else { return }
                self.image = data.flatMap(UIImage.init(data:))
                if self.image == nil { self.unreadable = true }
            }
        case .video, .audio:
            let url = URL(fileURLWithPath: newPath)
            let player = AVPlayer(url: url)
            self.player = player
            timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 10), queue: .main) { [weak self, weak player] time in
                MainActor.assumeIsolated {
                    guard let self, let player else { return }
                    self.playhead = time.seconds.isFinite ? time.seconds : 0
                    self.playing = player.timeControlStatus != .paused
                    if self.trimming, self.playing, self.trim.isTrimmed, self.playhead >= self.trim.end {
                        player.pause()
                        player.seek(to: CMTime(seconds: self.trim.start, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
                    }
                }
            }
            Task {
                let asset = AVURLAsset(url: url)
                let playable = (try? await asset.load(.isPlayable)) ?? false
                let duration = (try? await asset.load(.duration))?.seconds ?? 0
                guard self.path == newPath else { return }
                if !playable { self.unreadable = true; self.stopPlayer(); return }
                self.trim = TrimRange(duration: duration.isFinite ? duration : 0)
            }
        case .pdf:
            let url = URL(fileURLWithPath: newPath)
            Task {
                let pages = await Task.detached { PDFDocument(url: url)?.pageCount ?? 0 }.value
                guard self.path == newPath else { return }
                if pages == 0 { self.unreadable = true }
            }
        }
    }

    private func stopPlayer() {
        if let timeObserver, let player { player.removeTimeObserver(timeObserver) }
        timeObserver = nil
        player?.pause()
        player = nil
        playing = false
        playhead = 0
    }

    func teardown() {
        stopPlayer()
        shareController.dismiss()
    }

    func share(sourcePoint: CGPoint? = nil, wm: WindowManager? = nil) {
        guard !path.isEmpty, !missing, FileManager.default.fileExists(atPath: path) else { return }
        let fileURL = URL(fileURLWithPath: path)
        let attrs = try? FileManager.default.attributesOfItem(atPath: path)
        let size = (attrs?[.size] as? NSNumber)?.int64Value
        let item = ShareSourceItem(
            id: path,
            name: name,
            path: path,
            isDirectory: false,
            size: size,
            isImage: media == .image,
            export: { (fileURL, false) }
        )
        shareController.onSendViaSFTP = { [weak wm] hostID, _ in
            guard let wm, let host = (wm.config.hosts ?? []).first(where: { $0.id == hostID }) else {
                throw FilesError.unsupported("Host is unavailable")
            }
            let remote = SFTPFilesBackend(host: host, wm: wm)
            defer { remote.close() }
            let home = try await remote.connect()
            let plan = UniversalFilesTransferPlan.remoteUploadDirectory(hostID: hostID, otherPaneLocation: nil, remoteHome: home)
            var targetDir = plan.directory
            if plan.createIfMissing {
                if (try? await remote.list(targetDir, hidden: true)) == nil {
                    if (try? await remote.makeFolder(targetDir)) == nil { targetDir = home }
                }
            }
            let fileItem = FileItem(path: fileURL.path, name: fileURL.lastPathComponent, isDirectory: false, size: size)
            let made = try await FilesTransfer.paste([fileItem], from: LocalFilesBackend(), to: remote, into: targetDir, move: false)
            return made.last.map(FilePath.name) ?? fileURL.lastPathComponent
        }
        shareController.open(items: [item], anchorWindowPoint: sourcePoint, wm: wm)
    }

    private func refreshSiblings() {
        let folder = FilePath.parent(path)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []
        siblings = ViewerSiblings.list(of: path, names: names)
        siblingCount = siblings.count
    }

    func step(_ by: Int) {
        let next = ViewerSiblings.step(from: path, in: siblings, by: by)
        guard next != path else { return }
        load(next)
        onPathChange?(next)
    }

    // MARK: Keys

    @discardableResult func handle(_ key: ViewerKey) -> Bool {
        guard let media else { return false }
        switch key {
        case .previous: step(-1)
        case .next: step(1)
        case .zoomIn: if media == .pdf { zoomPDF(1.25) } else { transform.zoomIn() }
        case .zoomOut: if media == .pdf { zoomPDF(0.8) } else { transform.zoomOut() }
        case .fit: if media == .pdf { fitPDF() } else { transform.fit() }
        case .actualSize: if let image { transform.actualSize(image: image.size, in: boxSize) }
        case .rotateRight: transform.rotate(clockwise: true)
        case .rotateLeft: transform.rotate(clockwise: false)
        case .playPause: togglePlay()
        case .markIn: trimming = true; trim.setIn(playhead)
        case .markOut: trimming = true; trim.setOut(playhead)
        case .find: findOpen = true
        case .findNext: find(backwards: false)
        case .findPrevious: find(backwards: true)
        case .pageUp: pdfView?.goToPreviousPage(nil)
        case .pageDown: pdfView?.goToNextPage(nil)
        case .escape: return escape()
        }
        return true
    }

    /// Esc backs out one level: share popover, find, then signing, then the trim bar, then zoom. Nothing left: the window manager's.
    func escape() -> Bool {
        if shareController.isOpen {
            if shareController.screen == .main { shareController.dismiss() } else { shareController.backToMain() }
            return true
        }
        if findOpen { closeFind(); return true }
        if signing { signing = false; canvas.drawing = PKDrawing(); return true }
        if trimming { trimming = false; return true }
        if media == .image, !transform.isFit || transform.quarterTurns != 0 { transform = ImageTransform(); return true }
        return false
    }

    // MARK: Media

    func togglePlay() {
        guard let player else { return }
        if player.timeControlStatus == .paused {
            if trimming, trim.isTrimmed, playhead < trim.start || playhead >= trim.end - 0.05 { seek(trim.start) }
            player.play()
        } else {
            player.pause()
        }
    }

    func seek(_ t: Double) {
        playhead = t
        player?.seek(to: CMTime(seconds: t, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    /// Omacut: the In...Out clip, exported as a new file in Shared (MP4; M4A for audio-only media).
    func exportTrim() {
        guard trim.isTrimmed, !busy, let media, media.trims else { return }
        let source = URL(fileURLWithPath: path)
        let shared = documents.appendingPathComponent("Shared", isDirectory: true)
        try? FileManager.default.createDirectory(at: shared, withIntermediateDirectories: true)
        let taken = Set((try? FileManager.default.contentsOfDirectory(atPath: shared.path)) ?? [])
        let audioOnly = media == .audio
        let name = ViewerOutput.trimmedName(for: path, taken: taken, audioOnly: audioOnly)
        let target = shared.appendingPathComponent(name)
        let range = CMTimeRange(start: CMTime(seconds: trim.start, preferredTimescale: 600),
                                end: CMTime(seconds: trim.end, preferredTimescale: 600))
        busy = true
        status = "Cutting…"
        Task {
            defer { self.busy = false }
            let asset = AVURLAsset(url: source)
            guard let session = AVAssetExportSession(asset: asset, presetName: audioOnly ? AVAssetExportPresetAppleM4A
                                                                                         : AVAssetExportPresetHighestQuality) else {
                self.status = "This file can’t be cut"
                return
            }
            session.timeRange = range
            do {
                try await session.export(to: target, as: audioOnly ? .m4a : .mp4)
                self.status = "Saved “\(name)” to Shared"
            } catch {
                try? FileManager.default.removeItem(at: target)
                self.status = "Cut failed: \(error.localizedDescription)"
            }
        }
    }

    // MARK: PDF

    func attach(_ view: PDFView) {
        pdfView = view
        if let pageObserver { NotificationCenter.default.removeObserver(pageObserver) }
        pageObserver = NotificationCenter.default.addObserver(forName: .PDFViewPageChanged, object: view, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.updatePageLabel() }
        }
        updatePageLabel()
    }

    func updatePageLabel() {
        guard let view = pdfView, let doc = view.document, let page = view.currentPage else { pageLabel = ""; return }
        pageLabel = "\(doc.index(for: page) + 1) / \(doc.pageCount)"
    }

    private func zoomPDF(_ factor: CGFloat) {
        guard let view = pdfView else { return }
        view.autoScales = false
        view.scaleFactor = min(view.maxScaleFactor, max(view.minScaleFactor, view.scaleFactor * factor))
    }

    private func fitPDF() {
        guard let view = pdfView else { return }
        view.scaleFactor = view.scaleFactorForSizeToFit
        view.autoScales = true
    }

    func find(backwards: Bool) {
        guard let view = pdfView, let doc = view.document, !findText.isEmpty else { return }
        var options: NSString.CompareOptions = [.caseInsensitive]
        if backwards { options.insert(.backwards) }
        var hit = doc.findString(findText, fromSelection: findSelection, withOptions: options)
        if hit == nil, findSelection != nil { hit = doc.findString(findText, fromSelection: nil, withOptions: options) }
        findMiss = hit == nil
        guard let hit else { return }
        findSelection = hit
        view.setCurrentSelection(hit, animate: true)
        view.go(to: hit)
    }

    func closeFind() {
        findOpen = false
        findMiss = false
        pdfView?.clearSelection()
        keyToken += 1
    }

    // MARK: Signed

    func toggleSigning() {
        signing.toggle()
        if !signing { canvas.drawing = PKDrawing() }
    }

    /// Flattens the drawn signature onto the page under it and writes "Name (signed).pdf" beside a local original (else
    /// into Shared), never over an existing file.
    func saveSigned() {
        guard let view = pdfView, let doc = view.document, !canvas.drawing.strokes.isEmpty else {
            status = "Sign on the page first"
            return
        }
        let drawn = canvas.drawing.bounds.insetBy(dx: -4, dy: -4)
        let centre = CGPoint(x: drawn.midX, y: drawn.midY)
        let inView = canvas.convert(drawn, to: view)
        guard let page = view.page(for: view.convert(centre, from: canvas), nearest: true) else { return }
        let pageRect = view.convert(inView, to: page)
        let stamp = canvas.drawing.image(from: drawn, scale: 4)
        let signedIndex = doc.index(for: page)

        let shared = documents.appendingPathComponent("Shared", isDirectory: true)
        let folder = ViewerOutput.signedFolder(for: path, local: isLocal, shared: shared.path)
        try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        let taken = Set((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? [])
        let name = ViewerOutput.signedName(for: path, taken: taken)
        let target = URL(fileURLWithPath: FilePath.join(folder, name))

        let first = doc.page(at: 0)?.bounds(for: .mediaBox) ?? CGRect(x: 0, y: 0, width: 612, height: 792)
        let renderer = UIGraphicsPDFRenderer(bounds: CGRect(origin: .zero, size: first.size))
        do {
            try renderer.writePDF(to: target) { context in
                for i in 0..<doc.pageCount {
                    guard let p = doc.page(at: i) else { continue }
                    let box = p.bounds(for: .mediaBox)
                    context.beginPage(withBounds: CGRect(origin: .zero, size: box.size), pageInfo: [:])
                    let cg = context.cgContext
                    cg.saveGState()
                    cg.translateBy(x: 0, y: box.height)
                    cg.scaleBy(x: 1, y: -1)
                    p.draw(with: .mediaBox, to: cg)
                    cg.restoreGState()
                    if i == signedIndex {
                        stamp.draw(in: SignaturePlacement.drawingRect(pageRect: pageRect, mediaBox: box))
                    }
                }
            }
        } catch {
            status = "Couldn’t save the signed copy"
            return
        }
        signing = false
        canvas.drawing = PKDrawing()
        status = "Saved “\(name)”" + (isLocal ? "" : " to Shared")
    }
}

/// The Viewer tile: one image, video, audio file or PDF, edge to edge with no window chrome of its own. Controls float
/// over the bottom edge while the window is focused.
struct ViewerTile: View {
    @ObservedObject var wm: WindowManager
    let tile: Tile
    let focused: Bool
    @StateObject private var viewer: ViewerController
    @GestureState private var pinch: CGFloat = 1
    @GestureState private var drag: CGSize = .zero
    @State private var coordBox = SecondaryClickViewBox()
    @State private var shareButtonBox = SecondaryClickViewBox()
    @State private var contextWindowPoint: CGPoint?

    init(wm: WindowManager, tile: Tile, focused: Bool) {
        self.wm = wm
        self.tile = tile
        self.focused = focused
        _viewer = StateObject(wrappedValue: ViewerController(documents: wm.documents))
    }

    private var theme: Theme { wm.theme }

    /// The window title: the file's name.
    static func title(for tile: Tile) -> String {
        guard let address = tile.address, !address.isEmpty else { return "Viewer" }
        return FilePath.name(address)
    }

    private var resolvedPath: String {
        ViewerAddress.path(for: tile.address ?? "", documents: wm.documents.path)
    }

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color(theme.bg)
                content(in: geo.size)
            }
            .onSecondaryClickInWindow { pt in
                guard viewer.media != nil, !viewer.missing else { return }
                withAnimation(StockMotion.fadeLayersIn) { contextWindowPoint = pt }
            }
            .onAppear { viewer.boxSize = geo.size }
            .onChange(of: geo.size) { _, size in viewer.boxSize = size }
        }
        .background(TileCoordinateProbe(box: coordBox))
        .overlay(alignment: .bottom) { if focused || viewer.trimming || viewer.signing { controls } }
        .overlay(alignment: .topTrailing) { if viewer.findOpen { findBar } }
        .overlay {
            if let windowPoint = contextWindowPoint {
                GeometryReader { geo in
                    let stage = CGRect(origin: .zero, size: geo.size)
                    let localAnchor = coordBox.localPoint(fromWindow: windowPoint) ?? CGPoint(x: stage.midX, y: stage.midY)
                    StockPopupLayer(
                        theme: theme,
                        anchor: localAnchor,
                        stage: stage,
                        rows: viewerMenuRows(sourcePoint: windowPoint),
                        dismiss: { withAnimation(StockMotion.fadeLayersOut) { contextWindowPoint = nil } }
                    )
                    .accessibilityIdentifier("viewer-menu")
                }
            }
            ViewerShareOverlay(share: viewer.shareController, theme: theme, coordBox: coordBox)
        }
        .overlay(alignment: .top) {
            if !viewer.status.isEmpty {
                Text(viewer.status)
                    .font(StockAppearance.font(size: 11))
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(Color(theme.surface))
                    .padding(.top, 8)
                    .accessibilityIdentifier("viewer-status")
            }
        }
        .font(StockAppearance.font(size: 12))
        .foregroundStyle(Color(theme.fg))
        .background(
            ViewerKeyCatcher(viewer: viewer, tileID: tile.id, responders: wm.tileResponders,
                             wants: focused && wm.panel == nil && !wm.lock.isLocked && !viewer.findOpen,
                             token: viewer.keyToken)
        )
        .onAppear {
            let manager = wm, id = tile.id
            viewer.onPathChange = { [weak manager] path in manager?.setViewerPath(path, for: id) }
            viewer.load(resolvedPath)
            publish()
        }
        .onChange(of: tile.address) { _, _ in viewer.load(resolvedPath); publish() }
        .onChange(of: viewer.path) { _, _ in publish() }
        .onChange(of: viewer.status) { _, text in
            guard !text.isEmpty, !viewer.busy else { return }
            Task { try? await Task.sleep(for: .seconds(3)); if viewer.status == text { viewer.status = "" } }
        }
        .onDisappear { viewer.teardown() }
        .accessibilityIdentifier("viewer-tile")
    }

    private func publish() {
        wm.setContext(TileContext(title: viewer.name.isEmpty ? "Viewer" : viewer.name, host: "viewer"), for: tile.id)
    }

    @ViewBuilder private func content(in size: CGSize) -> some View {
        if viewer.missing {
            VStack(spacing: 6) {
                NerdIcon(BarGlyph.alertCircle, size: 22).foregroundStyle(Color(theme.fgMuted))
                Text("“\(viewer.name)” isn’t there any more").foregroundStyle(Color(theme.fgMuted))
            }
        } else if viewer.unreadable {
            VStack(spacing: 6) {
                NerdIcon(BarGlyph.alertCircle, size: 22).foregroundStyle(Color(theme.fgMuted))
                Text("“\(viewer.name)” can’t be opened. The file may be damaged.").foregroundStyle(Color(theme.fgMuted))
            }
            .multilineTextAlignment(.center).padding(12)
        } else {
            switch viewer.media {
            case .image: imageView(in: size)
            case .video, .audio: mediaView
            case .pdf: pdfView
            case nil: Text("Nothing to show").foregroundStyle(Color(theme.fgMuted))
            }
        }
    }

    // MARK: Image

    @ViewBuilder private func imageView(in size: CGSize) -> some View {
        if let image = viewer.image {
            let t = viewer.transform
            let fitted = ImageTransform.fitted(image.size, in: size, quarterTurns: t.quarterTurns)
            let frame = t.quarterTurns % 2 == 0 ? fitted : CGSize(width: fitted.height, height: fitted.width)
            Image(uiImage: image)
                .resizable()
                .interpolation(t.zoom * pinch > 2 ? .none : .high)
                .frame(width: frame.width, height: frame.height)
                .rotationEffect(.degrees(t.degrees))
                .scaleEffect(t.zoom * pinch)
                .offset(x: t.offset.width + drag.width, y: t.offset.height + drag.height)
                .frame(width: size.width, height: size.height)
                .clipped()
                .contentShape(Rectangle())
                .gesture(
                    MagnifyGesture()
                        .updating($pinch) { value, state, _ in state = value.magnification }
                        .onEnded { value in viewer.transform.zoom(by: value.magnification) }
                        .simultaneously(with:
                            DragGesture(minimumDistance: 4)
                                .updating($drag) { value, state, _ in if viewer.transform.zoom > 1 { state = value.translation } }
                                .onEnded { value in
                                    if viewer.transform.zoom > 1 { viewer.transform.pan(by: value.translation) }
                                    else if abs(value.translation.width) > 60, abs(value.translation.width) > abs(value.translation.height) {
                                        viewer.step(value.translation.width < 0 ? 1 : -1)
                                    }
                                })
                )
                .onTapGesture(count: 2) {
                    if viewer.transform.isFit { viewer.transform.zoom(by: 2.5) } else { viewer.transform.fit() }
                }
                .accessibilityLabel(viewer.name)
                .accessibilityIdentifier("viewer-image")
        } else {
            ProgressView()
        }
    }

    // MARK: Video / audio

    @ViewBuilder private var mediaView: some View {
        if let player = viewer.player {
            ZStack {
                VideoPlayer(player: player)
                if viewer.media == .audio {
                    VStack(spacing: 8) {
                        NerdIcon(BarGlyph.g(0xF075A), size: 48).foregroundStyle(Color(theme.accent))   // md-music
                        Text(viewer.name).lineLimit(1)
                    }
                    .allowsHitTesting(false)
                    .padding(.bottom, 80)
                }
            }
            .accessibilityIdentifier("viewer-player")
        }
    }

    // MARK: PDF

    private var pdfView: some View {
        PDFKitView(url: URL(fileURLWithPath: viewer.path), viewer: viewer)
            .id(viewer.path)
            .overlay { if viewer.signing { SignatureCanvas(canvas: viewer.canvas).accessibilityIdentifier("viewer-sign-canvas") } }
            .accessibilityIdentifier("viewer-pdf")
    }

    private var findBar: some View {
        HStack(spacing: 6) {
            NerdIcon(BarGlyph.magnify).foregroundStyle(Color(theme.fgMuted))
            ChromeTextInput(placeholder: "Find in PDF", text: $viewer.findText, theme: theme, size: 11, selectsAll: true,
                            submit: { viewer.find(backwards: false) })
                .frame(minWidth: 60)
            if viewer.findMiss && !viewer.findText.isEmpty { Text("no match").foregroundStyle(Color(theme.err)).fixedSize() }
            Button { viewer.find(backwards: true) } label: { NerdIcon(BarGlyph.chevronUp) }.accessibilityLabel("Previous match")
            Button { viewer.find(backwards: false) } label: { NerdIcon(BarGlyph.chevronDown) }.accessibilityLabel("Next match")
            Button { viewer.closeFind() } label: { NerdIcon(BarGlyph.close) }.accessibilityLabel("Close find")
        }
        .buttonStyle(TileChromeButton(hover: theme.borderInactive)).hoverEffectDisabled(true).focusEffectDisabled(true)
        .font(StockAppearance.font(size: 11))
        .padding(.horizontal, 8).frame(maxWidth: 300).frame(height: 26)
        .background(Color(theme.surface))
        .overlay { Rectangle().strokeBorder(Color(theme.borderActive), lineWidth: ShellGeometry.borderWidth).allowsHitTesting(false) }
        .padding(6)
        .accessibilityElement(children: .contain).accessibilityIdentifier("viewer-find-bar")
    }

    // MARK: Controls

    private var controls: some View {
        VStack(spacing: 0) {
            if viewer.trimming, viewer.media?.trims == true { TrimBar(viewer: viewer, theme: theme) }
            HStack(spacing: 2) {
                switch viewer.media {
                case .image:
                    if viewer.siblingCount > 1 {
                        control(BarGlyph.chevronLeft, "Previous image") { viewer.step(-1) }
                        control(BarGlyph.chevronRight, "Next image") { viewer.step(1) }
                    }
                    control(BarGlyph.minus, "Zoom out") { viewer.handle(.zoomOut) }
                    control(BarGlyph.plus, "Zoom in") { viewer.handle(.zoomIn) }
                    control(BarGlyph.g(0xF0293), "Fit") { viewer.handle(.fit) }                  // md-fullscreen
                    control(BarGlyph.g(0xF0467), "Rotate") { viewer.handle(.rotateRight) }       // md-rotate-right
                case .pdf:
                    control(BarGlyph.chevronLeft, "Previous page") { viewer.handle(.pageUp) }
                    Text(viewer.pageLabel).foregroundStyle(Color(theme.fgMuted)).frame(minWidth: 50)
                    control(BarGlyph.chevronRight, "Next page") { viewer.handle(.pageDown) }
                    control(BarGlyph.minus, "Zoom out") { viewer.handle(.zoomOut) }
                    control(BarGlyph.plus, "Zoom in") { viewer.handle(.zoomIn) }
                    control(BarGlyph.magnify, "Find") { viewer.findOpen = true }
                    labelled(BarGlyph.draw, viewer.signing ? "Cancel" : "Sign", on: viewer.signing) { viewer.toggleSigning() }
                        .accessibilityIdentifier("viewer-sign")
                    if viewer.signing {
                        labelled(BarGlyph.check, "Save signed copy", on: false) { viewer.saveSigned() }
                            .accessibilityIdentifier("viewer-sign-save")
                    }
                case .video, .audio:
                    labelled(BarGlyph.g(0xF0190), "Trim", on: viewer.trimming) { viewer.trimming.toggle() }   // md-content-cut
                        .accessibilityIdentifier("viewer-trim")
                case nil:
                    EmptyView()
                }
                if viewer.media != nil, !viewer.missing {
                    control(BarGlyph.g(0xF0496), "Share") {
                        viewer.share(sourcePoint: shareButtonBox.centerInWindow, wm: wm)
                    }
                    .background(TileCoordinateProbe(box: shareButtonBox))
                    .accessibilityIdentifier("viewer-share")
                }
            }
            .padding(.horizontal, 6)
            .frame(height: 30, alignment: .center)
            .background(Color(theme.surface).opacity(0.92))
            .clipped()
            .overlay { Rectangle().strokeBorder(Color(theme.borderInactive), lineWidth: 1).allowsHitTesting(false) }
            .padding(.bottom, viewer.media?.trims == true && !viewer.trimming ? 60 : 8)
        }
        .buttonStyle(TileChromeButton(hover: theme.borderInactive)).hoverEffectDisabled(true).focusEffectDisabled(true)
        .accessibilityElement(children: .contain).accessibilityIdentifier("viewer-controls")
    }

    private func viewerMenuRows(sourcePoint: CGPoint) -> [StockMenuRow] {
        var rows: [StockMenuRow] = [
            StockMenuRow("Share", id: "viewer-share") { viewer.share(sourcePoint: sourcePoint, wm: wm) }
        ]
        if viewer.media == .image {
            rows.append(StockMenuRow("Rotate", id: "viewer-rotate") { viewer.handle(.rotateRight) })
            rows.append(StockMenuRow("Fit to Window", id: "viewer-fit") { viewer.handle(.fit) })
        }
        return rows
    }

    private func control(_ glyph: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { NerdIcon(glyph).frame(width: 26, height: 24).contentShape(Rectangle()) }
            .hoverEffectDisabled(true)
            .focusEffectDisabled(true)
            .accessibilityLabel(label)
    }

    private func labelled(_ glyph: String, _ label: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) { NerdIcon(glyph); Text(label) }
                .padding(.horizontal, 6).frame(height: 24)
                .foregroundStyle(Color(on ? theme.accent : theme.fg))
                .contentShape(Rectangle())
        }
        .hoverEffectDisabled(true)
        .focusEffectDisabled(true)
        .accessibilityLabel(label)
    }
}

/// Dedicated observer for `ViewerController.shareController` so SwiftUI updates immediately on Share state changes.
private struct ViewerShareOverlay: View {
    @ObservedObject var share: OmarchyShareController
    let theme: Theme
    let coordBox: SecondaryClickViewBox

    var body: some View {
        if share.isOpen {
            GeometryReader { geo in
                let stage = CGRect(origin: .zero, size: geo.size)
                let localAnchor = share.anchorWindowPoint.flatMap { coordBox.localPoint(fromWindow: $0) }
                OmarchySharePopoverLayer(share: share, theme: theme, stage: stage, localAnchor: localAnchor)
            }
        }
    }
}

/// Omacut's trim bar: the clip between two handles, a playhead, and In / Out / Play / Cut.
private struct TrimBar: View {
    @ObservedObject var viewer: ViewerController
    let theme: Theme
    private static let handle: CGFloat = 12
    private static let track = "viewer-trim-track"

    var body: some View {
        VStack(spacing: 4) {
            GeometryReader { geo in
                let w = max(1, geo.size.width - Self.handle)
                let f = viewer.trim.fractions
                let head = viewer.trim.duration > 0 ? viewer.playhead / viewer.trim.duration : 0
                ZStack(alignment: .leading) {
                    Rectangle().fill(Color(theme.borderInactive)).frame(height: 6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Rectangle().fill(Color(theme.accent).opacity(0.55))
                        .frame(width: max(0, CGFloat(f.end - f.start) * w), height: 6)
                        .offset(x: CGFloat(f.start) * w + Self.handle / 2)
                    Rectangle().fill(Color(theme.fg)).frame(width: 2, height: 18)
                        .offset(x: CGFloat(min(1, max(0, head))) * w + Self.handle / 2 - 1)
                        .allowsHitTesting(false)
                    handleView(at: CGFloat(f.start) * w, label: "In point") { x in
                        viewer.trim.setIn(TrimRange.seconds(atTrackX: Double(x), trackWidth: Double(geo.size.width), handle: Double(Self.handle), duration: viewer.trim.duration))
                        viewer.seek(viewer.trim.start)
                    }
                    handleView(at: CGFloat(f.end) * w, label: "Out point") { x in
                        viewer.trim.setOut(TrimRange.seconds(atTrackX: Double(x), trackWidth: Double(geo.size.width), handle: Double(Self.handle), duration: viewer.trim.duration))
                        viewer.seek(viewer.trim.end)
                    }
                }
                .frame(height: 24)
                .coordinateSpace(.named(Self.track))
                .frame(maxHeight: .infinity)
            }
            .frame(height: 24)
            HStack(spacing: 6) {
                Button { viewer.togglePlay() } label: { NerdIcon(BarGlyph.g(viewer.playing ? 0xF03E4 : 0xF040A)) }   // md-pause / md-play
                    .accessibilityLabel(viewer.playing ? "Pause" : "Play")
                Button("In") { viewer.handle(.markIn) }.accessibilityLabel("Set In at the playhead")
                Button("Out") { viewer.handle(.markOut) }.accessibilityLabel("Set Out at the playhead")
                Text("\(TrimRange.clock(viewer.trim.start)) – \(TrimRange.clock(viewer.trim.end))  (\(TrimRange.clock(viewer.trim.length)))")
                    .foregroundStyle(Color(theme.fgMuted)).lineLimit(1).minimumScaleFactor(0.7)
                    .accessibilityIdentifier("viewer-trim-range")
                Spacer(minLength: 0)
                Button("Reset") { viewer.trim.reset() }
                Button { viewer.exportTrim() } label: { Text(viewer.busy ? "Cutting…" : "Cut to Shared").foregroundStyle(Color(theme.accent)) }
                    .disabled(!viewer.trim.isTrimmed || viewer.busy)
                    .accessibilityIdentifier("viewer-trim-export")
            }
            .frame(height: 24)
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(Color(theme.surface).opacity(0.95))
        .overlay { Rectangle().strokeBorder(Color(theme.borderInactive), lineWidth: 1).allowsHitTesting(false) }
        .padding(.horizontal, 8).padding(.bottom, 4)
        .accessibilityElement(children: .contain).accessibilityIdentifier("viewer-trim-bar")
    }

    private func handleView(at x: CGFloat, label: String, move: @escaping (CGFloat) -> Void) -> some View {
        Rectangle().fill(Color(theme.accent))
            .frame(width: Self.handle, height: 22)
            .offset(x: x)
            // The finger's place on the track, not a translation added to a handle that has already moved: the handle
            // follows the finger one to one.
            .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.track)).onChanged { value in
                move(value.location.x)
            })
            .accessibilityLabel(label)
    }
}

/// PDFKit, page by page, sized to fit until zoomed.
private struct PDFKitView: UIViewRepresentable {
    let url: URL
    let viewer: ViewerController

    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.displayDirection = .vertical
        view.backgroundColor = .clear
        view.pageShadowsEnabled = true
        view.document = PDFDocument(url: url)
        viewer.attach(view)
        return view
    }

    func updateUIView(_ view: PDFView, context: Context) {
        view.isUserInteractionEnabled = !viewer.signing
    }
}

/// The signing layer over the PDF: finger or Pencil, black ink.
private struct SignatureCanvas: UIViewRepresentable {
    let canvas: PKCanvasView
    func makeUIView(context: Context) -> PKCanvasView { canvas }
    func updateUIView(_ view: PKCanvasView, context: Context) {}
}

/// Takes the keyboard while a Viewer is focused (see `ViewerKey`).
struct ViewerKeyCatcher: UIViewRepresentable {
    let viewer: ViewerController
    let tileID: UUID
    let responders: TileResponders
    let wants: Bool
    let token: Int

    final class Coordinator { var token: UUID?; var tile: UUID?; weak var responders: TileResponders? }
    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> ViewerKeyView {
        let view = ViewerKeyView()
        view.viewer = viewer
        context.coordinator.tile = tileID
        context.coordinator.responders = responders
        context.coordinator.token = responders.register(tileID, claim: { [weak view] in
            guard let view, view.window != nil else { return false }
            return view.becomeFirstResponder()
        }, holds: { [weak view] in view?.isFirstResponder == true })
        return view
    }

    func updateUIView(_ view: ViewerKeyView, context: Context) {
        view.viewer = viewer
        guard wants, !view.isFirstResponder else { return }
        DispatchQueue.main.async { [weak view] in
            guard let view, view.window != nil, !view.isFirstResponder else { return }
            view.becomeFirstResponder()
        }
    }

    static func dismantleUIView(_ view: ViewerKeyView, coordinator: Coordinator) {
        if let tile = coordinator.tile, let token = coordinator.token { coordinator.responders?.unregister(tile, token: token) }
    }
}

final class ViewerKeyView: UIView {
    weak var viewer: ViewerController?
    override var canBecomeFirstResponder: Bool { true }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        var handled = false
        for press in presses {
            guard let key = press.key, let viewer, let media = viewer.media else { continue }
            if let mapped = Self.map(key, media: media), viewer.handle(mapped) { handled = true }
        }
        if !handled { super.pressesBegan(presses, with: event) }
    }

    static func map(_ key: UIKey, media: ViewerMedia) -> ViewerKey? {
        let flags = key.modifierFlags.intersection([.command, .control, .alternate])
        guard flags.isEmpty || flags == .command else { return nil }    // leader chords stay the window manager's
        let shift = key.modifierFlags.contains(.shift)
        return ViewerKey.map(characters: key.charactersIgnoringModifiers.isEmpty ? key.characters : (shift ? key.characters : key.charactersIgnoringModifiers),
                             named: name(key.keyCode), shift: shift, command: flags == .command, media: media)
    }

    static func name(_ code: UIKeyboardHIDUsage) -> String? {
        switch code {
        case .keyboardLeftArrow: return "left"
        case .keyboardRightArrow: return "right"
        case .keyboardUpArrow: return "up"
        case .keyboardDownArrow: return "down"
        case .keyboardSpacebar: return "space"
        case .keyboardEscape: return "escape"
        default: return nil
        }
    }
}
