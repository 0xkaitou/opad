import PencilKit
import SwiftUI
import UIKit
import XCTest
@testable import OPad

@MainActor final class ControlPencilIntegrationTests: XCTestCase {
    private var docs: URL?
    private var window: ShellWindow?

    override func tearDown() {
        window?.isHidden = true
        window = nil
        ShellSight.shared.managerForTests = nil
        if let docs { try? FileManager.default.removeItem(at: docs) }
        docs = nil
        super.tearDown()
    }

    private func makeShell() throws -> (WindowManager, ShellWindow) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("opad-pencil-e2e-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        docs = dir
        let wm = WindowManager(storage: dir)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let win = ShellWindow(windowScene: scene)
        win.manager = wm
        win.rootViewController = DesktopHostingController(rootView: ShellView(wm: wm))
        win.makeKeyAndVisible()
        win.frame = CGRect(x: 0, y: 0, width: 1366, height: 1024)
        wm.sceneWindow = win
        RunLoop.main.run(until: Date().addingTimeInterval(0.6))
        for i in wm.desk.spaces.indices { wm.desk.spaces[i].root = nil; wm.desk.spaces[i].focus = nil }
        wm.desk.active = 0
        ShellSight.shared.managerForTests = wm
        window = win
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        return (wm, win)
    }

    private func findCanvases(in view: UIView) -> [PKCanvasView] {
        var result: [PKCanvasView] = []
        if let c = view as? PKCanvasView { result.append(c) }
        for sub in view.subviews { result.append(contentsOf: findCanvases(in: sub)) }
        return result
    }

