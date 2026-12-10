import Combine
import PencilKit
import SwiftTerm
import UIKit
import WebKit

/// What the shell shows, read without changing it: window frames, a tile's text, the front screen or another
/// workspace drawn with private tiles blacked out. The control API's `GET /v1/state` and `GET /v1/screen` use it.
@MainActor final class ShellSight: ObservableObject {
    static let shared = ShellSight()

    /// A screen or read request is in flight, or ended under two seconds ago (the bar's look indicator).
    @Published private(set) var looking = false
    private var lookCount = 0
    private var lookOff: DispatchWorkItem?
    private weak var attached: WindowManager?

    static let lookLinger: TimeInterval = 2
    static let snapshotTimeout: TimeInterval = 5

    private init() {}

    /// The tablet's shell is the one described (an external display's manager only when it is the only one).
    func attach(_ wm: WindowManager) {
        if attached == nil || !wm.isExternal { attached = wm }
    }

    var wm: WindowManager? {
        managerForTests ?? DisplayCoordinator.shared.managers.first { !DisplayCoordinator.shared.isExternal($0) } ?? attached
    }
    /// Tests: the shell to read instead of the app's own.
    weak var managerForTests: WindowManager?

    var isLocked: Bool { wm?.lock.isLocked ?? true }
    var documents: URL { wm?.documents ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0] }

    static func defaultTitle(_ kind: TileKind) -> String {
        switch kind {
        case .terminal: return "Terminal"
        case .web: return "Browser"
        case .pencil: return "Sketch"
        case .settings: return "Settings"
        case .remoteDisplay: return "Remote display"
        case .gameStream: return "Game Stream"
        case .notes: return "Notes"
        case .share: return "Share"
        case .files: return "Files"
        case .calculator: return "Calculator"
        case .viewer: return "Viewer"
        }
    }

    /// Where each tile of a workspace sits in the tile area, and its stacking (the shell's own layout rules).
    static func frames(of space: Workspace, active: Int, index: Int, spaces: [Workspace], area: CGRect) -> [UUID: (frame: CGRect, z: Int)] {
        var out: [UUID: (frame: CGRect, z: Int)] = [:]
        if space.isFloating {
            let order = space.floating?.order ?? []
            for (tile, frame) in space.floatingFrames(in: area) { out[tile.id] = (frame, (order.firstIndex(of: tile.id) ?? 0) + 1) }
            for (tile, frame) in space.floatingTiledFrames(in: area) { out[tile.id] = (frame, 0) }
        } else if space.isScrolling {
            for (tile, frame) in space.scrollingFrames(in: area) { out[tile.id] = (frame, 0) }
        } else {
            for (tile, frame) in space.tiledFramesIncludingExpanded(in: area) { out[tile.id] = (frame, 0) }
            for (order, pop) in PopoutLayer.placements(spaces: spaces, active: index, area: area).enumerated() where pop.space == index {
                out[pop.tile.id] = (pop.frame, 20 + order)
            }
        }
        return out
    }

    // MARK: Ops

    func tile(_ id: UUID) -> Tile? {
        guard let wm else { return nil }
        return Self.current(wm: wm, id)
    }

    /// A tile as the shell holds it now (nil when it is gone).
    static func current(wm: WindowManager, _ id: UUID) -> Tile? {
        if wm.desk.scratchpad?.tile.id == id { return wm.desk.scratchpad?.tile }
        return wm.desk.spaces.lazy.compactMap { $0.root?.tiles.first { $0.id == id } }.first
    }

    func looking(_ on: Bool) {
        lookOff?.cancel(); lookOff = nil
        lookCount = max(0, lookCount + (on ? 1 : -1))
        if lookCount > 0 { if !looking { looking = true }; return }
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.lookCount == 0 else { return }
            self.looking = false
        }
        lookOff = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.lookLinger, execute: work)
    }

    func text(of tile: Tile) async -> Result<String, SightError> {
        guard let wm else { return .failure(.notFound) }
        switch tile.kind {
        case .terminal:
            guard let session = DisplayCoordinator.shared.existingTerminal(for: tile.id) else { return .success("") }
            return .success(Self.terminalText(session.view))
        case .web:
            guard let web = wm.webSurfaces.object(forKey: tile.id as NSUUID)?.web else { return .failure(.noText) }
            let text: String? = await Self.withTimeout(Self.snapshotTimeout) { done in
                web.evaluateJavaScript("document.body ? document.body.innerText : ''") { value, _ in done(value as? String ?? "") }
            }
            return text.map { .success($0) } ?? .failure(SightError(message: "timeout"))
        case .notes:
            if let live = wm.notesBuffers.liveText(tile.id) { return .success(live) }
            if let dirty = wm.notesBuffers.dirty[tile.id] { return .success(dirty.content) }
            guard let id = tile.address, !id.isEmpty else { return .success("") }
            return .success((try? String(contentsOf: NotesStore.url(for: id, in: wm.documents), encoding: .utf8)) ?? "")
        case .pencil, .remoteDisplay, .gameStream, .settings, .share, .files, .calculator, .viewer:
            return .failure(.noText)
        }
    }

    /// The terminal's screen as text, one line per row, trailing blanks trimmed.
    static func terminalText(_ view: TerminalView) -> String {
        var lines = view.visibleRowsText(0..<max(0, view.terminalDimensions.rows))
        while lines.last?.trimmingCharacters(in: .whitespaces).isEmpty == true { lines.removeLast() }
        return lines.map { $0.replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression) }.joined(separator: "\n")
    }

    /// Runs a callback-style call, giving up after `seconds` (the hub waits 15 s for an answer).
    static func withTimeout<T>(_ seconds: TimeInterval, _ start: (@escaping (T) -> Void) -> Void) async -> T? {
        await withCheckedContinuation { (continuation: CheckedContinuation<T?, Never>) in
            var done = false
            let finish: (T?) -> Void = { value in
                guard !done else { return }
                done = true
                continuation.resume(returning: value)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { finish(nil) }
            start { value in
                if Thread.isMainThread { finish(value) } else { DispatchQueue.main.async { finish(value) } }
            }
        }
    }

    func screen(_ request: SightScreenRequest) async -> SightScreen? {
        guard let wm else { return nil }
        let index = request.workspace.map { $0 - 1 } ?? wm.desk.active
        guard wm.desk.spaces.indices.contains(index) else { return nil }
        // The picture is masked and encoded off the main thread, so the shell runs meanwhile. A tile made private
        // during that time may be in it unmasked: such a picture is thrown away and taken again with the new masks.
        for _ in 0..<2 {
            let before = Self.privateTileIDs(wm)
            var shot: SightScreen?
            if index == wm.desk.active { shot = await Self.frontShot(wm: wm, request: request) }
            if shot == nil { shot = await Self.composite(wm: wm, index: index, request: request) }
            Self.afterEncodeForTests?()
            guard !wm.lock.isLocked else { return nil }
            guard Self.privateTileIDs(wm).isSubset(of: before) else { continue }
            return shot
        }
        return nil
    }

    var privateTiles: Set<UUID> { wm.map(Self.privateTileIDs) ?? [] }

    /// Every private tile the shell holds now: on any workspace and the scratchpad.
    static func privateTileIDs(_ wm: WindowManager) -> Set<UUID> {
        var out = Set(wm.desk.spaces.flatMap { ($0.root?.tiles ?? []).filter(\.isPrivate).map(\.id) })
        if let pad = wm.desk.scratchpad, pad.tile.isPrivate { out.insert(pad.tile.id) }
        return out
    }

    /// Test seam: runs on the main actor right after a picture's off-main work, before it is checked and sent.
    static var afterEncodeForTests: (@MainActor () -> Void)?

    /// Where the tile area sits in the window: the bar above and the outer gap around it (none in fullscreen).
    static func areaOrigin(_ wm: WindowManager) -> CGPoint {
        if wm.desk.current.isFullscreen { return .zero }
        let gap = ShellGeometry.outerGap
        return CGPoint(x: gap, y: (wm.barHidden || wm.barPosition == .bottom ? 0 : ShellGeometry.waybarHeight) + gap)
    }

    /// Rects (window points) of the private tiles on screen, from the views when they can be found, else the layout.
    /// On the front workspace that is every private tile that can be seen: its own tiles, pinned pop-outs from other
    /// workspaces, the scratchpad, and any private tile whose view is showing in the window.
    static func privateRects(wm: WindowManager, index: Int, in window: UIWindow?) -> [CGRect] {
        let origin = areaOrigin(wm)
        let front = index == wm.desk.active
        var layout: [UUID: CGRect] = [:]
        for (id, place) in frames(of: wm.desk.spaces[index], active: wm.desk.active, index: index, spaces: wm.desk.spaces, area: wm.area) {
            layout[id] = place.frame.offsetBy(dx: origin.x, dy: origin.y)
        }
        var tiles = (wm.desk.spaces[index].root?.tiles ?? []).filter(\.isPrivate)
        if front {
            for pop in PopoutLayer.placements(spaces: wm.desk.spaces, active: index, area: wm.area) where pop.tile.isPrivate {
                if layout[pop.tile.id] == nil { layout[pop.tile.id] = pop.frame.offsetBy(dx: origin.x, dy: origin.y) }
                if !tiles.contains(where: { $0.id == pop.tile.id }) { tiles.append(pop.tile) }
            }
            if let pad = wm.desk.scratchpad, pad.visible, pad.tile.isPrivate {
                layout[pad.tile.id] = Scratchpad.frame(in: wm.area, monocle: pad.monocle).offsetBy(dx: origin.x, dy: origin.y)
                tiles.append(pad.tile)
            }
            // Any other private tile whose view is showing (a layout this list does not know about yet).
            for space in wm.desk.spaces {
                for tile in space.root?.tiles ?? [] where tile.isPrivate && !tiles.contains(where: { $0.id == tile.id }) {
                    if let window, let view = tileView(wm: wm, tile.id), showing(view, in: window) { tiles.append(tile) }
                }
            }
        }
        var out: [CGRect] = []
        for tile in tiles {
            if let window, let view = tileView(wm: wm, tile.id), view.window === window, !front || showing(view, in: window) {
                out.append(view.convert(view.bounds, to: window))
            }
            if let rect = layout[tile.id] { out.append(rect) }
        }
        // A little over, never under: the titlebar and border go too.
        return out.map { $0.insetBy(dx: -6, dy: -34) }.filter { !$0.isEmpty }
    }

    /// The view that shows a tile's content, when it has one.
    static func tileView(wm: WindowManager, _ id: UUID) -> UIView? {
        let surfaces = wm.webSurfaces.object(forKey: id as NSUUID)
        return surfaces?.browserContainer ?? surfaces?.canvas ?? DisplayCoordinator.shared.existingTerminal(for: id)?.view
    }

    /// Whether a view can be seen in the window: in it, not hidden or transparent up its chain, and on screen.
    static func showing(_ view: UIView, in window: UIWindow) -> Bool {
        guard view.window === window else { return false }
        var v: UIView? = view
        while let current = v {
            if current.isHidden || current.alpha < 0.01 { return false }
            v = current.superview
        }
        return view.convert(view.bounds, to: window).intersects(window.bounds)
    }

    private static func encode(_ image: UIImage, _ format: SightScreenRequest.Format) -> Data? {
        format == .png ? image.pngData() : image.jpegData(compressionQuality: SightScreenRequest.jpegQuality)
    }

    private static func renderer(size: CGSize, scale: CGFloat, opaque: Bool = true) -> UIGraphicsImageRenderer {
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = opaque
        return UIGraphicsImageRenderer(size: size, format: format)
    }

    /// The front workspace: what is on the tablet's screen, private tiles blacked out.
    ///
    /// Drawn into a non-opaque image: the system's text-effects window sits above the shell, and drawing it into an
    /// opaque context copied its clear pixels over everything as black (every front shot was black). The image is
    /// then flattened onto black, so jpeg and png look the same.
    /// Only the hierarchy draw runs on the main actor; the flatten onto black, the private masks and the png/jpeg
    /// encode run detached, so a full-scale front shot never holds the main thread for them.
    static func frontShot(wm: WindowManager, request: SightScreenRequest) async -> SightScreen? {
        guard let front = frontDraw(wm: wm, relativeScale: request.scale) else { return nil }
        let format = request.format
        return await Task.detached(priority: .userInitiated) {
            flatten(front.drawn, bounds: front.bounds, scale: front.scale, masks: front.masks, format: format)
        }.value
    }

    /// The front workspace flattened and masked, not encoded (`/v1/screen`), at `relativeScale` of the screen.
    static func frontImage(wm: WindowManager, relativeScale: CGFloat = 1) async -> UIImage? {
        guard let front = frontDraw(wm: wm, relativeScale: relativeScale) else { return nil }
        return await Task.detached(priority: .userInitiated) {
            flattenImage(front.drawn, bounds: front.bounds, scale: front.scale, masks: front.masks)
        }.value
    }

    /// The main-actor half of a front shot: the window stack drawn, and where the private tiles are right now.
    static func frontDraw(wm: WindowManager, relativeScale: CGFloat, systemWindows: Bool = false) -> (drawn: UIImage, bounds: CGRect, scale: CGFloat, masks: [CGRect])? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let window = wm.sceneWindow
        let all = scenes.flatMap(\.windows).filter { !$0.isHidden && $0.alpha > 0 && (systemWindows || !isSystemWindow($0)) }
        guard let base = window.flatMap({ w in all.first { $0 === w } }) ?? all.first(where: { $0.isKeyWindow }) ?? all.first else { return nil }
        let stack = all.filter { $0.windowScene === base.windowScene }.sorted { $0.windowLevel < $1.windowLevel }
        var masks = privateRects(wm: wm, index: wm.desk.active, in: base)
        // A Private tile's notification card stays out of an agent's sight like the tile does.
        if wm.notifications.state.visible.contains(where: \.isPrivate) {
            masks.append(wm.captureOverlayFrames[.toasts] ?? base.bounds)
        }
        let scale = (base.windowScene?.screen.scale ?? 2) * relativeScale
        let bounds = base.bounds
        let drawn = renderer(size: bounds.size, scale: scale, opaque: false).image { _ in
            for w in stack { w.drawHierarchy(in: w.frame, afterScreenUpdates: false) }
        }
        return (drawn, bounds, scale, masks)
    }

    /// Batch B P0-3: UIKit's own keyboard and text-effects windows. Each window drawn is a blocking snapshot on the
    /// main thread, and these hold remote (out-of-process) keyboard content, the slowest kind; with a hardware keyboard
    /// they show nothing an agent needs. Left out of front shots (the proof screenshot still draws them).
    static func isSystemWindow(_ window: UIWindow) -> Bool {
        SightWindowFilter.isSystem(className: NSStringFromClass(type(of: window)))
    }

    /// Onto black with the private rects blacked out.
    nonisolated static func flattenImage(_ drawn: UIImage, bounds: CGRect, scale: CGFloat, masks: [CGRect]) -> UIImage {
        let rendererFormat = UIGraphicsImageRendererFormat()
        rendererFormat.scale = scale
        rendererFormat.opaque = true
        return UIGraphicsImageRenderer(size: bounds.size, format: rendererFormat).image { ctx in
            UIColor.black.setFill(); ctx.fill(bounds)
            drawn.draw(in: bounds)
            UIColor.black.setFill()
            for rect in masks { ctx.fill(rect) }
        }
    }

    /// The front shot's off-main half: onto black, private rects blacked out, encoded.
    nonisolated static func flatten(_ drawn: UIImage, bounds: CGRect, scale: CGFloat, masks: [CGRect],
                                    format: SightScreenRequest.Format) -> SightScreen? {
        let image = flattenImage(drawn, bounds: bounds, scale: scale, masks: masks)
        let data = format == .png ? image.pngData() : image.jpegData(compressionQuality: SightScreenRequest.jpegQuality)
        guard let data, let cg = image.cgImage else { return nil }
        return SightScreen(data: data, composited: false, width: cg.width, height: cg.height)
    }

    /// Another workspace, drawn tile by tile from what each tile holds, without switching to it.
    static func composite(wm: WindowManager, index: Int, request: SightScreenRequest) async -> SightScreen? {
        let scale = (wm.sceneWindow?.windowScene?.screen.scale ?? 2) * request.scale
        guard let image = await compositeImage(wm: wm, index: index, scale: scale) else { return nil }
        guard let data = encode(image, request.format), let cg = image.cgImage else { return nil }
        return SightScreen(data: data, composited: true, width: cg.width, height: cg.height)
    }

    /// Another workspace drawn tile by tile (private tiles black), at `scale` pixels per point; nil when locked.
    static func compositeImage(wm: WindowManager, index: Int, scale: CGFloat) async -> UIImage? {
        let space = wm.desk.spaces[index]
        let origin = areaOrigin(wm)
        let size = CGSize(width: wm.area.maxX + origin.x + ShellGeometry.outerGap, height: wm.area.maxY + origin.y + ShellGeometry.outerGap)
        let frames = frames(of: space, active: wm.desk.active, index: index, spaces: wm.desk.spaces, area: wm.area)
        let ordered = (space.root?.tiles ?? []).compactMap { tile in frames[tile.id].map { (tile, $0.frame.offsetBy(dx: origin.x, dy: origin.y), $0.z) } }
            .sorted { $0.2 < $1.2 }
        var pictures: [UUID: UIImage] = [:]
        for (tile, _, _) in ordered where !tile.isPrivate {
            switch tile.kind {
            case .web:
                guard let web = wm.webSurfaces.object(forKey: tile.id as NSUUID)?.web else { continue }
                let image: UIImage?? = await withTimeout(snapshotTimeout) { done in web.takeSnapshot(with: nil) { image, _ in done(image) } }
                if let image = image ?? nil { pictures[tile.id] = image }
            case .pencil:
                guard let canvas = wm.webSurfaces.object(forKey: tile.id as NSUUID)?.canvas else { continue }
                pictures[tile.id] = canvas.drawing.image(from: canvas.bounds, scale: 1)
            default: break
            }
        }
        var texts: [UUID: String] = [:]
        for (tile, _, _) in ordered where !tile.isPrivate && (tile.kind == .terminal || tile.kind == .notes) {
            if case .success(let text)? = await ShellSight.shared.textForComposite(tile) { texts[tile.id] = text }
        }
        // The awaits above let the shell run: a tile made private (or closed) meanwhile is blacked out, and a
        // shell locked meanwhile gives nothing.
        guard !wm.lock.isLocked else { return nil }
        let privateNow = Set(ordered.map(\.0.id).filter { current(wm: wm, $0)?.isPrivate ?? true })
        let theme = wm.theme
        return renderer(size: size, scale: scale).image { ctx in
            theme.bg.setFill(); ctx.fill(CGRect(origin: .zero, size: size))
            for (tile, rect, _) in ordered {
                if tile.isPrivate || privateNow.contains(tile.id) { UIColor.black.setFill(); ctx.fill(rect.insetBy(dx: -6, dy: -6)); continue }
                theme.bg.setFill(); ctx.fill(rect)
                if let picture = pictures[tile.id] { picture.draw(in: rect) }
                else {
                    let body = texts[tile.id] ?? (wm.tileContexts[tile.id]?.title ?? defaultTitle(tile.kind))
                    let font = UIFont.monospacedSystemFont(ofSize: 11, weight: .regular)
                    let lines = body.split(separator: "\n", omittingEmptySubsequences: false).suffix(Int(rect.height / 13)).joined(separator: "\n")
                    (lines as NSString).draw(in: rect.insetBy(dx: ShellGeometry.terminalPadding, dy: ShellGeometry.terminalPadding),
                                             withAttributes: [.font: font, .foregroundColor: theme.fg])
                }
                theme.fgMuted.setStroke()
                ctx.stroke(rect)
            }
        }
    }

    fileprivate func textForComposite(_ tile: Tile) async -> Result<String, SightError>? { await text(of: tile) }
}

