import CoreGraphics
import Foundation
import XCTest

final class ControlPencilTests: XCTestCase {
    func testPencilDrawRequestParsingAndValidation() throws {
        // 1. Single-tile mode with hex colors, width clamping, tool parsing, and 1-point dot synthesis
        let tileID = UUID()
        let singleBody: [String: Any] = [
            "id": tileID.uuidString,
            "clear": true,
            "normalized": false,
            "strokes": [
                ["color": "#89b4fa", "width": 120.0, "tool": "marker", "points": [[10, 20], [50, 60]]],
                ["color": "fff", "width": 0.2, "tool": "pencil", "points": [[15, 25]]]
            ]
        ]
        let parsed = try PencilDrawRequest.parse(singleBody).get()
        XCTAssertEqual(parsed.id, tileID)
        XCTAssertNil(parsed.workspace)
        XCTAssertTrue(parsed.clear)
        XCTAssertFalse(parsed.normalized)
        XCTAssertEqual(parsed.strokes.count, 2)
        XCTAssertEqual(parsed.strokes[0].color, "#89b4fa")
        XCTAssertEqual(parsed.strokes[0].width, PencilDrawRequest.maxWidth)
        XCTAssertEqual(parsed.strokes[0].tool, .marker)
        XCTAssertEqual(parsed.strokes[0].points.count, 2)
        XCTAssertEqual(parsed.strokes[1].color, "#fff")
        XCTAssertEqual(parsed.strokes[1].width, PencilDrawRequest.minWidth)
        XCTAssertEqual(parsed.strokes[1].tool, .pencil)
        XCTAssertEqual(parsed.strokes[1].points.count, 2, "1-point stroke must synthesize a dot segment")

        // 2. Workspace-spanning normalized mode via ControlAction.parse(.pencilDraw)
        let wsJSON = ##"{"workspace":2,"normalized":true,"strokes":[{"color":"#a6e3a1ff","width":6,"points":[[0.1,0.2],[0.9,0.8]]}]}"##
        let action = try ControlAction.parse(.pencilDraw, method: "POST", query: "", body: Data(wsJSON.utf8)).get()
        guard case .pencilDraw(let wsReq) = action else {
            return XCTFail("Expected .pencilDraw action")
        }
        XCTAssertNil(wsReq.id)
        XCTAssertEqual(wsReq.workspace, 2)
        XCTAssertTrue(wsReq.normalized)
        XCTAssertEqual(wsReq.strokes.count, 1)

        // 3. Clear-only request (empty strokes allowed when clear == true)
        let clearOnly = try PencilDrawRequest.parse(["workspace": 2, "clear": true, "strokes": []]).get()
        XCTAssertTrue(clearOnly.clear)
        XCTAssertTrue(clearOnly.strokes.isEmpty)

        // 4. Rejections: empty strokes without clear, invalid hex, bad tool, bad workspace, bad UUID, bad points
        let badPayloads: [[String: Any]] = [
            ["workspace": 2],
            ["workspace": 2, "strokes": []],
            ["workspace": 10, "clear": true],
            ["id": "not-a-uuid", "clear": true],
            ["workspace": 2, "strokes": [["color": "#zzzzzz", "points": [[0, 0], [1, 1]]]]],
            ["workspace": 2, "strokes": [["tool": "airbrush", "points": [[0, 0], [1, 1]]]]],
            ["workspace": 2, "strokes": [["points": []]]],
            ["workspace": 2, "strokes": [["points": [[1]]]]],
            ["workspace": 2, "strokes": [["width": -5, "points": [[0, 0], [1, 1]]]]]
        ]
        for (i, bad) in badPayloads.enumerated() {
            if case .success = PencilDrawRequest.parse(bad) {
                XCTFail("Expected bad payload #\(i) to fail: \(bad)")
            }
        }

        // 5. Route alias /v1/open and /v1/what?tiles=1&workspace=2
        XCTAssertEqual(ControlRoute.find("/v1/pencil/draw"), .pencilDraw)
        XCTAssertEqual(ControlRoute.find("/v1/open"), .tileOpen)
        let whatAction = try ControlAction.parse(.what, method: "GET", query: "tiles=1&workspace=2", body: Data()).get()
        XCTAssertEqual(whatAction, .what(includeTiles: true, workspace: 2))
        if case .success = ControlAction.parse(.what, method: "GET", query: "workspace=12", body: Data()) {
            XCTFail("Expected out-of-range workspace query on /v1/what to fail")
        }
    }