    func testSevenSketchpadsSilentWorkspaceOpenAndContinuousLogoDrawWithoutDisturbingWorkspace1() async throws {
        let (wm, win) = try makeShell()

        // 1. User is actively working on Workspace 1 (active index 0)
        let ws1Reply = await wm.control.drive(.open(.init(kind: .calculator)))
        XCTAssertEqual(ws1Reply.status, 200)
        let ws1TileID = try XCTUnwrap(ws1Reply.body["id"] as? String)
        XCTAssertEqual(wm.desk.active, 0)
        XCTAssertEqual(wm.currentTile?.id.uuidString, ws1TileID)

        // 2. Open 7 `.pencil` tiles SILENTLY on Workspace 2 while Workspace 1 stays untouched!
        var pencilIDs: [UUID] = []
        for i in 0..<7 {
            let reply = await wm.control.drive(.open(.init(kind: .sketch, workspace: 2)))
            XCTAssertEqual(reply.status, 200, "Tile #\(i + 1) failed: \(reply.body)")
            XCTAssertEqual(reply.body["workspace"] as? Int, 2)
            XCTAssertEqual(reply.body["silent"] as? Bool, true)
            let idStr = try XCTUnwrap(reply.body["id"] as? String)
            pencilIDs.append(try XCTUnwrap(UUID(uuidString: idStr)))
            XCTAssertEqual(wm.desk.active, 0, "Silent workspace open must NEVER switch away from Workspace 1")
            XCTAssertEqual(wm.currentTile?.id.uuidString, ws1TileID, "Silent workspace open must NEVER steal focus")
        }
        XCTAssertEqual(pencilIDs.count, 7)

        // 3. Inspect Workspace 2 tiles & frames via GET /v1/what?tiles=1&workspace=2 without switching
        let whatReply = await wm.control.drive(.what(includeTiles: true, workspace: 2))
        XCTAssertEqual(whatReply.status, 200)
        XCTAssertEqual(whatReply.body["workspace"] as? Int, 1)
        XCTAssertEqual(whatReply.body["tilesWorkspace"] as? Int, 2)
        let ws2Tiles = try XCTUnwrap(whatReply.body["tiles"] as? [[String: Any]])
        XCTAssertEqual(ws2Tiles.count, 7)
        for t in ws2Tiles {
            XCTAssertNotNil(t["frame"] as? [String: Any], "Expected tile frame {x,y,w,h}")
        }
        XCTAssertEqual(wm.desk.active, 0)

        // 4. Draw one giant continuous multi-stroke geometric logo spanning ALL 7 Sketchpads on Workspace 2!
        var ring: [[Double]] = []
        for i in 0...60 {
            let a = (Double(i) / 60.0) * 2.0 * Double.pi
            ring.append([0.5 + 0.44 * cos(a), 0.5 + 0.44 * sin(a)])
        }
        let drawBody: [String: Any] = [
            "workspace": 2,
            "normalized": true,
            "clear": true,
            "strokes": [
                ["color": "#89b4fa", "width": 8, "tool": "pen", "points": ring],
                ["color": "#a6e3a1", "width": 6, "tool": "pen", "points": [[0.02, 0.25], [0.98, 0.25]]],
                ["color": "#a6e3a1", "width": 6, "tool": "pen", "points": [[0.02, 0.75], [0.98, 0.75]]],
                ["color": "#f9e2af", "width": 6, "tool": "pen", "points": [[0.25, 0.02], [0.25, 0.98]]],
                ["color": "#f9e2af", "width": 6, "tool": "pen", "points": [[0.75, 0.02], [0.75, 0.98]]],
                ["color": "#cba6f7", "width": 6, "tool": "pen", "points": [[0.02, 0.02], [0.98, 0.98]]],
                ["color": "#cba6f7", "width": 6, "tool": "pen", "points": [[0.98, 0.02], [0.02, 0.98]]]
            ]
        ]
        let req = try PencilDrawRequest.parse(drawBody).get()
        let drawReply = await wm.control.drive(.pencilDraw(req))
        XCTAssertEqual(drawReply.status, 200, "Draw failed: \(drawReply.body)")
        XCTAssertEqual(drawReply.body["tilesUpdated"] as? Int, 7)
        XCTAssertGreaterThan(drawReply.body["strokesAdded"] as? Int ?? 0, 7)

        // 5. Verify ZERO interruption to Workspace 1 AND all 7 .drawing files exist with valid non-empty PKStrokes!
        XCTAssertEqual(wm.desk.active, 0)
        XCTAssertEqual(wm.currentTile?.id.uuidString, ws1TileID)

        for tileID in pencilIDs {
            let fileURL = wm.documents.appendingPathComponent(tileID.uuidString + ".drawing")
            XCTAssertTrue(FileManager.default.fileExists(atPath: fileURL.path), "Missing drawing file for \(tileID)")
            let data = try Data(contentsOf: fileURL)
            let drawing = try PKDrawing(data: data)
            XCTAssertGreaterThan(drawing.strokes.count, 0, "Tile \(tileID) should have real PKStrokes")
        }

        // 6. Switch to Workspace 2 so PencilSurface mounts live, verify all 7 canvases load strokes, then test live single-tile clear: true reload!
        _ = await wm.control.drive(.workspace(2))
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        let canvasesBefore = findCanvases(in: win)
        XCTAssertEqual(canvasesBefore.count, 7, "All 7 live PKCanvasViews should mount on Workspace 2")
        XCTAssertTrue(canvasesBefore.allSatisfy { !$0.drawing.strokes.isEmpty }, "All 7 live canvases should display strokes")

        let targetID = pencilIDs[0]
        let singleReq = try PencilDrawRequest.parse([
            "id": targetID.uuidString,
            "clear": true,
            "normalized": true,
            "strokes": [["color": "#ff5555", "width": 10, "tool": "marker", "points": [[0.2, 0.2], [0.8, 0.8]]]]
        ]).get()
        let singleReply = await wm.control.drive(.pencilDraw(singleReq))
        XCTAssertEqual(singleReply.status, 200)
        XCTAssertEqual(singleReply.body["tilesUpdated"] as? Int, 1)
        XCTAssertEqual(singleReply.body["strokesAdded"] as? Int, 1)

        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        let reloadedData = try Data(contentsOf: wm.documents.appendingPathComponent(targetID.uuidString + ".drawing"))
        let reloadedDrawing = try PKDrawing(data: reloadedData)
        XCTAssertEqual(reloadedDrawing.strokes.count, 1)
        let canvasesAfter = findCanvases(in: win)
        XCTAssertTrue(canvasesAfter.contains { $0.drawing.strokes.count == 1 }, "Live mounted PencilSurface must reload via opad.pencilDrawingReload")
    }

