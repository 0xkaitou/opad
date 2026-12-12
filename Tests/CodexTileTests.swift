import XCTest

final class CodexTileTests: XCTestCase {

    func testJSONLEventParserHandlesRealStreamAndPartialChunks() {
        let lines = [
            #"{"type":"thread.started","thread_id":"01a26503-167a-7cd2-891a-7de2b720624c"}"#,
            #"{"type":"turn.started"}"#,
            #"{"type":"item.started","item":{"id":"item_0","type":"command_execution","command":"/bin/bash -lc 'echo JSONL_EXEC_OK'","aggregated_output":"","exit_code":null,"status":"in_progress"}}"#,
            #"{"type":"item.completed","item":{"id":"item_0","type":"command_execution","command":"/bin/bash -lc 'echo JSONL_EXEC_OK'","aggregated_output":"JSONL_EXEC_OK\n","exit_code":0,"status":"completed"}}"#,
            #"{"type":"item.completed","item":{"id":"item_1","type":"reasoning","text":"Checking workspace state"}}"#,
            #"{"type":"item.completed","item":{"id":"item_2","type":"agent_message","text":"Workspace 5 has 2 tiles."}}"#,
            #"{"type":"item.completed","item":{"id":"item_3","type":"file_change","changes":[{"path":"README.md","kind":"update"}],"status":"completed"}}"#,
            #"{"type":"unknown.future.event","foo":"bar"}"#,
            "not json chatter at all",
            #"{"type":"turn.completed","usage":{"input_tokens":25,"cached_input_tokens":4,"output_tokens":18}}"#
        ]
        let payload = Data((lines.joined(separator: "\n") + "\n").utf8)

        // Feed 7 bytes at a time to exercise arbitrary TCP/pipe chunk boundaries
        var parser = CodexEventParser()
        var events: [CodexEvent] = []
        var offset = 0
        while offset < payload.count {
            let end = min(payload.count, offset + 7)
            events.append(contentsOf: parser.append(payload.subdata(in: offset..<end)))
            offset = end
        }
        events.append(contentsOf: parser.finish())

        XCTAssertEqual(events.count, 8)
        XCTAssertEqual(events[0], .threadStarted(threadId: "01a26503-167a-7cd2-891a-7de2b720624c"))
        XCTAssertEqual(events[1], .turnStarted)
        XCTAssertEqual(events[2], .itemStarted(.commandExecution(
            id: "item_0", command: "echo JSONL_EXEC_OK", output: "", exitCode: nil, status: .inProgress
        )))
        XCTAssertEqual(events[3], .itemCompleted(.commandExecution(
            id: "item_0", command: "echo JSONL_EXEC_OK", output: "JSONL_EXEC_OK\n", exitCode: 0, status: .completed
        )))
        XCTAssertEqual(events[4], .itemCompleted(.reasoning(id: "item_1", text: "Checking workspace state")))
        XCTAssertEqual(events[5], .itemCompleted(.agentMessage(id: "item_2", text: "Workspace 5 has 2 tiles.")))
        XCTAssertEqual(events[6], .itemCompleted(.fileChange(id: "item_3", summary: "update README.md", status: .completed)))
        XCTAssertEqual(events[7], .turnCompleted(usage: CodexTurnUsage(inputTokens: 25, cachedInputTokens: 4, outputTokens: 18)))
    }

