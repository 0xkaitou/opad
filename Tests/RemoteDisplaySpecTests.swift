import XCTest
import UIKit

final class RemoteDisplaySpecTests: XCTestCase {
    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    func testConfigLoadsGuiAppsAndRemoteDisplayTileKind() throws {
        let dir = try temporaryDirectory()
        let json = """
        {
          "hosts": [{"name":"Box","hostname":"box.example.org","username":"dev"}],
          "guiApps": [
            {"name":"GIMP","command":"gimp","backend":"xpra","host":"Box"},
            {"name":"Blender","command":"blender --factory-startup","backend":"selkies","syncClipboard":true}
          ],
          "workspaces": [["terminal", "remote-display"]]
        }
        """
        try Data(json.utf8).write(to: dir.appendingPathComponent("omarchy-pad.json"))
        let config = try Config.load(at: dir)
        XCTAssertEqual(config.guiApps?.count, 2)
        XCTAssertEqual(config.guiApps?[0].name, "GIMP")
        XCTAssertEqual(config.guiApps?[0].backend, .xpra)
        XCTAssertEqual(config.guiApps?[0].host, "Box")
        XCTAssertEqual(config.guiApps?[1].backend, .selkies)
        XCTAssertEqual(config.guiApps?[1].syncClipboard, true)
        XCTAssertEqual(config.workspaces?.first, [.terminal, .remoteDisplay])
        XCTAssertEqual(TileKind.remoteDisplay.rawValue, "remote-display")
    }

    func testConfigRejectsInvalidGuiAppPresetsAndPreservesLegacyConfigs() throws {
        let dir = try temporaryDirectory()
        let file = dir.appendingPathComponent("omarchy-pad.json")
        try Data("{}".utf8).write(to: file)
        XCTAssertNil(try Config.load(at: dir).guiApps)

        for bad in [
            #"{"guiApps":[{"name":"","command":"gimp"}]}"#,
            #"{"guiApps":[{"name":"GIMP","command":"   "}]}"#,
            #"{"guiApps":[{"name":"GIMP","command":"gimp","backend":"invalid"}]}"#
        ] {
            try Data(bad.utf8).write(to: file)
            XCTAssertThrowsError(try Config.load(at: dir))
        }
    }

    func testRequestRoundTripAndSessionSlugSanitization() throws {
        let request = RemoteDisplayRequest(
            name: "Obsidian Vault (Main)",
            command: "obsidian --no-sandbox",
            backend: .kasm,
            host: "workstation",
            syncClipboard: false
        )
        let encoded = try XCTUnwrap(request.encode())
        let decoded = try XCTUnwrap(RemoteDisplayRequest.decode(encoded))
        XCTAssertEqual(decoded, request)
        XCTAssertEqual(decoded.sessionName, "obsidian-vault-main")
        XCTAssertEqual(GuiAppPreset.sessionName(from: "///"), "app")
        XCTAssertEqual(RemoteDisplayRequest.decode("gimp")?.command, "gimp")
        XCTAssertEqual(RemoteDisplayRequest.decode("gimp")?.name, "gimp")
    }

    func testHostStreamResponseParsingAndValidation() throws {
        let valid = try HostStreamResponse.parse("{\"port\":51234,\"token\":\"a1b2c3d4e5f6g7h8\",\"backend\":\"selkies\"}\n")
        XCTAssertEqual(valid.port, 51234)
        XCTAssertEqual(valid.token, "a1b2c3d4e5f6g7h8")
        XCTAssertEqual(valid.backend, .selkies)

        let reattached = try HostStreamResponse.parse("{\"port\":54000,\"token\":\"deadbeef12345678\",\"backend\":\"xpra\",\"reattached\":true}\n")
        XCTAssertEqual(reattached.reattached, true)

        XCTAssertThrowsError(try HostStreamResponse.parse(""))
        XCTAssertThrowsError(try HostStreamResponse.parse("not json"))
        XCTAssertThrowsError(try HostStreamResponse.parse("{\"port\":0,\"token\":\"deadbeef12345678\",\"backend\":\"xpra\"}"))
        XCTAssertThrowsError(try HostStreamResponse.parse("{\"port\":70000,\"token\":\"deadbeef12345678\",\"backend\":\"xpra\"}"))
        XCTAssertThrowsError(try HostStreamResponse.parse("{\"port\":50000,\"token\":\"bad token!\",\"backend\":\"xpra\"}"))
        XCTAssertThrowsError(try HostStreamResponse.parse("{\"port\":50000,\"token\":\"short\",\"backend\":\"xpra\"}"))
        XCTAssertThrowsError(try HostStreamResponse.parse("{\"port\":50000,\"token\":\"deadbeef12345678\",\"backend\":\"xpra\",\"bind\":\"0.0.0.0\"}"))
    }

