import CoreGraphics
import Foundation

// MARK: - Programmatic Apple PencilKit Sketchpad Model & Workspace Geometry Mapper (Pure Foundation + CoreGraphics)

/// PencilKit ink tool supported by `POST /v1/pencil/draw`.
enum PencilToolKind: String, CaseIterable, Equatable, Sendable {
    case pen
    case monoline
    case marker
    case pencil

    static func parse(_ raw: String) -> PencilToolKind? {
        PencilToolKind(rawValue: raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }
}

/// Validated RGBA color parsed from `#RGB`, `#RRGGBB`, or `#RRGGBBAA` hex strings.
struct PencilRGBA: Equatable, Sendable {
    var r: CGFloat
    var g: CGFloat
    var b: CGFloat
    var a: CGFloat

    static func parseHex(_ raw: String) -> PencilRGBA? {
        var hex = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if hex.hasPrefix("#") { hex.removeFirst() }
        guard !hex.isEmpty, hex.unicodeScalars.allSatisfy({
            (0x30...0x39).contains($0.value) || (0x41...0x46).contains($0.value) || (0x61...0x66).contains($0.value)
        }) else { return nil }

        let chars = Array(hex)
        func byte(_ h: Character, _ l: Character) -> CGFloat? {
            guard let v = UInt8(String([h, l]), radix: 16) else { return nil }
            return CGFloat(v) / 255.0
        }
        switch chars.count {
        case 3:
            guard let r = byte(chars[0], chars[0]),
                  let g = byte(chars[1], chars[1]),
                  let b = byte(chars[2], chars[2]) else { return nil }
            return PencilRGBA(r: r, g: g, b: b, a: 1.0)
        case 6:
            guard let r = byte(chars[0], chars[1]),
                  let g = byte(chars[2], chars[3]),
                  let b = byte(chars[4], chars[5]) else { return nil }
            return PencilRGBA(r: r, g: g, b: b, a: 1.0)
        case 8:
            guard let r = byte(chars[0], chars[1]),
                  let g = byte(chars[2], chars[3]),
                  let b = byte(chars[4], chars[5]),
                  let a = byte(chars[6], chars[7]) else { return nil }
            return PencilRGBA(r: r, g: g, b: b, a: a)
        default:
            return nil
        }
    }
}

/// One vector stroke specification in `POST /v1/pencil/draw`.
struct PencilStrokeSpec: Equatable, Sendable {
    /// Optional hex color (`#RRGGBB` / `#RRGGBBAA`); `nil` uses the active theme foreground.
    var color: String?
    /// Clamped stroke width in points (`1...64`, default `6`).
    var width: Double
    var tool: PencilToolKind
    /// Ordered polyline points in points or normalized `0...1` coordinates (guaranteed >= 2 points).
    var points: [CGPoint]
}

/// Validated `POST /v1/pencil/draw` request.
struct PencilDrawRequest: Equatable, Sendable {
    static let maxStrokes = 256
    static let maxTotalPoints = 4096
    static let minWidth: Double = 1.0
    static let maxWidth: Double = 64.0
    static let defaultWidth: Double = 6.0
    static let dotDelta: CGFloat = 0.5
    static let reloadNotification = Notification.Name("opad.pencilDrawingReload")

    var id: UUID?
    var workspace: Int?
    var clear: Bool
    var normalized: Bool
    var strokes: [PencilStrokeSpec]

    static func parse(_ object: [String: Any]) -> Result<PencilDrawRequest, ControlAction.Bad> {
        let tileID: UUID?
        if let rawID = object["id"] {
            guard let str = rawID as? String else {
                return .failure(.init(message: "id must be a UUID string"))
            }
            let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                tileID = nil
            } else {
                guard let parsed = UUID(uuidString: trimmed) else {
                    return .failure(.init(message: "id must be a valid UUID"))
                }
                tileID = parsed
            }
        } else {
            tileID = nil
        }

        let workspace: Int?
        if let rawWS = object["workspace"] {
            guard let n = ControlJSONType.strictInt(rawWS), (1...9).contains(n) else {
                return .failure(.init(message: "workspace must be an integer from 1 to 9"))
            }
            workspace = n
        } else {
            workspace = nil
        }