    func testJSONLEventParserHandlesErrorsAndMalformedLinesSafely() {
        XCTAssertEqual(CodexEventParser.parseLine(""), .ignored)
        XCTAssertEqual(CodexEventParser.parseLine("{broken json"), .ignored)
        XCTAssertEqual(
            CodexEventParser.parseLine(#"{"type":"turn.failed","error":{"message":"Rate limited"}}"#),
            .turnFailed(message: "Rate limited")
        )
        XCTAssertEqual(
            CodexEventParser.parseLine(#"{"type":"error","message":"Network offline"}"#),
            .error(message: "Network offline")
        )
        XCTAssertEqual(CodexEventParser.cleanShellCommand("/bin/sh -lc 'opad-ctl state'"), "opad-ctl state")
        XCTAssertEqual(CodexEventParser.cleanShellCommand("ls -la ~/ipad"), "ls -la ~/ipad")
    }

    func testDeviceAuthParserExtractsURLCodeAndLoginSuccess() {
        let sample = """
        \u{001B}[1mWelcome to Codex\u{001B}[0m
        1. Open this link in your browser:
           \u{001B}[36mhttps://auth.openai.com/codex/device\u{001B}[0m
        2. Enter this one-time code:
           \u{001B}[1;33mK7PQ-9X2M4\u{001B}[0m
        """
        let parsed = CodexDeviceAuthParser.parse(sample)
        XCTAssertEqual(parsed.verificationURL, "https://auth.openai.com/codex/device")
        XCTAssertEqual(parsed.userCode, "K7PQ-9X2M4")
        XCTAssertFalse(parsed.loggedIn)

        let done = CodexDeviceAuthParser.parse(sample + "\nSuccessfully logged in\n")
        XCTAssertTrue(done.loggedIn)
    }

    func testCommandBuilderEscapesPromptsAndBuildsResumeCommand() {
        XCTAssertEqual(CodexCommandBuilder.shellSingleQuote("it's ok"), "'it'\\''s ok'")

        let defaultTurn = CodexCommandBuilder.turnCommand(prompt: "hi", model: nil)
        XCTAssertEqual(CodexCommandBuilder.defaultModel, "gpt-6-astra")
        XCTAssertTrue(defaultTurn.contains("exec --json --skip-git-repo-check --dangerously-bypass-approvals-and-sandbox -m 'gpt-6-astra' -- 'hi'"))

        let explicitTurn = CodexCommandBuilder.turnCommand(prompt: "hi", model: "gpt-5.4")
        XCTAssertTrue(explicitTurn.contains("-m 'gpt-5.4'"))
        XCTAssertFalse(explicitTurn.contains("-m 'gpt-6-astra'"))

        let turn1 = CodexCommandBuilder.turnCommand(prompt: "what's on workspace 5?", model: "gpt-6-astra")
        XCTAssertTrue(turn1.contains("exec --json --skip-git-repo-check --dangerously-bypass-approvals-and-sandbox"))
        XCTAssertTrue(turn1.contains("-m 'gpt-6-astra'"))
        XCTAssertTrue(turn1.contains("'what'\\''s on workspace 5?'"))
        XCTAssertTrue(turn1.contains("models-direct.json"))
        XCTAssertTrue(turn1.contains("features.remote_models=false"))
        XCTAssertTrue(turn1.contains("approval_policy=\"never\""))

        let turn2 = CodexCommandBuilder.turnCommand(prompt: "switch to it", threadId: "tid-12345")
        XCTAssertTrue(turn2.contains("exec resume --json --skip-git-repo-check --dangerously-bypass-approvals-and-sandbox -m 'gpt-6-astra' 'tid-12345' 'switch to it'"))
        XCTAssertFalse(turn2.contains(" -- 'switch to it'"))
    }

    func testTileKindCodexControlUseMenuAndExecPipeMuxFraming() throws {
        // TileKind Codable round-trip
        let tile = Tile(kind: .codex)
        let encoded = try JSONEncoder().encode(tile)
        let decoded = try JSONDecoder().decode(Tile.self, from: encoded)
        XCTAssertEqual(decoded.kind, .codex)

        // ControlUse / ControlDrive open kind parsing
        let body = Data(#"{"kind":"codex","workspace":2}"#.utf8)
        if case .success(.open(let spec)) = ControlAction.parse(.tileOpen, query: "", body: body) {
            XCTAssertEqual(spec.kind, .codex)
            XCTAssertEqual(spec.workspace, 2)
        } else {
            XCTFail("Expected ControlAction.parse(.tileOpen) to accept kind=codex")
        }
        XCTAssertTrue(ControlAction.OpenKind.allCases.contains(.codex))

        // Omarchy Menu catalog + Dock pin ID + BarGlyph
        let menuRoot = OmarchyMenuCatalog.buildRoot(context: OmarchyMenuContext(
            webApps: [], tuiApps: [],
            themes: [.init(id: "builtin:tokyo-night", name: "Tokyo Night")],
            activeThemeID: "builtin:tokyo-night", showsHeaders: true, animationsEnabled: true, barHidden: false,
            telemetryEnabled: false, waybarImportEnabled: false, scratchpadVisible: false, monocleActive: false,
            followFocus: false, leader: .option, activeHostName: nil, customWidgets: [], extensions: nil
        ))
        let appsSection = (menuRoot.children ?? []).first { $0.id == "root.apps" }
        let codexItem = (appsSection?.children ?? []).first { $0.id == "apps.codex" }
        XCTAssertNotNil(codexItem)
        XCTAssertEqual(codexItem?.action, OmarchyMenuAction.openCodex)
        XCTAssertEqual(DockModel.pinID(for: .openCodex), TileKind.codex.rawValue)
        XCTAssertFalse(DockGlyph.glyph(.codex).isEmpty)

        // ExecPipe mux framing round-trip
        let frameData = OnDeviceLinuxMuxCodec.encodeExecPipe(sessionId: 9, command: "echo hi", cwd: "/root")
        var muxParser = OnDeviceLinuxMuxParser()
        let frames = muxParser.append(frameData)
        XCTAssertEqual(frames.count, 1)
        XCTAssertEqual(frames[0].type, .execPipe)
        XCTAssertEqual(frames[0].sessionId, 9)
    }

    func testInlineRequestParsingAndOSCScannerChunkBoundaries() {
        let json = #"{"action":"open","cwd":"/workspace","prompt":"check workspace","model":"gpt-6-astra","resume":true}"#
        let b64 = Data(json.utf8).base64EncodedString()

        // Valid parsing with and without "1337;" prefix
        let parsed1 = CodexInlineRequest.parse(oscPayload: "OPadCodex=\(b64)")
        XCTAssertEqual(parsed1, CodexInlineRequest(
            action: "open",
            cwd: "/workspace",
            prompt: "check workspace",
            model: "gpt-6-astra",
            resume: true
        ))
        let parsed2 = CodexInlineRequest.parse(oscPayload: "1337;OPadCodex=\(b64)")
        XCTAssertEqual(parsed2, parsed1)

        // Default cwd fallback + empty prompt/model -> nil
        let minimal = Data(#"{"action":"open","cwd":"","prompt":"","model":"","resume":false}"#.utf8).base64EncodedString()
        XCTAssertEqual(
            CodexInlineRequest.parse(oscPayload: "OPadCodex=\(minimal)"),
            CodexInlineRequest(action: "open", cwd: "/root", prompt: nil, model: nil, resume: false)
        )

        // Malformed payloads safely return nil
        XCTAssertNil(CodexInlineRequest.parse(oscPayload: ""))
        XCTAssertNil(CodexInlineRequest.parse(oscPayload: "OtherKey=\(b64)"))
        XCTAssertNil(CodexInlineRequest.parse(oscPayload: "OPadCodex=!!!not-base64!!!"))
        let wrongAction = Data(#"{"action":"close","cwd":"/root"}"#.utf8).base64EncodedString()
        XCTAssertNil(CodexInlineRequest.parse(oscPayload: "OPadCodex=\(wrongAction)"))

        // Streaming OSC scanner with BEL termination split 1 byte at a time
        let stream = "before\u{1B}]1337;OPadCodex=\(b64)\u{07}after"
        var scanner = CodexInlineOSCScanner()
        var filtered: [UInt8] = []
        var reqs: [CodexInlineRequest] = []
        for byte in Array(stream.utf8) {
            let res = scanner.feed([byte])
            filtered.append(contentsOf: res.filteredBytes)
            reqs.append(contentsOf: res.requests)
        }
        XCTAssertEqual(String(decoding: filtered, as: UTF8.self), "beforeafter")
        XCTAssertEqual(reqs, [parsed1!])

        // ST (\x1B\\) termination + unrelated OSC 2 title preserved untouched
        let stStream = "\u{1B}]2;~/ipad\u{07}hello\u{1B}]1337;OPadCodex=\(minimal)\u{1B}\\world"
        var scanner2 = CodexInlineOSCScanner()
        let res2 = scanner2.feed(Array(stStream.utf8))
        XCTAssertEqual(String(decoding: res2.filteredBytes, as: UTF8.self), "\u{1B}]2;~/ipad\u{07}helloworld")
        XCTAssertEqual(res2.requests.count, 1)
        XCTAssertEqual(res2.requests[0].cwd, "/root")
    }

    func testCommandBuilderWorkingDirectoryAndSlashCommandsAndPaths() {
        let cmdWithCwd = CodexCommandBuilder.turnCommand(
            prompt: "list files",
            model: "gpt-6-astra",
            workingDirectory: "/workspace/my'project"
        )
        XCTAssertTrue(cmdWithCwd.contains("cd '/workspace/my'\\''project' &&"))

        let cmdNoCwd = CodexCommandBuilder.turnCommand(prompt: "hi")
        XCTAssertFalse(cmdNoCwd.contains("cd '"))

        // Slash commands
        XCTAssertEqual(CodexSlashCommand.parse("/exit"), .exit)
        XCTAssertEqual(CodexSlashCommand.parse("  /QUIT  "), .exit)
        XCTAssertEqual(CodexSlashCommand.parse("/q"), .exit)
        XCTAssertEqual(CodexSlashCommand.parse("/new"), .newThread)
        XCTAssertEqual(CodexSlashCommand.parse("/clear"), .newThread)
        XCTAssertNil(CodexSlashCommand.parse("/exit now"))
        XCTAssertNil(CodexSlashCommand.parse("hello world"))

        // Path abbreviation & model display
        XCTAssertEqual(CodexPathFormatter.abbreviate("/root"), "~")
        XCTAssertEqual(CodexPathFormatter.abbreviate("/root/notes"), "~/notes")
        XCTAssertEqual(CodexPathFormatter.abbreviate("/workspace"), "~/ipad")
        XCTAssertEqual(CodexPathFormatter.abbreviate("/workspace/src/"), "~/ipad/src")
        XCTAssertEqual(CodexPathFormatter.abbreviate("/tmp"), "/tmp")
        XCTAssertEqual(CodexPathFormatter.displayModel(nil), "GPT-6-Astra")
        XCTAssertEqual(CodexPathFormatter.displayModel("gpt-6-astra"), "GPT-6-Astra")
    }

    func testDynamicCatalogParserPriorityFilteringSafeDefaultAndReasoningEffort() throws {
        // Real models_cache.json shape with visibility=hide entries + priority ordering
        let rawJSON = #"""
        {
          "source": "account",
          "models": [
            {
              "slug": "codex-auto-review",
              "display_name": "codex-auto-review",
              "description": "Hidden internal review model",
              "visibility": "hide",
              "priority": 0,
              "default_reasoning_level": "medium",
              "supported_reasoning_levels": [{"effort": "medium", "description": "Balanced"}]
            },
            {
              "slug": "gpt-6-astra",
              "display_name": "GPT-6-Astra",
              "description": "Balanced flagship",
              "visibility": "list",
              "priority": 5,
              "default_reasoning_level": "medium",
              "supported_reasoning_levels": [
                {"effort": "low", "description": "Fast"},
                {"effort": "medium", "description": "Balanced"},
                {"effort": "high", "description": "Deep"}
              ]
            },
            {
              "slug": "gpt-6.2-sol",
              "display_name": "gpt-6.2-sol",
              "description": "API-tier flagship",
              "visibility": "list",
              "priority": 1,
              "default_reasoning_level": "low",
              "supported_reasoning_levels": [
                {"effort": "low", "description": "Fast"},
                {"effort": "high", "description": "Deep"},
                {"effort": "xhigh", "description": "Extra high"}
              ]
            }
          ]
        }
        """#
        let accountCat = try XCTUnwrap(CodexCatalogParser.parse(Data(rawJSON.utf8)))
        XCTAssertEqual(accountCat.source, .accountCache)
        XCTAssertEqual(accountCat.models.map(\.slug), ["gpt-6.2-sol", "gpt-6-astra"])
        XCTAssertEqual(accountCat.models[0].supportedEfforts, ["low", "high", "xhigh"])
        XCTAssertEqual(accountCat.models[0].defaultEffort, "low")

        // Account cache honors valid saved preference, else prefers gpt-6-astra if present
        XCTAssertEqual(accountCat.defaultModelSlug(savedPreference: "gpt-6.2-sol"), "gpt-6.2-sol")
        XCTAssertEqual(accountCat.defaultModelSlug(savedPreference: nil), "gpt-6-astra")
        XCTAssertEqual(accountCat.defaultModelSlug(savedPreference: "nonexistent"), "gpt-6-astra")

        // Built-in catalog MUST NOT auto-pick priority-1 API-only gpt-6.2-sol; stays on safe gpt-6-astra!
        let builtinJSON = rawJSON.replacingOccurrences(of: #""source": "account""#, with: #""source": "builtin""#)
        let builtinCat = try XCTUnwrap(CodexCatalogParser.parse(Data(builtinJSON.utf8)))
        XCTAssertEqual(builtinCat.source, .directCatalog)
        XCTAssertEqual(builtinCat.defaultModelSlug(savedPreference: nil), "gpt-6-astra")
        XCTAssertEqual(builtinCat.defaultModelSlug(savedPreference: "gpt-6.2-sol"), "gpt-6.2-sol")

        // Clamping reasoning effort to per-model supportedEfforts
        XCTAssertEqual(accountCat.clampedEffort("xhigh", for: "gpt-6.2-sol"), "xhigh")
        XCTAssertEqual(accountCat.clampedEffort("xhigh", for: "gpt-6-astra"), "medium")
        XCTAssertEqual(accountCat.clampedEffort("high", for: "gpt-6-astra"), "high")
        XCTAssertNil(accountCat.clampedEffort(nil, for: "gpt-6-astra"))

        // turnCommand emits -c model_reasoning_effort when set and omits it when nil
        let cmdWithEffort = CodexCommandBuilder.turnCommand(
            prompt: "hi",
            model: "gpt-6-astra",
            reasoningEffort: "high"
        )
        XCTAssertTrue(cmdWithEffort.contains("-m 'gpt-6-astra'"))
        XCTAssertTrue(cmdWithEffort.contains(#"-c 'model_reasoning_effort="high"'"#))

        let cmdNoEffort = CodexCommandBuilder.turnCommand(prompt: "hi", model: "gpt-6-astra", reasoningEffort: nil)
        XCTAssertFalse(cmdNoEffort.contains("model_reasoning_effort"))

        // listModelsCommand base64-encodes a Python reader checking models_cache.json -> models-direct.json -> codex debug models
        let listCmd = CodexCommandBuilder.listModelsCommand()
        XCTAssertTrue(listCmd.contains("base64 -d | python3 -"))
        let quoteParts = listCmd.components(separatedBy: "'")
        XCTAssertGreaterThanOrEqual(quoteParts.count, 4)
        let decodedPy = String(decoding: try XCTUnwrap(Data(base64Encoded: quoteParts[3])), as: UTF8.self)
        XCTAssertTrue(decodedPy.contains("models_cache.json"))
        XCTAssertTrue(decodedPy.contains("models-direct.json"))
        XCTAssertTrue(decodedPy.contains("\"debug\", \"models\""))
    }

    func testGPT63AstraDisplayPresetsCatalogAndPersistentEffort() throws {
        XCTAssertEqual(CodexCommandBuilder.modelPresets.first, "gpt-6.3-astra")
        XCTAssertEqual(CodexCommandBuilder.defaultModel, "gpt-6-astra")
        XCTAssertEqual(CodexPathFormatter.displayModel("gpt-6.3-astra"), "GPT-6.3-Astra")
        XCTAssertEqual(CodexModelCatalog.fallback.models.first?.slug, "gpt-6.3-astra")
        XCTAssertTrue(CodexModelCatalog.fallback.models.first?.supportedEfforts.contains("persistent") == true)

        let listCmd = CodexCommandBuilder.listModelsCommand()
        XCTAssertTrue(listCmd.contains("_opad_ensure_codex_catalog"))

        let json = """
        {
          "source": "account",
          "models": [
            {
              "slug": "gpt-6-astra",
              "display_name": "GPT-6-Astra",
              "priority": 1,
              "visibility": "list",
              "default_reasoning_level": "low",
              "supported_reasoning_levels": [{"effort": "low"}, {"effort": "high"}]
            },
            {
              "slug": "gpt-6.3-astra",
              "display_name": "GPT-6.3-Astra",
              "description": "Our most capable and intuitive model.",
              "priority": 0,
              "visibility": "list",
              "default_reasoning_level": "low",
              "supported_reasoning_levels": [
                {"effort": "low", "description": "Fast"},
                {"effort": "high", "description": "Deep"},
                {"effort": "persistent", "description": "Keep working on long-running tasks"}
              ]
            }
          ]
        }
        """
        let cat = try XCTUnwrap(CodexCatalogParser.parse(Data(json.utf8)))
        XCTAssertEqual(cat.models.first?.slug, "gpt-6.3-astra")
        XCTAssertEqual(cat.models.first?.displayName, "GPT-6.3-Astra")
        XCTAssertEqual(cat.models.first?.supportedEfforts, ["low", "high", "persistent"])
        XCTAssertEqual(cat.clampedEffort("persistent", for: "gpt-6.3-astra"), "persistent")

        let cmd = CodexCommandBuilder.turnCommand(prompt: "ship it", model: "gpt-6.3-astra", reasoningEffort: "persistent")
        XCTAssertTrue(cmd.contains("-m 'gpt-6.3-astra'"))
        XCTAssertTrue(cmd.contains(#"-c 'model_reasoning_effort="persistent"'"#))
    }
}