    func testWorkspaceMapperSplitsContinuousLogoAcrossSevenTileBSPLayoutWithExactSeams() throws {
        // Build a real 7-tile BSP workspace layout on a 1366x1000 stage (same geometry as iPad Pro 13"!)
        let stage = CGRect(x: 0, y: 0, width: 1366, height: 1000)
        var space = Workspace()
        for _ in 0..<7 {
            let t = Tile(kind: .pencil)
            if !space.add(t, in: stage) {
                // Mirror WindowManager.placeSilently fallback: split largest leaf
                let largest = space.tiledFrames(in: stage).max { ($0.1.width * $0.1.height) < ($1.1.width * $1.1.height) }
                space.focus = largest?.0.id
                XCTAssertTrue(space.add(t, in: stage))
            }
        }
        let tiled = space.tiledFrames(in: stage)
        XCTAssertEqual(tiled.count, 7)

        let placements = tiled.map { (tile, frame) in
            PencilTilePlacement(
                id: tile.id,
                tileFrame: frame,
                canvasRect: PencilTilePlacement.canvasRect(for: frame, showsHeader: true)
            )
        }

        // Continuous Omarchy-style multi-stroke ring + diagonals passing across ALL 7 tiles in normalized [0..1]
        var ringPoints: [CGPoint] = []
        for i in 0...64 {
            let theta = (Double(i) / 64.0) * 2.0 * Double.pi
            ringPoints.append(CGPoint(x: 0.5 + 0.42 * cos(theta), y: 0.5 + 0.42 * sin(theta)))
        }
        let strokes = [
            PencilStrokeSpec(color: "#89b4fa", width: 8, tool: .pen, points: ringPoints),
            PencilStrokeSpec(color: "#a6e3a1", width: 6, tool: .pen, points: [CGPoint(x: 0.05, y: 0.05), CGPoint(x: 0.95, y: 0.95)]),
            PencilStrokeSpec(color: "#f9e2af", width: 6, tool: .pen, points: [CGPoint(x: 0.95, y: 0.05), CGPoint(x: 0.05, y: 0.95)])
        ]

        let mapped = PencilWorkspaceMapper.mapToWorkspace(
            strokes: strokes,
            workspaceRect: stage,
            tiles: placements,
            normalized: true
        )

        // 1. Every tile intersected by the ring/diagonals receives valid clipped tile-local strokes with ZERO overshoot
        var nonEmptyTiles = 0
        for p in placements {
            let tileStrokes = try XCTUnwrap(mapped[p.id])
            if !tileStrokes.isEmpty { nonEmptyTiles += 1 }
            for s in tileStrokes {
                XCTAssertGreaterThanOrEqual(s.points.count, 2)
                for pt in s.points {
                    XCTAssertGreaterThanOrEqual(pt.x, -0.001, "x underflow in tile \(p.id)")
                    XCTAssertLessThanOrEqual(pt.x, p.canvasRect.width + 0.001, "x overshoot in tile \(p.id)")
                    XCTAssertGreaterThanOrEqual(pt.y, -0.001, "y underflow in tile \(p.id)")
                    XCTAssertLessThanOrEqual(pt.y, p.canvasRect.height + 0.001, "y overshoot in tile \(p.id)")
                }
            }
        }
        XCTAssertGreaterThanOrEqual(nonEmptyTiles, 6, "Logo ring + X diagonals must span across the tiled BSP grid (hit \(nonEmptyTiles)/7)")

        // 2. Exact seam continuity test across two adjacent side-by-side tiles separated by 0 gap
        let leftTile = PencilTilePlacement(
            id: UUID(),
            tileFrame: CGRect(x: 0, y: 0, width: 500, height: 400),
            canvasRect: CGRect(x: 0, y: 22, width: 500, height: 378)
        )
        let rightTile = PencilTilePlacement(
            id: UUID(),
            tileFrame: CGRect(x: 500, y: 0, width: 500, height: 400),
            canvasRect: CGRect(x: 500, y: 22, width: 500, height: 378)
        )
        let horizontal = PencilStrokeSpec(color: "#ffffff", width: 5, tool: .pen, points: [CGPoint(x: 100, y: 200), CGPoint(x: 900, y: 200)])
        let seamMap = PencilWorkspaceMapper.mapToWorkspace(
            strokes: [horizontal],
            workspaceRect: CGRect(x: 0, y: 0, width: 1000, height: 400),
            tiles: [leftTile, rightTile],
            normalized: false
        )
        let leftEnd = try XCTUnwrap(seamMap[leftTile.id]?.first?.points.last)
        let rightStart = try XCTUnwrap(seamMap[rightTile.id]?.first?.points.first)
        XCTAssertEqual(leftEnd.x, 500, accuracy: 0.01)
        XCTAssertEqual(rightStart.x, 0, accuracy: 0.01)
        XCTAssertEqual(leftEnd.y, rightStart.y, accuracy: 0.01, "Seam y must match pixel-exact across tile boundary")
        XCTAssertEqual(leftEnd.y, 178, accuracy: 0.01, "Header inset (22pt) must be accounted for in tile-local y")
    }

