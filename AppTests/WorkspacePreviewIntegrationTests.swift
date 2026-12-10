import XCTest
import UIKit
@testable import OPad

@MainActor final class WorkspacePreviewIntegrationTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ws-preview-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let dir { try? FileManager.default.removeItem(at: dir) }
    }

    private func makeTestImage(width: CGFloat = 1040, height: CGFloat = 720) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format)
        return renderer.image { ctx in
            UIColor.systemBlue.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        }
    }

    func testSnapshotCacheStoresDownscalesMatchesTileCountAndEvicts() {
        let cache = WorkspaceSnapshotCache()
        let big = makeTestImage(width: 1200, height: 800)
        cache.store(image: big, for: 0, tileCount: 2)

        let hit = cache.snapshot(for: 0, expectedTileCount: 2)
        XCTAssertNotNil(hit)
        XCTAssertLessThanOrEqual(hit?.size.width ?? 999, WorkspaceSnapshotCache.maxPixelSize.width + 1)
        XCTAssertLessThanOrEqual(hit?.size.height ?? 999, WorkspaceSnapshotCache.maxPixelSize.height + 1)

        // Tile count mismatch returns nil (forces crisp Rust schematic fallback)
        XCTAssertNil(cache.snapshot(for: 0, expectedTileCount: 3))

        // Invalidating empty workspace removes entry
        cache.invalidate(workspace: 0)
        XCTAssertNil(cache.snapshot(for: 0, expectedTileCount: 2))

        // Headless capture with nil window is a safe no-op
        cache.capture(workspace: 1, tileCount: 1, from: nil)
        XCTAssertEqual(cache.count, 0)
    }

    func testHoverControllerIntentDelayInstantSwitchAndImmediateDismiss() async {
        let hover = WorkspaceHoverController(hoverIntentMilliseconds: 30, dismissGraceMilliseconds: 40)
        XCTAssertNil(hover.visibleWorkspace)

        // Hovering occupied pill waits for intent delay
        hover.pointerEnteredPill(0, occupied: true, enabled: true)
        XCTAssertNil(hover.visibleWorkspace, "Should not flicker open before hover-intent delay")
        try? await Task.sleep(nanoseconds: 60_000_000)
        XCTAssertEqual(hover.visibleWorkspace, 0)

        // Moving to adjacent occupied pill switches INSTANTLY (0 ms)
        hover.pointerEnteredPill(1, occupied: true, enabled: true)
        XCTAssertEqual(hover.visibleWorkspace, 1)

        // Direct click dismisses immediately
        hover.dismissImmediately()
        XCTAssertNil(hover.visibleWorkspace)

        // Disabled flag prevents hover preview from opening
        hover.pointerEnteredPill(0, occupied: true, enabled: false)
        try? await Task.sleep(nanoseconds: 60_000_000)
        XCTAssertNil(hover.visibleWorkspace)
    }

    func testClickingPreviewTileSwitchesWorkspaceAndFocusesExactTile() {
        let wm = WindowManager(storage: dir)
        wm.desk.active = 0
        wm.open(.terminal)
        wm.open(.web, "https://github.com")
        let ws1Tiles = wm.desk.spaces[0].root?.tiles ?? []
        XCTAssertGreaterThanOrEqual(ws1Tiles.count, 2)
        let targetTile = ws1Tiles[0]

        // Switch to workspace 2 and open a tile
        wm.switchWorkspace(to: 1)
        XCTAssertEqual(wm.desk.active, 1)
        wm.open(.notes)

        // Build Rust layout for workspace 1
        let layout = WorkspacePreviewBuilder.buildLayout(
            workspace: wm.desk.spaces[0],
            workspaceIndex: 0,
            stageSize: CGSize(width: 1194, height: 834)
        )
        XCTAssertEqual(layout.workspaceId, 1)
        XCTAssertEqual(layout.tiles.count, ws1Tiles.count)

        // Simulate clicking miniature tile in workspace 1 preview card
        wm.workspaceHover.showImmediately(0)
        XCTAssertEqual(wm.workspaceHover.visibleWorkspace, 0)
        wm.switchWorkspace(to: 0, focusing: targetTile.id)
        XCTAssertEqual(wm.desk.active, 0)
        XCTAssertEqual(wm.desk.current.focus, targetTile.id)
        XCTAssertNil(wm.workspaceHover.visibleWorkspace)
    }

    func testWorkspacePreviewTogglePersistsAndDismissesActiveHover() {
        let wm = WindowManager(storage: dir)
        XCTAssertTrue(wm.workspacePreviewEnabled, "Enabled by default")
        wm.open(.terminal)
        wm.workspaceHover.showImmediately(0)
        XCTAssertEqual(wm.workspaceHover.visibleWorkspace, 0)

        wm.setWorkspacePreviewEnabled(false)
        XCTAssertFalse(wm.workspacePreviewEnabled)
        XCTAssertNil(wm.workspaceHover.visibleWorkspace)

        let relaunched = WindowManager(storage: dir)
        XCTAssertFalse(relaunched.workspacePreviewEnabled)
    }

    func testPluginStoreLiveInstallAndRemoveThroughWindowManager() throws {
        let wm = WindowManager(storage: dir)
        wm.run("Plugin Store")
        XCTAssertEqual(wm.panel, "Plugin Store")

        let dracula = try XCTUnwrap(wm.pluginStore.plugins.first { $0.slug == "dracula" })
        let res = try wm.pluginStore.install(dracula, in: wm.documents)
        wm.applyPluginInstall(dracula, result: res)
        XCTAssertEqual(wm.theme.id, "user:dracula")

        let rem = try wm.pluginStore.remove(dracula, in: wm.documents)
        wm.applyPluginRemove(dracula, result: rem)
        XCTAssertEqual(wm.theme.id, "builtin:tokyo-night")
    }
}
