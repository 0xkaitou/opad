import Combine
import Foundation
import XCTest
@testable import OPad

@MainActor final class PerfSliceP2IntegrationTests: XCTestCase {
    func testThemeCurrentMatchesStockAndRefreshRespectsMtimeGuard() throws {
        let initialGen = Theme.generation
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("opad-theme-refresh-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: dir)
            Theme.refresh(force: true)
        }

        // First refresh pointing to new userDirectory updates cache once.
        Theme.refresh(userDirectory: dir)
        let afterBindGen = Theme.generation
        XCTAssertGreaterThanOrEqual(afterBindGen, initialGen)

        // Second refresh with unchanged folder skips reload completely (generation unchanged).
        Theme.refresh(userDirectory: dir)
        XCTAssertEqual(Theme.generation, afterBindGen, "Unchanged directory must skip Theme.refresh reload")

        // Adding a new theme folder changes fingerprint and reloads.
        let tokyo = Theme.current("builtin:tokyo-night")
        XCTAssertEqual(tokyo.id, "builtin:tokyo-night")
        XCTAssertEqual(Theme.current("tokyo-night").id, "builtin:tokyo-night")
        XCTAssertEqual(Theme.current("TOKYO NIGHT").id, "builtin:tokyo-night")
        XCTAssertEqual(Theme.current("nonexistent-theme-xyz").id, "builtin:tokyo-night")

        let customDir = dir.appendingPathComponent("perf-test-theme", isDirectory: true)
        try FileManager.default.createDirectory(at: customDir, withIntermediateDirectories: true)
        let bundleURL = try XCTUnwrap(Bundle.main.url(forResource: "colors", withExtension: "toml", subdirectory: "Themes/nord"))
        try FileManager.default.copyItem(at: bundleURL, to: customDir.appendingPathComponent("colors.toml"))

        Theme.refresh(userDirectory: dir)
        XCTAssertEqual(Theme.generation, afterBindGen + 1)
        XCTAssertEqual(Theme.current("user:perf-test-theme").id, "user:perf-test-theme")
    }

    func testTransientsDoNotFireWindowManagerObjectWillChange() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("opad-transients-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let wm = WindowManager(storage: dir)
        var wmChanges = 0
        var transientChanges = 0
        let c1 = wm.objectWillChange.sink { _ in wmChanges += 1 }
        let c2 = wm.transients.objectWillChange.sink { _ in transientChanges += 1 }
        defer { _ = (c1, c2) }

        wm.workspaceDrag = 42
        wm.workspaceDrag = 84
        wm.workspaceDrag = 0
        wm.notice = "Saved capture"
        wm.notice = ""
        wm.bellToast = "Bell · workspace 2"
        wm.bellToast = nil
        _ = wm.osd.present(.volume(percent: 50, muted: false))
        wm.osd.clear()

        XCTAssertEqual(wmChanges, 0, "High-frequency transients must NOT trigger WindowManager.objectWillChange")
        XCTAssertGreaterThanOrEqual(transientChanges, 7)
    }

    func testWindowManagerThemeCacheUpdatesOnThemeAndPreviewChange() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("opad-wm-theme-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let wm = WindowManager(storage: dir)
        wm.desk.theme = "builtin:nord"
        XCTAssertEqual(wm.theme.id, "builtin:nord")
        // Second read hits cache.
        XCTAssertEqual(wm.theme.id, "builtin:nord")

        wm.preview = "builtin:gruvbox"
        XCTAssertEqual(wm.theme.id, "builtin:gruvbox")

        wm.preview = nil
        XCTAssertEqual(wm.theme.id, "builtin:nord")

        wm.desk.theme = "builtin:kanagawa"
        XCTAssertEqual(wm.theme.id, "builtin:kanagawa")
    }
}