        let clear: Bool
        if let rawClear = object["clear"] {
            guard let b = ControlJSONType.strictBool(rawClear) else {
                return .failure(.init(message: "clear must be a boolean"))
            }
            clear = b
        } else {
            clear = false
        }

        let normalized: Bool
        if let rawNorm = object["normalized"] {
            guard let b = ControlJSONType.strictBool(rawNorm) else {
                return .failure(.init(message: "normalized must be a boolean"))
            }
            normalized = b
        } else {
            normalized = false
        }

        var parsedStrokes: [PencilStrokeSpec] = []
        if let rawStrokes = object["strokes"] {
            guard let arr = rawStrokes as? [[String: Any]] else {
                return .failure(.init(message: "strokes must be an array of stroke objects"))
            }
            guard arr.count <= maxStrokes else {
                return .failure(.init(message: "strokes may contain at most \(maxStrokes) items"))
            }
            var totalPoints = 0
            for (idx, item) in arr.enumerated() {
                let color: String?
                if let rawColor = item["color"] {
                    guard let s = rawColor as? String else {
                        return .failure(.init(message: "stroke \(idx): color must be a hex string"))
                    }
                    let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
                    if trimmed.isEmpty {
                        color = nil
                    } else {
                        guard PencilRGBA.parseHex(trimmed) != nil else {
                            return .failure(.init(message: "stroke \(idx): invalid hex color \(trimmed)"))
                        }
                        color = trimmed.hasPrefix("#") ? trimmed : "#" + trimmed
                    }
                } else {
                    color = nil
                }

                let width: Double
                if let rawWidth = item["width"] {
                    guard let w = ControlJSONType.strictDouble(rawWidth), w.isFinite, w > 0 else {
                        return .failure(.init(message: "stroke \(idx): width must be a positive number"))
                    }
                    width = min(maxWidth, max(minWidth, w))
                } else {
                    width = defaultWidth
                }

                let tool: PencilToolKind
                if let rawTool = item["tool"] {
                    guard let s = rawTool as? String, let parsed = PencilToolKind.parse(s) else {
                        return .failure(.init(message: "stroke \(idx): tool must be pen, monoline, marker, or pencil"))
                    }
                    tool = parsed
                } else {
                    tool = .pen
                }

                guard let rawPts = item["points"] as? [Any], !rawPts.isEmpty else {
                    return .failure(.init(message: "stroke \(idx): points must be a non-empty array of [x, y] pairs"))
                }
                var pts: [CGPoint] = []
                pts.reserveCapacity(max(2, rawPts.count))
                for (pIdx, entry) in rawPts.enumerated() {
                    guard let pair = entry as? [Any], pair.count == 2,
                          let x = ControlJSONType.strictDouble(pair[0]),
                          let y = ControlJSONType.strictDouble(pair[1]),
                          x.isFinite, y.isFinite else {
                        return .failure(.init(message: "stroke \(idx) point \(pIdx): expected [x, y] finite numbers"))
                    }
                    pts.append(CGPoint(x: x, y: y))
                }
                if pts.count == 1 {
                    let p0 = pts[0]
                    // Synthesize a tiny dot segment (scaled appropriately for normalized vs points).
                    let delta: CGFloat = normalized ? 0.001 : dotDelta
                    pts.append(CGPoint(x: p0.x + delta, y: p0.y))
                }
                totalPoints += pts.count
                guard totalPoints <= maxTotalPoints else {
                    return .failure(.init(message: "strokes exceed maximum of \(maxTotalPoints) total points"))
                }
                parsedStrokes.append(PencilStrokeSpec(color: color, width: width, tool: tool, points: pts))
            }
        }

        if parsedStrokes.isEmpty && !clear {
            return .failure(.init(message: "strokes is required unless clear is true"))
        }

        return .success(PencilDrawRequest(
            id: tileID,
            workspace: workspace,
            clear: clear,
            normalized: normalized,
            strokes: parsedStrokes
        ))
    }
}