// MARK: Screen Sight (`GET /v1/state`, `GET /v1/screen` on the control API)

extension ShellSight {
    /// The shell as a compositor-style tree: monitors, and each workspace's windows (private titles left out).
    func sightState() -> ControlSightState? {
        guard let wm else { return nil }
        let managers = DisplayCoordinator.shared.managers.isEmpty ? [wm] : DisplayCoordinator.shared.managers
        var monitorOf: [Int: String] = [:]
        let monitors: [ControlSightState.Monitor] = managers.map { m in
            let external = DisplayCoordinator.shared.isExternal(m)
            let name = external ? "external" : "ipad"
            for n in m.visibleSpaces where monitorOf[n] == nil || external { monitorOf[n] = name }
            let window = m.sceneWindow
            let scale = window?.windowScene?.screen.scale ?? 2
            let bounds = window?.bounds ?? .zero
            return .init(name: name, width: Int(bounds.width * scale), height: Int(bounds.height * scale), scale: Int(scale.rounded()),
                         focused: m === wm, workspace: m.desk.active + 1)
        }
        let origin = Self.areaOrigin(wm)
        let focused = wm.currentTile?.id
        let spaces = wm.desk.spaces.enumerated().map { index, space in
            let frames = Self.frames(of: space, active: wm.desk.active, index: index, spaces: wm.desk.spaces, area: wm.area)
            return ControlSightState.Space(id: index + 1, monitor: monitorOf[index] ?? "ipad", windows: (space.root?.tiles ?? []).map { tile in
                var w = ControlSightState.Window(kind: tile.kind.rawValue, title: tile.isPrivate ? "" : (wm.tileContexts[tile.id]?.title ?? Self.defaultTitle(tile.kind)),
                                                 id: tile.id.uuidString, isPrivate: tile.isPrivate)
                w.focused = index == wm.desk.active && tile.id == focused
                w.floating = ControlController.isFloating(space, tile.id)
                w.incognito = tile.isIncognito
                if !tile.isPrivate {
                    if tile.kind == .web, !tile.isIncognito {
                        w.url = wm.webSurfaces.object(forKey: tile.id as NSUUID)?.web?.url?.absoluteString ?? tile.address
                    }
                    w.path = ControlController.path(wm, tile)
                    w.host = ControlController.hostName(wm, tile)
                }
                w.bounds = frames[tile.id].map { $0.frame.offsetBy(dx: origin.x, dy: origin.y) }
                return w
            })
        }
        let setup = ControlSightState.Setup(
            hosts: ControlStateConfig.hosts(wm.config.hosts ?? []),
            webApps: ControlStateConfig.webApps(wm.availableWebApps),
            tuiApps: ControlStateConfig.tuiApps(wm.availableTUIApps),
            guiApps: ControlStateConfig.guiApps(wm.config.guiApps ?? []),
            bar: ControlStateConfig.bar(visible: !wm.barHidden, position: wm.barPosition.rawValue, background: wm.barBackground.rawValue),
            dock: ControlStateConfig.dock(position: DockModel.position(wm.config.dock).rawValue, visibility: DockModel.visibility(wm.config.dock).rawValue))
        return ControlSightState(host: UIDevice.current.name, locked: wm.lock.isLocked, active: wm.desk.active + 1,
                                 monitors: monitors, spaces: spaces, setup: setup)
    }