    func testMonolineToolParsingAndCornerPreservingResampling() throws {
        XCTAssertEqual(PencilToolKind.parse("monoline"), .monoline)
        XCTAssertEqual(PencilToolKind.parse(" MONOLINE "), .monoline)

        let req = try PencilDrawRequest.parse([
            "workspace": 7,
            "normalized": true,
            "strokes": [
                ["color": "#7aa2f7", "width": 8, "tool": "monoline", "points": [[0.1, 0.2], [0.9, 0.8]]]
            ]
        ]).get()
        XCTAssertEqual(req.strokes.first?.tool, .monoline)

        // Short sharp L-corner (segments <= 32 pt) MUST keep exact 3 vertices with zero oversampling!
        let shortCorner = [CGPoint(x: 0, y: 0), CGPoint(x: 20, y: 0), CGPoint(x: 20, y: 20)]
        let sampledCorner = PencilStrokeResampler.resamplePreservingCorners(shortCorner)
        XCTAssertEqual(sampledCorner, shortCorner)

        // Long straight bar (100 pt > 32 pt) subdivides cleanly at 20 pt spacing (5 steps -> 6 points)
        let longBar = [CGPoint(x: 0, y: 10), CGPoint(x: 100, y: 10)]
        let sampledBar = PencilStrokeResampler.resamplePreservingCorners(longBar)
        XCTAssertEqual(sampledBar.count, 6)
        XCTAssertEqual(sampledBar.first, CGPoint(x: 0, y: 10))
        XCTAssertEqual(sampledBar.last, CGPoint(x: 100, y: 10))

        // Mixed polyline: short corner (20pt) + long bar (100pt) + short hook (15pt) preserves both corners
        let mixed = [
            CGPoint(x: 0, y: 0),
            CGPoint(x: 20, y: 0),
            CGPoint(x: 20, y: 100),
            CGPoint(x: 35, y: 100)
        ]
        let sampledMixed = PencilStrokeResampler.resamplePreservingCorners(mixed)
        XCTAssertEqual(sampledMixed[0], CGPoint(x: 0, y: 0))
        XCTAssertEqual(sampledMixed[1], CGPoint(x: 20, y: 0))
        XCTAssertTrue(sampledMixed.contains(CGPoint(x: 20, y: 100)))
        XCTAssertEqual(sampledMixed.last, CGPoint(x: 35, y: 100))
        XCTAssertEqual(sampledMixed.count, 8) // 1 + 1 + 5 + 1
    }
}