/// One `.pencil` tile's frame and drawable canvas rect inside a workspace's coordinate space.
struct PencilTilePlacement: Equatable, Sendable {
    static let defaultHeaderHeight: CGFloat = 22

    var id: UUID
    var tileFrame: CGRect
    var canvasRect: CGRect

    static func canvasRect(
        for tileFrame: CGRect,
        showsHeader: Bool,
        headerHeight: CGFloat = defaultHeaderHeight,
        bottomToolbarHeight: CGFloat = 0
    ) -> CGRect {
        let topInset = showsHeader ? headerHeight : 0
        let h = max(1, tileFrame.height - topInset - bottomToolbarHeight)
        return CGRect(x: tileFrame.minX, y: tileFrame.minY + topInset, width: max(1, tileFrame.width), height: h)
    }
}

/// A tile-local stroke ready to materialize into a native `PKStroke`.
struct PencilMappedStroke: Equatable, Sendable {
    var color: String?
    var width: Double
    var tool: PencilToolKind
    var points: [CGPoint]
}

/// Pure Foundation + CoreGraphics Liang-Barsky stroke clipper and workspace-spanning coordinate mapper.
enum PencilWorkspaceMapper {
    private static let joinEpsilon: CGFloat = 1e-3

    /// Exact Liang-Barsky clipping of line segment `p0 -> p1` against axis-aligned `rect`.
    /// Returns clipped `(start, end)` in workspace coordinates, or `nil` if the segment misses `rect`.
    static func clipSegment(_ p0: CGPoint, _ p1: CGPoint, to rect: CGRect) -> (CGPoint, CGPoint)? {
        guard !rect.isNull, rect.width > 0, rect.height > 0 else { return nil }
        let dx = p1.x - p0.x
        let dy = p1.y - p0.y

        // Degenerate zero-length point
        if abs(dx) < 1e-9 && abs(dy) < 1e-9 {
            let inside = p0.x >= rect.minX && p0.x <= rect.maxX && p0.y >= rect.minY && p0.y <= rect.maxY
            return inside ? (p0, p1) : nil
        }

        var t0: CGFloat = 0.0
        var t1: CGFloat = 1.0

        func clipEdge(_ p: CGFloat, _ q: CGFloat) -> Bool {
            if abs(p) < 1e-12 {
                return q >= 0
            }
            let r = q / p
            if p < 0 {
                if r > t1 { return false }
                if r > t0 { t0 = r }
            } else {
                if r < t0 { return false }
                if r < t1 { t1 = r }
            }
            return true
        }

        guard clipEdge(-dx, p0.x - rect.minX),
              clipEdge(dx, rect.maxX - p0.x),
              clipEdge(-dy, p0.y - rect.minY),
              clipEdge(dy, rect.maxY - p0.y) else {
            return nil
        }

        let c0 = CGPoint(x: p0.x + t0 * dx, y: p0.y + t0 * dy)
        let c1 = CGPoint(x: p0.x + t1 * dx, y: p0.y + t1 * dy)
        return (c0, c1)
    }

    /// Clips a workspace-space polyline to `rect`, grouping contiguous inside segments into smooth
    /// sub-polylines and translating every coordinate into tile-local space `(x - rect.minX, y - rect.minY)`.
    static func clipPolyline(_ points: [CGPoint], to rect: CGRect) -> [[CGPoint]] {
        guard points.count >= 2 else { return [] }
        var chains: [[CGPoint]] = []
        var current: [CGPoint] = []

        func toLocal(_ p: CGPoint) -> CGPoint {
            CGPoint(
                x: min(max(0, p.x - rect.minX), rect.width),
                y: min(max(0, p.y - rect.minY), rect.height)
            )
        }

        func flush() {
            if current.count >= 2 {
                chains.append(current)
            } else if current.count == 1 {
                let p = current[0]
                let p2 = CGPoint(x: min(rect.width, p.x + PencilDrawRequest.dotDelta), y: p.y)
                chains.append([p, p2])
            }
            current.removeAll(keepingCapacity: true)
        }

        for i in 0..<(points.count - 1) {
            let a = points[i]
            let b = points[i + 1]
            guard let (ca, cb) = clipSegment(a, b, to: rect) else {
                flush()
                continue
            }
            let la = toLocal(ca)
            let lb = toLocal(cb)
            if let last = current.last {
                if hypot(last.x - la.x, last.y - la.y) <= joinEpsilon {
                    if hypot(last.x - lb.x, last.y - lb.y) > 1e-6 {
                        current.append(lb)
                    }
                } else {
                    flush()
                    current = [la, lb]
                }
            } else {
                current = [la, lb]
            }
        }
        flush()
        return chains
    }

