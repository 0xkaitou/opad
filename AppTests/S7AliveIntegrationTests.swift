import XCTest
@testable import OPad

@MainActor final class S7AliveIntegrationTests: XCTestCase {
    func testWaybarRunnerTelemetryAndCustomWidgetLifecycle() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        UserDefaults.standard.removeObject(forKey: "widgets.telemetry")

        let wm = WindowManager(storage: dir)
        wm.config.hosts = [Host(name: "Test", hostname: "server.local", username: "test")]
        wm.config.widgets = WidgetsConfig(
            telemetry: true,
            items: [
                WaybarWidgetDefinition(
                    name: "uptime",
                    exec: "uptime-json",
                    returnType: "json",
                    interval: 2,
                    onClick: "btop"
                )
            ]
        )

        var shouldFail = false
        wm.widgets.testExecutor = { command, _, _ in
            if shouldFail { throw RemoteFiles.Failure("ssh lost") }
            if command.contains("/proc/stat") {
                return "cpu=24 mem_used_kb=4194304 mem_total_kb=16777216 gpu=40\n"
            }
            return #"{"text":"up 3d","tooltip":"healthy","class":"ok"}"#
        }

        wm.widgets.tick()
        try await Task.sleep(for: .milliseconds(150))

        let telemetry = try XCTUnwrap(wm.widgets.pills.first { $0.isTelemetry })
        XCTAssertEqual(telemetry.output.text, "CPU 24% · RAM 4.0G · GPU 40%")
        XCTAssertEqual(telemetry.output.tone, .fg)

        let uptime = try XCTUnwrap(wm.widgets.pills.first { $0.id == "custom/uptime" })
        XCTAssertEqual(uptime.output.text, "up 3d")
        XCTAssertEqual(uptime.output.tone, .ok)

        // Click opens btop TUI tile; right-click opens btop in scratchpad.
        wm.widgets.trigger(telemetry, inScratchpad: false)
        XCTAssertEqual(wm.currentTile?.tuiAppID, "org.omarchy.btop")

        // Launch-or-focus returns the same tile ID instead of spawning a second tile.
        let firstID = wm.currentTile?.id
        let focusedID = wm.openTUI(command: "btop")
        XCTAssertEqual(focusedID, firstID)

        // Failure escalation: 1-2 muted `…`, 3 consecutive -> err.
        shouldFail = true
        let base = ContinuousClock.now
        wm.widgets.tick(now: base.advanced(by: .seconds(10)))
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(wm.widgets.pills.first { $0.id == "custom/uptime" }?.output.tone, .muted)

        wm.widgets.tick(now: base.advanced(by: .seconds(20)))
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(wm.widgets.pills.first { $0.id == "custom/uptime" }?.output.tone, .muted)

        wm.widgets.tick(now: base.advanced(by: .seconds(30)))
        try await Task.sleep(for: .milliseconds(100))
        let failed = try XCTUnwrap(wm.widgets.pills.first { $0.id == "custom/uptime" })
        XCTAssertEqual(failed.output.tone, .err)
        XCTAssertEqual(failed.output.text, "…")
    }

    func testStockWebAppsLaunchChromelessAndNoneOpenByDefault() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }

        let wm = WindowManager(storage: dir)
        XCTAssertEqual(wm.availableWebApps.count, 19)
        XCTAssertTrue(wm.availableWebApps.contains { $0.name == "ChatGPT" && $0.url == "https://chatgpt.com" })

        let chatGPT = try XCTUnwrap(wm.availableWebApps.first { $0.name == "ChatGPT" })
        let tileID = try XCTUnwrap(wm.openWebApp(chatGPT))
        XCTAssertEqual(wm.currentTile?.id, tileID)
        XCTAssertEqual(wm.currentTile?.kind, .web)
        XCTAssertEqual(wm.currentTile?.address, "https://chatgpt.com")
        XCTAssertEqual(wm.currentTile?.webApp, true)
        XCTAssertNil(wm.editAddressID)
    }

    func testTUITileAutoClosesOnCleanExitAndStaysOpenOnFastFailure() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }

        let wm = WindowManager(storage: dir)
        wm.config.hosts = [Host(name: "Test", hostname: "server.local", username: "test")]
        let id1 = try XCTUnwrap(wm.openTUI(command: "lazygit", title: "Lazygit"))
        let session1 = TerminalSession()
        session1.tuiCommand = "lazygit"
        session1.onAutoClose = { wm.closeTile(id: id1) }
        session1.finishTUI(exitCode: 0, elapsedSeconds: 0.4)
        XCTAssertNil(wm.desk.findTUITile(appID: "org.omarchy.lazygit"))

        let id2 = try XCTUnwrap(wm.openTUI(command: "missing-cli", title: "missing-cli"))
        let session2 = TerminalSession()
        session2.tuiCommand = "missing-cli"
        session2.onAutoClose = { wm.closeTile(id: id2) }
        session2.finishTUI(exitCode: 127, elapsedSeconds: 0.15)
        XCTAssertEqual(wm.desk.findTUITile(appID: "org.omarchy.missing-cli")?.tile.id, id2)
        XCTAssertEqual(session2.tuiExitFooter, "Exited with status 127")
    }

    func testOmarchyMenuRootOrderAndTriggerRouting() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }

        let wm = WindowManager(storage: dir)
        wm.run("Omarchy Menu")
        XCTAssertEqual(wm.panel, "Omarchy Menu")
        let root = wm.buildOmarchyMenuRoot()
        XCTAssertEqual(root.label, "Go")
        XCTAssertEqual((root.children ?? []).prefix(9).map(\.label), OmarchyMenuCatalog.rootSectionOrder)
        wm.dismiss()
        XCTAssertNil(wm.panel)
    }
}
