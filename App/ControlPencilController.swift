import Foundation
import PencilKit
import UIKit

/// Native Apple PencilKit execution for `POST /v1/pencil/draw`.
/// Constructs smooth vector `PKStroke`s, persists atomically to `<documents>/<tileID>.drawing`,
/// and notifies any mounted `PencilSurface` to reload live without write-loops or focus stealing.
@MainActor extension ControlController {
    private static let fallbackWorkspaceArea = CGRect(x: 0, y: 0, width: 1366, height: 1024)

    static func pencilDraw(wm: WindowManager, _ request: PencilDrawRequest) -> ControlReply {
        let effectiveArea = (wm.area.width > 0 && wm.area.height > 0) ? wm.area : fallbackWorkspaceArea
        let style: UIUserInterfaceStyle = wm.theme.isLight ? .light : .dark

        // 1. Resolve target tile(s) and mapped tile-local strokes
        let targets: [(tile: Tile, frame: CGRect, strokes: [PencilMappedStroke])]

        if let targetID = request.id {
            guard let found = findTileWithFrame(wm: wm, id: targetID, area: effectiveArea) else {
                return .fail(404, "no tile \(targetID.uuidString)")
            }
            guard found.tile.kind == .pencil else {
                return .fail(422, "tile \(targetID.uuidString) is not a sketchpad")
            }
            let liveSize = wm.webSurfaces.object(forKey: found.tile.id as NSUUID)?.canvas?.bounds.size
            let canvasSize: CGSize
            if let liveSize, liveSize.width > 1, liveSize.height > 1 {
                canvasSize = liveSize
            } else {
                canvasSize = PencilTilePlacement.canvasRect(for: found.frame, showsHeader: wm.showsHeaders).size
            }
            let mapped = PencilWorkspaceMapper.mapToSingleTile(
                strokes: request.strokes,
                canvasSize: canvasSize,
                normalized: request.normalized
            )
            targets = [(found.tile, found.frame, mapped)]
        } else if let wsNum = request.workspace {
            let spaceIndex = wsNum - 1
            guard wm.desk.spaces.indices.contains(spaceIndex) else {
                return .fail(400, "workspace must be 1 to 9")
            }
            let space = wm.desk.spaces[spaceIndex]
            let frames = ShellSight.frames(of: space, active: wm.desk.active, index: spaceIndex, spaces: wm.desk.spaces, area: effectiveArea)
            let pencilTiles = (space.root?.tiles ?? []).filter { $0.kind == .pencil }
            guard !pencilTiles.isEmpty else {
                return .fail(404, "no sketchpad tiles on workspace \(wsNum)")
            }
            var placements: [PencilTilePlacement] = []
            placements.reserveCapacity(pencilTiles.count)
            for tile in pencilTiles {
                let tileFrame = frames[tile.id]?.frame ?? effectiveArea
                let canvasRect = PencilTilePlacement.canvasRect(for: tileFrame, showsHeader: wm.showsHeaders)
                placements.append(PencilTilePlacement(id: tile.id, tileFrame: tileFrame, canvasRect: canvasRect))
            }
            let mappedByTile = PencilWorkspaceMapper.mapToWorkspace(
                strokes: request.strokes,
                workspaceRect: effectiveArea,
                tiles: placements,
                normalized: request.normalized
            )
            targets = pencilTiles.enumerated().map { idx, tile in
                (tile, placements[idx].tileFrame, mappedByTile[tile.id] ?? [])
            }
        } else {
            guard let tile = wm.currentTile else {
                return .fail(404, "no focused tile")
            }
            guard tile.kind == .pencil else {
                return .fail(422, "focused tile is not a sketchpad")
            }
            let found = findTileWithFrame(wm: wm, id: tile.id, area: effectiveArea)
            let tileFrame = found?.frame ?? effectiveArea
            let liveSize = wm.webSurfaces.object(forKey: tile.id as NSUUID)?.canvas?.bounds.size
            let canvasSize: CGSize
            if let liveSize, liveSize.width > 1, liveSize.height > 1 {
                canvasSize = liveSize
            } else {
                canvasSize = PencilTilePlacement.canvasRect(for: tileFrame, showsHeader: wm.showsHeaders).size
            }
            let mapped = PencilWorkspaceMapper.mapToSingleTile(
                strokes: request.strokes,
                canvasSize: canvasSize,
                normalized: request.normalized
            )
            targets = [(tile, tileFrame, mapped)]
        }

        // 2. Materialize native PKStrokes, persist atomically, and live-reload any mounted PencilSurface
        var tilesUpdated = 0
        var totalStrokesAdded = 0
        var tileReports: [[String: Any]] = []
        tileReports.reserveCapacity(targets.count)
        func round1(_ v: CGFloat) -> Double { (Double(v) * 10).rounded() / 10 }

        for entry in targets {
            let fileURL = wm.documents.appendingPathComponent(entry.tile.id.uuidString + ".drawing")
            let shouldTouch = request.clear || !entry.strokes.isEmpty

            var drawing: PKDrawing
            if request.clear {
                drawing = PKDrawing()
            } else if FileManager.default.fileExists(atPath: fileURL.path),
                      let data = try? Data(contentsOf: fileURL),
                      let existing = try? PKDrawing(data: data) {
                drawing = existing
            } else if let liveCanvas = wm.webSurfaces.object(forKey: entry.tile.id as NSUUID)?.canvas {
                drawing = liveCanvas.drawing
            } else {
                drawing = PKDrawing()
            }

            if !entry.strokes.isEmpty {
                let newPKStrokes = entry.strokes.compactMap { spec in
                    makePKStroke(spec, defaultColor: wm.theme.fg, style: style)
                }
                if !newPKStrokes.isEmpty {
                    drawing.strokes.append(contentsOf: newPKStrokes)
                    totalStrokesAdded += newPKStrokes.count
                }
            }

            if shouldTouch {
                do {
                    try drawing.dataRepresentation().write(to: fileURL, options: [.atomic, .completeFileProtection])
                } catch {
                    return .fail(500, "could not save sketch \(entry.tile.id.uuidString): \(error.localizedDescription)")
                }
                tilesUpdated += 1
                NotificationCenter.default.post(name: PencilDrawRequest.reloadNotification, object: entry.tile.id)
            }

            tileReports.append([
                "id": entry.tile.id.uuidString,
                "strokes": drawing.strokes.count,
                "frame": [
                    "x": round1(entry.frame.minX),
                    "y": round1(entry.frame.minY),
                    "w": round1(entry.frame.width),
                    "h": round1(entry.frame.height)
                ]
            ])
        }

        if tilesUpdated > 0, let bgWS = backgroundWorkspaceIndex(wm: wm, request) {
            wm.recordBackgroundWorkspaceActivity(workspaceIndex: bgWS, label: "Sketchpad")
            let motionStrokes: [(points: [CGPoint], colorHex: String?)] = request.strokes.compactMap { s in
                guard s.points.count >= 2 else { return nil }
                if request.normalized {
                    return (points: s.points, colorHex: s.color)
                }
                let w = max(1.0, effectiveArea.width)
                let h = max(1.0, effectiveArea.height)
                let norm = s.points.map { pt in
                    CGPoint(x: (pt.x - effectiveArea.minX) / w, y: (pt.y - effectiveArea.minY) / h)
                }
                return (points: norm, colorHex: s.color)
            }
            if !motionStrokes.isEmpty {
                wm.recordAgentPeekStrokes(workspaceIndex: bgWS, strokes: motionStrokes)
            }
        }

        return .ok([
            "tilesUpdated": tilesUpdated,
            "strokesAdded": totalStrokesAdded,
            "tiles": tileReports
        ])
    }