    func testHostStreamStatusListParsing() throws {
        let json = #"[{"name":"gimp","port":51234,"backend":"xpra","pid":4242,"command":"gimp","running":true}]"#
        let list = try HostStreamSession.parseList(json)
        XCTAssertEqual(list.count, 1)
        XCTAssertEqual(list[0].name, "gimp")
        XCTAssertEqual(list[0].port, 51234)
        XCTAssertEqual(list[0].backend, .xpra)
        XCTAssertEqual(list[0].running, true)
        XCTAssertEqual(try HostStreamSession.parseList("  ").count, 0)
    }

    func testLoopbackOnlyURLValidationAndStreamURLBuilder() throws {
        for backend in RemoteDisplayBackend.allCases {
            let response = HostStreamResponse(port: 52000, token: "0123456789abcdef", backend: backend)
            let url = try XCTUnwrap(RemoteDisplayURLPolicy.streamURL(localPort: 52000, response: response))
            XCTAssertTrue(RemoteDisplayURLPolicy.isLoopbackStreamURL(url))
            XCTAssertEqual(url.scheme, "http")
            XCTAssertEqual(url.host, "127.0.0.1")
            XCTAssertEqual(url.port, 52000)
        }

        // Strict loopback-only rejection cases
        let rejected = [
            "http://0.0.0.0:52000/",
            "http://localhost:52000/",
            "http://192.168.1.25:52000/",
            "http://example.org:52000/",
            "https://127.0.0.1:52000/",
            "http://127.0.0.1/",
            "http://user:pass@127.0.0.1:52000/",
            "file:///etc/passwd"
        ]
        for raw in rejected {
            XCTAssertFalse(RemoteDisplayURLPolicy.isLoopbackStreamURL(URL(string: raw)), "Should reject \(raw)")
        }

        // Navigation confinement: only same loopback port stays in tile; external origins open a Web tile.
        XCTAssertEqual(
            RemoteDisplayURLPolicy.decideNavigation(
                url: URL(string: "http://127.0.0.1:52000/vnc.html?autoconnect=1"),
                streamPort: 52000,
                isMainFrame: true,
                isNewWindow: false
            ),
            .allow
        )
        XCTAssertEqual(
            RemoteDisplayURLPolicy.decideNavigation(
                url: URL(string: "https://docs.example.org/manual"),
                streamPort: 52000,
                isMainFrame: true,
                isNewWindow: false
            ),
            .openWebTile
        )
        XCTAssertEqual(
            RemoteDisplayURLPolicy.decideNavigation(
                url: URL(string: "http://127.0.0.1:59999/other"),
                streamPort: 52000,
                isMainFrame: true,
                isNewWindow: false
            ),
            .openWebTile
        )
        XCTAssertEqual(
            RemoteDisplayURLPolicy.decideNavigation(
                url: URL(string: "http://127.0.0.1:52000/popup"),
                streamPort: 52000,
                isMainFrame: true,
                isNewWindow: true
            ),
            .openWebTile
        )
        XCTAssertEqual(
            RemoteDisplayURLPolicy.decideNavigation(
                url: URL(string: "javascript:alert(1)"),
                streamPort: 52000,
                isMainFrame: true,
                isNewWindow: false
            ),
            .cancel
        )
    }

    func testCommandBuilderQuotesSafely() {
        let req = RemoteDisplayRequest(name: "GIMP", command: "gimp --new-instance", backend: .xpra)
        let cmd = RemoteDisplayCommandBuilder.startCommand(request: req, size: CGSize(width: 1194, height: 786))
        XCTAssertTrue(cmd.contains("start --name 'gimp' --backend 'xpra' --size '1194x786' -- 'gimp' '--new-instance'"))

        let shellReq = RemoteDisplayRequest(name: "Env App", command: "GDK_SCALE=2 gimp")
        let shellCmd = RemoteDisplayCommandBuilder.startCommand(request: shellReq, size: CGSize(width: 800, height: 600))
        XCTAssertTrue(shellCmd.contains("-- 'sh' '-lc' 'GDK_SCALE=2 gimp'"))

        let stop = RemoteDisplayCommandBuilder.stopCommand(sessionName: "GIMP's Session")
        XCTAssertTrue(stop.contains("stop --name 'gimp-s-session'"))
    }