    /// Maps workspace-space strokes across all `.pencil` tiles on a workspace, clipping every stroke cleanly
    /// against each tile's `canvasRect` so continuous curves span seamlessly across tile borders.
    static func mapToWorkspace(
        strokes: [PencilStrokeSpec],
        workspaceRect: CGRect,
        tiles: [PencilTilePlacement],
        normalized: Bool
    ) -> [UUID: [PencilMappedStroke]] {
        var result: [UUID: [PencilMappedStroke]] = [:]
        for tile in tiles {
            result[tile.id] = []
        }
        guard workspaceRect.width > 0, workspaceRect.height > 0, !tiles.isEmpty else {
            return result
        }

        for stroke in strokes {
            let wsPoints: [CGPoint] = stroke.points.map { p in
                if normalized {
                    return CGPoint(
                        x: workspaceRect.minX + p.x * workspaceRect.width,
                        y: workspaceRect.minY + p.y * workspaceRect.height
                    )
                }
                return CGPoint(x: workspaceRect.minX + p.x, y: workspaceRect.minY + p.y)
            }
            for tile in tiles {
                let localChains = clipPolyline(wsPoints, to: tile.canvasRect)
                for chain in localChains {
                    result[tile.id, default: []].append(PencilMappedStroke(
                        color: stroke.color,
                        width: stroke.width,
                        tool: stroke.tool,
                        points: chain
                    ))
                }
            }
        }
        return result
    }

    /// Maps strokes for a single `.pencil` tile (`normalized` scales `0...1` to `canvasSize`).
    static func mapToSingleTile(
        strokes: [PencilStrokeSpec],
        canvasSize: CGSize,
        normalized: Bool
    ) -> [PencilMappedStroke] {
        let w = max(1, canvasSize.width)
        let h = max(1, canvasSize.height)
        return strokes.map { stroke in
            let pts: [CGPoint] = stroke.points.map { p in
                normalized ? CGPoint(x: p.x * w, y: p.y * h) : p
            }
            return PencilMappedStroke(color: stroke.color, width: stroke.width, tool: stroke.tool, points: pts)
        }
    }
}


/// Corner-preserving stroke polyline resampling for PencilKit vector ink.
/// Short segments (`<= threshold`) keep exact vertices with zero corner oversampling;
/// only long straight segments (`> threshold`) subdivide at ~`step` pt spacing (16..24 pt)
/// so spline interpolation stays razor-sharp without calligraphic caterpillar beading.
enum PencilStrokeResampler {
    static let defaultThreshold: CGFloat = 32.0
    static let defaultStep: CGFloat = 20.0
    static let maxSegmentSubdivisions = 24

    static func resamplePreservingCorners(
        _ points: [CGPoint],
        threshold: CGFloat = defaultThreshold,
        step: CGFloat = defaultStep
    ) -> [CGPoint] {
        guard !points.isEmpty else { return [] }
        let safeThreshold = max(1.0, threshold)
        let safeStep = max(1.0, step)
        var out: [CGPoint] = []
        out.reserveCapacity(points.count * 2)
        for pt in points {
            if let prev = out.last {
                let dx = pt.x - prev.x
                let dy = pt.y - prev.y
                let dist = hypot(dx, dy)
                if dist > safeThreshold {
                    let steps = min(maxSegmentSubdivisions, max(2, Int(ceil(dist / safeStep))))
                    for s in 1...steps {
                        let t = CGFloat(s) / CGFloat(steps)
                        out.append(CGPoint(x: prev.x + dx * t, y: prev.y + dy * t))
                    }
                    continue
                }
            }
            out.append(pt)
        }
        return out
    }
}