    /// A workspace's picture, or one window of it, private tiles blacked out. Locked gives no pixels; a tile made
    /// private while the picture was being masked and encoded makes it be taken again with the new masks.
    func sight(_ query: ControlScreenQuery) async -> ControlSightResult {
        guard let wm else { return .unavailable("unavailable") }
        guard !wm.lock.isLocked else { return .locked }
        let hint = Array(1...max(1, wm.desk.spaces.count))
        let index = query.tab.map { $0 - 1 } ?? wm.desk.active
        guard wm.desk.spaces.indices.contains(index) else {
            return .notFound("no workspace \(query.tab ?? 0)", hint: hint)
        }
        looking(true); defer { looking(false) }
        for _ in 0..<2 {
            guard !wm.lock.isLocked, wm.desk.spaces.indices.contains(index) else { return .locked }
            var crop: CGRect?
            if let needle = query.window {
                switch Self.findWindow(wm: wm, index: index, needle) {
                case nil: return .notFound("no window matches \"\(needle)\"", hint: hint)
                case let (tile, rect)?:
                    if tile.isPrivate { return .privateWindow }
                    crop = rect
                }
            }
            let before = Self.privateTileIDs(wm)
            let front = index == wm.desk.active
            let pointScale = wm.sceneWindow?.windowScene?.screen.scale ?? 2
            var image: UIImage?
            if front { image = await Self.frontImage(wm: wm) }
            if image == nil { image = await Self.compositeImage(wm: wm, index: index, scale: pointScale) }
            guard let image else { return wm.lock.isLocked ? .locked : .unavailable("no screen") }
            let encoded = await Task.detached(priority: .userInitiated) { Self.encodeSight(image, crop: crop, query: query) }.value
            Self.afterEncodeForTests?()
            guard !wm.lock.isLocked else { return .locked }
            guard Self.privateTileIDs(wm).isSubset(of: before) else { continue }
            guard let encoded else { return .unavailable("could not encode the picture") }
            let mode: ControlSightResult.Mode = crop != nil ? .window : (front ? .monitor : .workspaceComposite)
            return .image(data: encoded.data, mime: encoded.mime, workspace: index + 1, mode: mode, width: encoded.width, height: encoded.height)
        }
        return .unavailable("a window became private; try again")
    }