    func testClipImageCommandPathsAndOutcomes() {
        let id = UUID(uuidString: "6F1E0C2A-1B2C-4D5E-8F90-0123456789AB")!
        let path = RemoteClipImage.remotePath(sessionName: "GIMP's Session", id: id)
        XCTAssertEqual(path, ".cache/opad-gui/gimp-s-session/clip-6f1e0c2a-1b2c-4d5e-8f90-0123456789ab.png")
        XCTAssertEqual(RemoteClipImage.directories(sessionName: "GIMP's Session"),
                       [".cache", ".cache/opad-gui", ".cache/opad-gui/gimp-s-session"])
        let cmd = RemoteDisplayCommandBuilder.clipImageCommand(sessionName: "GIMP's Session", remotePath: path)
        XCTAssertEqual(cmd, "$HOME/.local/bin/opad-gui-stream clip-image --name 'gimp-s-session' --file '\(path)'")
        XCTAssertEqual(RemoteDisplayCommandBuilder.removeFileCommand("a'b.png"), "rm -f -- 'a'\\''b.png'")

        XCTAssertEqual(RemoteClipImage.outcome(exitCode: 0, stdout: "ok\n", stderr: ""), .pasted)
        XCTAssertEqual(RemoteClipImage.outcome(exitCode: 0, stdout: "", stderr: ""), .failed("Host helper exited with status 0"))
        XCTAssertEqual(RemoteClipImage.outcome(exitCode: 1, stdout: "", stderr: "unknown subcommand: clip-image\n"), .helperOutdated)
        XCTAssertEqual(RemoteClipImage.outcome(exitCode: 1, stdout: "", stderr: "x\nclip-image needs xclip or python3 with GTK 3 (PyGObject) on the host\n"),
                       .failed("clip-image needs xclip or python3 with GTK 3 (PyGObject) on the host"))
        XCTAssertNil(RemoteClipImage.message(.pasted))
        XCTAssertEqual(RemoteClipImage.message(.tooLarge), "Image is too large to paste (max 20 MB)")
        XCTAssertEqual(RemoteClipImage.maxBytes, 20 * 1024 * 1024)
    }

    func testLeaderChordRegistrationAndKeyRouting() {
        // Option+G must be registered as the Linux GUI app launcher chord.
        let guiBinding = BindingKey.all.first { $0.action == "gui-app" }
        XCTAssertNotNil(guiBinding)
        XCTAssertEqual(guiBinding?.code, .keyboardG)
        XCTAssertEqual(guiBinding?.flags, .alternate)

        // Leader chords route to OPad shell first; Escape, Cmd+C, Ctrl+[, and plain keys route to remote app.
        let leaderMatch = BindingKey.all.contains {
            $0.matches(.keyboardLeftArrow, flags: .alternate, leader: .option, rightHeld: false)
        }
        XCTAssertEqual(RemoteDisplayKeyRoute.route(isPanelOpen: false, isLeaderChord: leaderMatch), .shell)

        for (usage, flags) in [
            (UIKeyboardHIDUsage.keyboardEscape, UIKeyModifierFlags([])),
            (.keyboardC, .command),
            (.keyboardV, .command),
            (.keyboardOpenBracket, .control),
            (.keyboardPeriod, .command),
            (.keyboardA, [])
        ] {
            let isLeader = BindingKey.all.contains { $0.matches(usage, flags: flags, leader: .option, rightHeld: false) }
            XCTAssertFalse(isLeader)
            XCTAssertEqual(RemoteDisplayKeyRoute.route(isPanelOpen: false, isLeaderChord: isLeader), .remoteApp)
        }

        // HID code mapping checks
        let esc = RemoteHIDKeyMapper.payload(type: "keydown", hidUsage: UIKeyboardHIDUsage.keyboardEscape.rawValue)
        XCTAssertEqual(esc?.code, "Escape")
        XCTAssertEqual(esc?.keyCode, 27)

        let cmdC = RemoteHIDKeyMapper.payload(
            type: "keydown",
            hidUsage: UIKeyboardHIDUsage.keyboardC.rawValue,
            characters: "c",
            meta: true
        )
        XCTAssertEqual(cmdC?.code, "KeyC")
        XCTAssertEqual(cmdC?.metaKey, true)
        XCTAssertEqual(cmdC?.key, "c")

        let arrowUp = RemoteHIDKeyMapper.payload(type: "keydown", hidUsage: UIKeyboardHIDUsage.keyboardUpArrow.rawValue)
        XCTAssertEqual(arrowUp?.code, "ArrowUp")
        XCTAssertEqual(arrowUp?.keyCode, 38)
    }

    func testBackendCapabilitiesMatchSpec() {
        XCTAssertTrue(RemoteDisplayBackend.selkies.supportsPencilPressure)
        XCTAssertTrue(RemoteDisplayBackend.xpra.supportsPencilPressure)
        XCTAssertFalse(RemoteDisplayBackend.kasm.supportsPencilPressure)
        XCTAssertFalse(RemoteDisplayBackend.novnc.supportsPencilPressure)
    }
}
