import XCTest

final class WaybarWidgetsTests: XCTestCase {
    func testJSONCStripsLineAndBlockCommentsAndTrailingCommasPreservingURLs() throws {
        let raw = """
        {
          // Leading comment
          "url": "https://example.org/a//b/*keep*/",
          "quote": "escaped \\" // still string",
          /* multi-line
             block comment */
          "items": [1, 2, 3,],
        }
        """
        let stripped = JSONC.stripComments(raw)
        let data = try XCTUnwrap(stripped.data(using: .utf8))
        let obj = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(obj["url"] as? String, "https://example.org/a//b/*keep*/")
        XCTAssertEqual(obj["quote"] as? String, "escaped \" // still string")
        XCTAssertEqual(obj["items"] as? [Int], [1, 2, 3])
    }

    func testWaybarJSONParsingMapsClassesFormatPercentageAndLastLine() throws {
        let def = WaybarWidgetDefinition(
            name: "uptime",
            exec: "echo ok",
            returnType: "json",
            interval: 1,
            onClick: "btop",
            format: "󰥔 {}"
        )
        XCTAssertEqual(def.effectiveInterval, 2)
        XCTAssertEqual(def.moduleKey, "custom/uptime")

        let stdout = """
        debug noise ignored
        {"text":"4h 12m","tooltip":"load 0.42","class":"ok","percentage":42}
        """
        let parsed = try XCTUnwrap(WaybarWidgetParser.parse(stdout: stdout, definition: def))
        XCTAssertEqual(parsed.text, "󰥔 4h 12m")
        XCTAssertEqual(parsed.tooltip, "load 0.42")
        XCTAssertEqual(parsed.tone, .ok)
        XCTAssertEqual(parsed.percentage, 42)

        let warn = try XCTUnwrap(WaybarWidgetParser.parseJSON(stdout: #"{"text":"82%","class":"warn"}"#))
        XCTAssertEqual(warn.tone, .warn)

        let critical = try XCTUnwrap(WaybarWidgetParser.parseJSON(stdout: #"{"text":"99%","class":["custom","critical"]}"#))
        XCTAssertEqual(critical.tone, .err)

        let unknown = try XCTUnwrap(WaybarWidgetParser.parseJSON(stdout: #"{"text":"idle","class":"custom-blue"}"#))
        XCTAssertEqual(unknown.tone, .fg)
    }

    func testWaybarPlainTextFallbackAndFailureEscalation() throws {
        let plain = WaybarWidgetDefinition(name: "branch", exec: "git branch", format: " {}")
        XCTAssertEqual(plain.effectiveInterval, 10)
        let out = try XCTUnwrap(WaybarWidgetParser.parse(stdout: "  main \n", definition: plain))
        XCTAssertEqual(out.text, " main")
        XCTAssertEqual(out.tone, .fg)

        var state = WaybarWidgetState()
        XCTAssertEqual(state.displayOutput.text, "…")
        XCTAssertEqual(state.displayOutput.tone, .muted)

        state.recordFailure("timeout")
        XCTAssertEqual(state.displayOutput.tone, .muted)
        state.recordFailure("timeout")
        XCTAssertEqual(state.displayOutput.tone, .muted)
        state.recordFailure("ssh lost")
        XCTAssertEqual(state.displayOutput.tone, .err)
        XCTAssertEqual(state.displayOutput.text, "…")
        XCTAssertEqual(state.displayOutput.tooltip, "ssh lost")

        state.recordSuccess(out)
        XCTAssertEqual(state.consecutiveFailures, 0)
        XCTAssertEqual(state.displayOutput.text, " main")
    }

    func testWaybarConfigJSONCImporterImportsOnlyCustomModulesInOrder() throws {
        let jsonc = #"""
        {
          // Stock Omarchy waybar config
          "modules-left": ["hyprland/workspaces", "custom/omarchy"],
          "modules-center": ["clock", "custom/weather"],
          "modules-right": ["pulseaudio", "battery", "tray", "custom/uptime", "custom/weather"],
          "clock": { "format": "{:%H:%M}" },
          "custom/omarchy": {
            "exec": "echo '{\"text\":\"arch\"}'",
            "return-type": "json",
            "interval": 30,
          },
          "custom/weather": {
            "exec": "weather-probe",
            "return-type": "json",
            "interval": 1,
            "on-click": "wttr-tui",
            "on-click-right": "wttr-tui --detail"
          },
          "custom/uptime": {
            "exec": "uptime -p",
            "interval": 5,
            "format": "↑ {}",
          },
        }
        """#
        let imported = try WaybarConfigImporter.parseCustomModules(from: jsonc, hostAlias: "devbox")
        XCTAssertEqual(imported.map(\.moduleKey), ["custom/omarchy", "custom/weather", "custom/uptime"])
        XCTAssertEqual(imported[1].effectiveInterval, 2)
        XCTAssertEqual(imported[1].onClick, "wttr-tui")
        XCTAssertEqual(imported[1].onClickRight, "wttr-tui --detail")
        XCTAssertEqual(imported[2].format, "↑ {}")

        let local = [
            WaybarWidgetDefinition(name: "weather", exec: "local-weather", returnType: "json", interval: 15),
            WaybarWidgetDefinition(name: "custom/deploy", exec: "deploy-status", returnType: "json", interval: 20)
        ]
        let merged = WaybarWidgetRegistry.merge(local: local, imported: imported)
        XCTAssertEqual(merged.map(\.moduleKey), ["custom/omarchy", "custom/weather", "custom/uptime", "custom/deploy"])
        XCTAssertEqual(merged[1].exec, "local-weather")
    }

    func testHostTelemetryFormatsWithoutAndWithGPUAndEnforcesThresholds() throws {
        let normal = try XCTUnwrap(HostTelemetry.parseOutput("cpu=12 mem_used_kb=3250585 mem_total_kb=16777216 gpu=none\n"))
        XCTAssertEqual(normal.text, "CPU 12% · RAM 3.1G")
        XCTAssertEqual(normal.tone, .fg)
        XCTAssertTrue(normal.tooltip?.contains("Click: btop") == true)

        let withGPU = try XCTUnwrap(HostTelemetry.parseOutput("cpu=45 mem_used_kb=8388608 mem_total_kb=16777216 gpu=82\n"))
        XCTAssertEqual(withGPU.text, "CPU 45% · RAM 8.0G · GPU 82%")
        XCTAssertEqual(withGPU.tone, .warn)

        let criticalRAM = try XCTUnwrap(HostTelemetry.parseOutput("cpu=10 mem_used_kb=16000000 mem_total_kb=16777216 gpu=20\n"))
        XCTAssertEqual(criticalRAM.tone, .err)

        let criticalCPU = try XCTUnwrap(HostTelemetry.parseOutput("cpu=95 mem_used_kb=1048576 mem_total_kb=16777216 gpu=none\n"))
        XCTAssertEqual(criticalCPU.tone, .err)
    }

    func testConfigDecodesWaybarImportAndWidgetsArrayOrObject() throws {
        let arrayJSON = Data(#"""
        {
          "hosts": [{ "name": "box", "hostname": "box.local", "username": "dev", "waybar": { "import": true } }],
          "widgets": [{ "name": "uptime", "exec": "uptime", "return-type": "json", "interval": 5 }]
        }
        """#.utf8)
        let cfg1 = try JSONDecoder().decode(Config.self, from: arrayJSON)
        XCTAssertEqual(cfg1.hosts?.first?.waybarImport, true)
        XCTAssertEqual(cfg1.widgets?.items.count, 1)
        XCTAssertNil(cfg1.widgets?.telemetry)

        let objJSON = Data(#"""
        {
          "widgets": { "telemetry": false, "items": [{ "name": "disk", "exec": "df -h /" }] }
        }
        """#.utf8)
        let cfg2 = try JSONDecoder().decode(Config.self, from: objJSON)
        XCTAssertEqual(cfg2.widgets?.telemetry, false)
        XCTAssertEqual(cfg2.widgets?.items.first?.canonicalName, "disk")
    }
}