    /// The window a `window=` value names on a workspace, and its rect in window points. An exact tile id first, then
    /// a title (public tiles only) or kind containing the text. On the front workspace pinned pop-outs and a shown
    /// scratchpad count too.
    static func findWindow(wm: WindowManager, index: Int, _ needle: String) -> (Tile, CGRect)? {
        let origin = areaOrigin(wm)
        var places: [(Tile, CGRect)] = []
        let frames = frames(of: wm.desk.spaces[index], active: wm.desk.active, index: index, spaces: wm.desk.spaces, area: wm.area)
        for tile in wm.desk.spaces[index].root?.tiles ?? [] {
            if let place = frames[tile.id] { places.append((tile, place.frame.offsetBy(dx: origin.x, dy: origin.y))) }
        }
        if index == wm.desk.active {
            for pop in PopoutLayer.placements(spaces: wm.desk.spaces, active: index, area: wm.area) where !places.contains(where: { $0.0.id == pop.tile.id }) {
                places.append((pop.tile, pop.frame.offsetBy(dx: origin.x, dy: origin.y)))
            }
            if let pad = wm.desk.scratchpad, pad.visible {
                places.append((pad.tile, Scratchpad.frame(in: wm.area, monocle: pad.monocle).offsetBy(dx: origin.x, dy: origin.y)))
            }
        }
        if let exact = places.first(where: { $0.0.id.uuidString.caseInsensitiveCompare(needle) == .orderedSame }) { return exact }
        let lower = needle.lowercased()
        if let titled = places.first(where: { !$0.0.isPrivate && (wm.tileContexts[$0.0.id]?.title ?? defaultTitle($0.0.kind)).lowercased().contains(lower) }) {
            return titled
        }
        let kinds = places.filter { $0.0.kind.rawValue.lowercased().contains(lower) }
        return kinds.first(where: { !$0.0.isPrivate }) ?? kinds.first
    }