    /// Verifies Upgrade 1 + Upgrade 2 end-to-end:
    ///   - Opening & drawing monoline strokes on background Workspace 7 while on Workspace 1 sets
    ///     `wm.activeAgentWorkspaces[6]` (`wm.hasAnyAgentActivity == true`, lighting up `AgentBgPill`),
    ///   - `ShellSight.compositeImage(wm:index:6)` AND `GET /v1/screen?workspace=7` (`ShellSight.shared.sight`)
    ///     render real non-empty PencilKit pixels offscreen without switching off Workspace 1,
    ///   - Switching to Workspace 7 clears `wm.activeAgentWorkspaces[6]` cleanly!
    func testBackgroundWorkspace7DrawLightsUpEyeIconRendersLivePreviewAndClearsOnVisit() async throws {
        let tempDocs = FileManager.default.temporaryDirectory
            .appendingPathComponent("opad-pencil-ws7-eye-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDocs, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDocs) }

        let wm = WindowManager(storage: tempDocs)
        wm.area = CGRect(x: 10, y: 10, width: 1369, height: 924)
        ShellSight.shared.managerForTests = wm
        defer { ShellSight.shared.managerForTests = nil }
        XCTAssertEqual(wm.desk.active, 0)
        XCTAssertFalse(wm.hasAnyAgentActivity)

        // 1. Open 3 Sketchpads silently on Workspace 7 (index 6)
        for _ in 0..<3 {
            let reply = await wm.control.drive(.open(.init(kind: .sketch, workspace: 7)))
            XCTAssertEqual(reply.status, 200)
        }
        XCTAssertEqual(wm.desk.active, 0, "Silent open on WS 7 must keep active workspace on WS 1")
        XCTAssertNotNil(wm.activeAgentWorkspaces[6], "Silent open on WS 7 must light up activeAgentWorkspaces[6]")
        XCTAssertTrue(wm.hasAnyAgentActivity)

        // 2. Draw crisp monoline strokes spanning Workspace 7
        let drawReq = try PencilDrawRequest.parse([
            "workspace": 7,
            "clear": true,
            "normalized": true,
            "strokes": [
                ["color": "#7aa2f7", "width": 10, "tool": "monoline", "points": [[0.1, 0.2], [0.9, 0.2], [0.9, 0.8], [0.1, 0.8], [0.1, 0.2]]],
                ["color": "#ff5555", "width": 10, "tool": "pen", "points": [[0.15, 0.5], [0.85, 0.5]]]
            ]
        ]).get()
        let drawReply = await wm.control.drive(.pencilDraw(drawReq))
        XCTAssertEqual(drawReply.status, 200)
        XCTAssertEqual(drawReply.body["tilesUpdated"] as? Int, 3)
        XCTAssertEqual(wm.desk.active, 0)
        XCTAssertEqual(wm.activeAgentWorkspaces[6]?.label, "Sketchpad")
        XCTAssertEqual(wm.activeAgentWorkspaces[6]?.tileCount, 3)

        // 3. Offscreen Workspace 7 composite renders actual PencilKit stroke pixels (non-uniform image)!
        let previewOpt = await ShellSight.compositeImage(wm: wm, index: 6, scale: 1.0)
        let preview = try XCTUnwrap(previewOpt)
        XCTAssertGreaterThan(preview.size.width, 400)
        XCTAssertGreaterThan(preview.size.height, 300)
        let cg = try XCTUnwrap(preview.cgImage)
        let rawData = try XCTUnwrap(cg.dataProvider?.data as Data?)
        // Verify we have distinct rendered colors (not flat single-color blank paper)
        var nonBgPixels = 0
        let stride = max(4, (cg.bytesPerRow / 4) * 4)
        var seenColors = Set<UInt32>()
        rawData.withUnsafeBytes { ptr in
            guard let base = ptr.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
            let count = rawData.count
            var i = 0
            while i + 3 < count {
                let packed = (UInt32(base[i]) << 16) | (UInt32(base[i + 1]) << 8) | UInt32(base[i + 2])
                if seenColors.count < 8 { seenColors.insert(packed) }
                if seenColors.count > 2 { nonBgPixels += 1; break }
                i += 16
            }
            _ = stride
        }
        XCTAssertGreaterThan(nonBgPixels, 0, "Workspace 7 composite preview must contain rendered PencilKit stroke pixels")

        // 4. GET /v1/screen?workspace=7 via ShellSight.sight returns workspaceComposite PNG without switching WS 1!
        let screenQuery = try ControlScreenQuery.parse("workspace=7&format=png&max_width=800").get()
        let sightResult = await ShellSight.shared.sight(screenQuery)
        if case let .image(data, mime, workspace, mode, width, height, _) = sightResult {
            XCTAssertEqual(mime, "image/png")
            XCTAssertEqual(workspace, 7)
            XCTAssertEqual(mode, .workspaceComposite)
            XCTAssertGreaterThan(data.count, 1000)
            XCTAssertGreaterThan(width, 200)
            XCTAssertGreaterThan(height, 200)
        } else {
            XCTFail("Expected .image from ShellSight.sight(workspace=7), got \(sightResult)")
        }
        XCTAssertEqual(wm.desk.active, 0, "GET /v1/screen?workspace=7 must never disturb Workspace 1")

        // 5. Verify pencilDraw populated AgentPeekMotionState for Workspace 7 (live cursor & trail playback!)
        let motion = try XCTUnwrap(wm.agentPeekMotion[.workspace(6)], "pencilDraw must populate AgentPeekMotionState for WS 7")
        XCTAssertEqual(motion.strokes.count, 2)
        let cursor = try XCTUnwrap(motion.sampleStrokeCursor(at: Date()))
        XCTAssertGreaterThanOrEqual(cursor.point.x, 0.0)
        XCTAssertLessThanOrEqual(cursor.point.x, 1.0)

        // 6. Verify hovering the eye icon stays open across repeated activity updates, wm.objectWillChange,
        //    AND even past the 90s TTL while hovered/open!
        let hover = AgentBgHoverCoordinator.shared
        defer { hover.dismiss(wm: wm) }
        hover.setPillHovered(true, wm: wm)
        try await Task.sleep(for: .milliseconds(160))
        XCTAssertTrue(wm.agentBgPeekOpen, "Hovering eye icon must open peek card")
        XCTAssertTrue(hover.isHovering)

        for i in 0..<10 {
            wm.recordBackgroundWorkspaceActivity(workspaceIndex: 6, label: "Sketchpad \(i)")
            wm.objectWillChange.send()
        }
        // Attempting to prune 120 s in the future MUST be paused while hovering/open!
        wm.pruneExpiredBackgroundWorkspaceActivity(now: Date().addingTimeInterval(120))
        XCTAssertNotNil(wm.activeAgentWorkspaces[6], "Hover/open must pause idle TTL expiry")
        XCTAssertTrue(wm.agentBgPeekOpen, "Peek card must stay open across rapid wm refreshes while hovering")

        // 7. Switching to Workspace 7 clears the activeAgentWorkspaces[6] eye badge & motion state automatically!
        hover.dismiss(wm: wm)
        wm.run("ws7")
        XCTAssertEqual(wm.desk.active, 6)
        XCTAssertNil(wm.activeAgentWorkspaces[6], "Visiting Workspace 7 must clear its background activity badge")
        XCTAssertNil(wm.agentPeekMotion[.workspace(6)])
        XCTAssertFalse(wm.hasAnyAgentActivity)
    }

    /// Verifies silent background workspace clear (`POST /v1/tile/close {"workspace": 7}`) AND single background
    /// tile close by `id` NEVER switch `wm.desk.active` or disturb the user's focused tile on Workspace 1!
    func testSilentWorkspaceCloseAndBackgroundTileCloseNeverSwitchActiveWorkspace() async throws {
        let tempDocs = FileManager.default.temporaryDirectory
            .appendingPathComponent("opad-silent-close-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDocs, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDocs) }

        let wm = WindowManager(storage: tempDocs)
        wm.area = CGRect(x: 10, y: 10, width: 1369, height: 924)
        let ws1TileID = try XCTUnwrap(wm.open(.terminal))
        XCTAssertEqual(wm.desk.active, 0)
        XCTAssertEqual(wm.currentTile?.id, ws1TileID)

        // Open 7 Sketchpads silently on Workspace 7 (index 6)
        var ws7IDs: [String] = []
        for _ in 0..<7 {
            let reply = await wm.control.drive(.open(.init(kind: .sketch, workspace: 7)))
            XCTAssertEqual(reply.status, 200)
            ws7IDs.append(try XCTUnwrap(reply.body["id"] as? String))
        }
        XCTAssertEqual(wm.desk.spaces[6].root?.tiles.count, 7)
        XCTAssertEqual(wm.desk.active, 0)
        XCTAssertEqual(wm.currentTile?.id, ws1TileID)

        // 1. Close a single tile by `id` on Workspace 7 -> Workspace 1 stays active & focused!
        let closeOne = await wm.control.drive(.close(id: ws7IDs[0], workspace: nil))
        XCTAssertEqual(closeOne.status, 200)
        XCTAssertEqual(closeOne.body["closed"] as? Bool, true)
        XCTAssertEqual(wm.desk.spaces[6].root?.tiles.count, 6)
        XCTAssertEqual(wm.desk.active, 0, "Closing a single tile on WS 7 must never switch off WS 1")
        XCTAssertEqual(wm.currentTile?.id, ws1TileID, "Closing a single tile on WS 7 must never steal focus on WS 1")

        // 2. Clear the remaining 6 tiles on Workspace 7 in ONE silent call -> Workspace 1 stays active & focused!
        let clearWS7 = await wm.control.drive(.close(id: nil, workspace: 7))
        XCTAssertEqual(clearWS7.status, 200)
        XCTAssertEqual(clearWS7.body["workspace"] as? Int, 7)
        XCTAssertEqual(clearWS7.body["closedCount"] as? Int, 6)
        XCTAssertEqual((clearWS7.body["closedIds"] as? [String])?.count, 6)
        XCTAssertEqual(wm.desk.spaces[6].root?.tiles.count ?? 0, 0)
        XCTAssertEqual(wm.desk.active, 0, "POST /v1/tile/close {workspace:7} must keep WS 1 active")
        XCTAssertEqual(wm.currentTile?.id, ws1TileID, "POST /v1/tile/close {workspace:7} must keep WS 1 focus")
        XCTAssertEqual(wm.activeAgentWorkspaces[6]?.label, "Clearing Workspace 7")
    }
}