    /// Returns the 0-based workspace index when a pencil draw targets a non-active workspace, else `nil`.
    static func backgroundWorkspaceIndex(wm: WindowManager, _ request: PencilDrawRequest) -> Int? {
        if let id = request.id {
            if let idx = wm.desk.spaces.firstIndex(where: { $0.root?.tiles.contains(where: { $0.id == id }) == true }),
               idx != wm.desk.active {
                return idx
            }
            return nil
        }
        if let ws = request.workspace {
            let idx = ws - 1
            return (wm.desk.spaces.indices.contains(idx) && idx != wm.desk.active) ? idx : nil
        }
        return nil
    }

    /// Returns true if a pencil draw request targets ONLY a background workspace (never disturbing active seat).
    static func isBackgroundPencilRequest(wm: WindowManager, _ request: PencilDrawRequest) -> Bool {
        backgroundWorkspaceIndex(wm: wm, request) != nil
    }

    private static func findTileWithFrame(wm: WindowManager, id: UUID, area: CGRect) -> (tile: Tile, frame: CGRect)? {
        if let pad = wm.desk.scratchpad, pad.tile.id == id {
            return (pad.tile, Scratchpad.frame(in: area, monocle: pad.monocle))
        }
        for (idx, space) in wm.desk.spaces.enumerated() {
            if let tile = space.root?.tiles.first(where: { $0.id == id }) {
                let frames = ShellSight.frames(of: space, active: wm.desk.active, index: idx, spaces: wm.desk.spaces, area: area)
                return (tile, frames[id]?.frame ?? area)
            }
        }
        return nil
    }

    private static func makePKStroke(_ spec: PencilMappedStroke, defaultColor: UIColor, style: UIUserInterfaceStyle) -> PKStroke? {
        guard spec.points.count >= 2 else { return nil }
        let inkType: PKInk.InkType
        switch spec.tool {
        case .pen, .monoline: inkType = .monoline
        case .marker: inkType = .marker
        case .pencil: inkType = .pencil
        }

        let targetColor: UIColor
        if let hex = spec.color, let rgba = PencilRGBA.parseHex(hex) {
            targetColor = UIColor(red: rgba.r, green: rgba.g, blue: rgba.b, alpha: rgba.a)
        } else {
            targetColor = defaultColor
        }
        // PencilKit stores ink colors in light appearance space and adapts automatically for dark canvases.
        let storedColor = PKInkingTool.convertColor(targetColor, from: style, to: .light)
        let ink = PKInk(inkType, color: storedColor)

        let w = CGFloat(min(PencilDrawRequest.maxWidth, max(PencilDrawRequest.minWidth, spec.width)))
        let size = CGSize(width: w, height: w)
        let creationDate = Date()

        // Preserve sharp corners cleanly; only subdivide long straight segments (> 32 pt) at ~20 pt intervals.
        var sampled = PencilStrokeResampler.resamplePreservingCorners(spec.points)
        if sampled.count < 2 {
            let p0 = spec.points[0]
            sampled = [p0, CGPoint(x: p0.x + PencilDrawRequest.dotDelta, y: p0.y)]
        }

        var controlPoints: [PKStrokePoint] = []
        controlPoints.reserveCapacity(sampled.count)
        for (i, pt) in sampled.enumerated() {
            controlPoints.append(PKStrokePoint(
                location: pt,
                timeOffset: Double(i) * 0.008,
                size: size,
                opacity: 1.0,
                force: 1.0,
                azimuth: 0.0,
                altitude: .pi / 2.0
            ))
        }
        let path = PKStrokePath(controlPoints: controlPoints, creationDate: creationDate)
        return PKStroke(ink: ink, path: path)
    }
}