    /// Off the main thread: crop to the window, cap the width, and encode (auto: PNG, or JPEG past 700 KB).
    /// The size reported is the picture's before the width cap.
    nonisolated static func encodeSight(_ image: UIImage, crop: CGRect?, query: ControlScreenQuery) -> (data: Data, mime: String, width: Int, height: Int)? {
        guard var cg = image.cgImage else { return nil }
        if let crop {
            let s = image.scale
            let pixels = CGRect(x: crop.minX * s, y: crop.minY * s, width: crop.width * s, height: crop.height * s).integral
                .intersection(CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
            guard !pixels.isEmpty, let cut = cg.cropping(to: pixels) else { return nil }
            cg = cut
        }
        let (width, height) = (cg.width, cg.height)
        let fit = query.fitted(width: width, height: height)
        var out = UIImage(cgImage: cg, scale: 1, orientation: .up)
        if fit.width != width {
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            format.opaque = true
            let size = CGSize(width: fit.width, height: fit.height)
            out = UIGraphicsImageRenderer(size: size, format: format).image { _ in out.draw(in: CGRect(origin: .zero, size: size)) }
        }
        if query.format == .jpeg {
            guard let jpeg = out.jpegData(compressionQuality: ControlScreenQuery.jpegQuality) else { return nil }
            return (jpeg, "image/jpeg", width, height)
        }
        guard let png = out.pngData() else { return nil }
        if query.resolved(pngBytes: png.count) == .jpeg, let jpeg = out.jpegData(compressionQuality: ControlScreenQuery.jpegQuality) {
            return (jpeg, "image/jpeg", width, height)
        }
        return (png, "image/png", width, height)
    }
}
