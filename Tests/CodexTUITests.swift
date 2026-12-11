import XCTest

final class CodexTUITests: XCTestCase {

    // MARK: - Visual-Row Editor Tests

    func testEditorWordWrapVerticalGoalHistorySelectionAndPaste() {
        var ed = CodexTUIEditor()
        // 1. Word wrap + visual-row Up/Down preserving goal column
        ed.setText("alpha beta gamma delta epsilon", cursorAtEnd: true)
        let rows = CodexTUIEditor.layout(value: ed.value, width: 12)
        XCTAssertGreaterThanOrEqual(rows.count, 3)

        // Move to col 4 on last row, then moveUp twice preserving goal
        ed.moveRowStart(select: false, width: 12)
        for _ in 0..<4 { ed.moveRight(select: false) }
        let startPos = CodexTUIEditor.posOf(rows: rows, value: ed.value, at: ed.cursor)
        XCTAssertEqual(startPos.col, 4)

        ed.moveUp(select: false, width: 12)
        let midPos = CodexTUIEditor.posOf(rows: rows, value: ed.value, at: ed.cursor)
        XCTAssertEqual(midPos.row, startPos.row - 1)
        XCTAssertEqual(midPos.col, 4)
        XCTAssertEqual(ed.goalCol, 4)

        // 2. Word jumps + Row edges
        ed.moveRowStart(select: false, width: 12)
        XCTAssertEqual(CodexTUIEditor.posOf(rows: rows, value: ed.value, at: ed.cursor).col, 0)
        ed.moveWordRight(select: false)
        let afterWord = ed.cursor
        ed.moveWordLeft(select: false)
        XCTAssertLessThan(ed.cursor, afterWord)

        // 3. Selection via Shift+Arrows, cut, and typing replacement
        ed.setText("hello world", cursorAtEnd: true)
        for _ in 0..<5 { ed.moveLeft(select: true) }
        XCTAssertEqual(ed.selectedText(), "world")
        XCTAssertEqual(ed.cutSelection(), "world")
        XCTAssertEqual(ed.value, "hello ")

        ed.moveWordLeft(select: true)
        ed.insert("codex ")
        XCTAssertEqual(ed.value, "codex ")

        // 4. History recall at top/bottom row + draft restore
        ed.commitToHistory("first prompt")
        ed.commitToHistory("second prompt")
        ed.setText("wip draft", cursorAtEnd: true)
        ed.moveUp(select: false, width: 40)
        XCTAssertEqual(ed.value, "second prompt")
        ed.moveUp(select: false, width: 40)
        XCTAssertEqual(ed.value, "first prompt")
        ed.moveDown(select: false, width: 40)
        XCTAssertEqual(ed.value, "second prompt")
        ed.moveDown(select: false, width: 40)
        XCTAssertEqual(ed.value, "wip draft")

        // 5. Giant paste viewport windowing (`maxRows` + `viewTop`)
        let twentyLines = (1...20).map { "line \($0)" }.joined(separator: "\n")
        ed.clear()
        ed.insert(twentyLines)
        let lay = ed.visibleLayout(width: 40, maxRows: 6)
        XCTAssertEqual(lay.allRows.count, 20)
        XCTAssertEqual(lay.visibleRows.count, 6)
        XCTAssertEqual(lay.viewTop, 14)
        XCTAssertEqual(lay.cursorRow, 5)
    }

    func testKeyDecoderBracketedPasteModifiersAndUTF8() {
        var dec = CodexTUIKeyDecoder()
        let keys1 = dec.decode(Data("\u{1B}[200~line1\nline2\u{1B}[201~".utf8))
        XCTAssertEqual(keys1, [.paste("line1\nline2")])

        // Split bracketed paste across two chunks
        let k2a = dec.decode(Data("\u{1B}[200~partA".utf8))
        XCTAssertTrue(k2a.isEmpty)
        let k2b = dec.decode(Data("\npartB\u{1B}[201~".utf8))
        XCTAssertEqual(k2b, [.paste("partA\npartB")])

        // Shift+Left, Opt+Right, Shift+Enter (Kitty & Alt+CR), Ctrl+O
        XCTAssertEqual(dec.decode(Data("\u{1B}[1;2D".utf8)), [.left(shift: true, word: false)])
        XCTAssertEqual(dec.decode(Data("\u{1B}[1;3C".utf8)), [.right(shift: false, word: true)])
        XCTAssertEqual(dec.decode(Data("\u{1B}[13;2u".utf8)), [.shiftEnter])
        XCTAssertEqual(dec.decode(Data("\u{1B}\r".utf8)), [.shiftEnter])
        XCTAssertEqual(dec.decode(Data([0x0F])), [.ctrlO])
        XCTAssertEqual(dec.decode(Data("café 🚀".utf8)), [.text("café 🚀")])
    }

    // MARK: - Markdown & Code/Link Extraction

    func testMarkdownRendersInlineCodeBlocksDiffsTablesAndExtractsNumberedRefs() {
        let md = """
        # Heading **Title**
        Use `foo_bar*baz` with **bold** and *italic* and [OpenAI](https://openai.com/docs) plus https://example.org/run.

        - item one
        > quoted thought

        | Col A | Col B |
        | --- | --- |
        | 1 | 2 |

        ```python
        print("hello")
        ```

        ```diff
        +added line
        -removed line
        ```
        """
        let tints = CodexTUITints(bandBG: 0x202030, diffAddBG: 0x102810, diffDelBG: 0x281010, isLight: false)
        let rendered = CodexTUIMarkdown.render(md, blockBase: 2, linkBase: 1, tints: tints)
        let plain = CodexTUIWidth.stripANSI(rendered.text)

        XCTAssertTrue(plain.contains("Heading Title"))
        XCTAssertTrue(plain.contains("foo_bar*baz"))
        XCTAssertTrue(plain.contains("• item one"))
        XCTAssertTrue(plain.contains("│ quoted thought"))
        XCTAssertTrue(plain.contains("Col A  │  Col B"))
        XCTAssertTrue(plain.contains("python · 3   [ copy ]"))
        XCTAssertTrue(plain.contains("diff · 4   [ copy ]"))

        XCTAssertEqual(rendered.codeBlocks.count, 2)
        XCTAssertEqual(rendered.codeBlocks[0], .init(number: 3, lang: "python", code: #"print("hello")"#))
        XCTAssertEqual(rendered.codeBlocks[1].number, 4)
        XCTAssertEqual(rendered.codeBlocks[1].lang, "diff")

        XCTAssertEqual(rendered.links.count, 2)
        XCTAssertEqual(rendered.links[0], .init(number: 2, label: "OpenAI", url: "https://openai.com/docs"))
        XCTAssertEqual(rendered.links[1], .init(number: 3, label: "https://example.org/run", url: "https://example.org/run"))

        // Diff lines carry green/red SGR + 24-bit soft tint
        XCTAssertTrue(rendered.text.contains("\u{1B}[48;2;16;40;16m"))
        XCTAssertTrue(rendered.text.contains("\u{1B}[48;2;40;16;16m"))
    }

    // MARK: - Rounded Card & Narrow Width Clamp

    func testRoundedCardExactWidthAndNarrowColumnGracefulClamp() {
        for width in [80, 52, 40, 28] {
            let lines = CodexTUICard.renderCard(
                width: width,
                dim: true,
                title: [.s("codex", color: .accent, bold: true), .s(" · GPT-6-Astra", dim: true)],
                right: [.s("~/ipad/very/long/project/path", dim: true)],
                foot: [.s("/ commands · ⏎ send · ctrl+o steps", dim: true)],
                footR: [.s("t_12345678", dim: true)],
                body: [[.s("❯ ", color: .accent, bold: true), .s("hello world")]]
            )
            XCTAssertEqual(lines.count, 3)
            for line in lines {
                // 1-cell left margin + exact `width` card columns
                XCTAssertEqual(CodexTUIWidth.displayWidth(line), width + 1, "Width mismatch at \(width): \(CodexTUIWidth.stripANSI(line))")
            }
            let topPlain = CodexTUIWidth.stripANSI(lines[0])
            XCTAssertTrue(topPlain.contains("╭─"))
            XCTAssertTrue(topPlain.contains("─╮"))
            XCTAssertTrue(topPlain.contains("codex"), "Title must survive narrow clamp at width \(width)")
        }
    }

    // MARK: - State Machine, Live-Region Erase Math, Cursor Parking, Folding, Queueing & Slash Palette

    func testStateStartHeaderStaticEmitCursorParkingAndExit() {
        var state = CodexTUIState(cols: 80, rows: 24, cwd: "/workspace", model: "gpt-6-astra", tints: .ansi16)
        let start = state.startFrame()
        let startPlain = CodexTUIWidth.stripANSI(start.ansiOutput)

        XCTAssertTrue(start.ansiOutput.contains(CodexTUIState.syncStart))
        XCTAssertTrue(start.ansiOutput.contains(CodexTUIState.syncEnd))
        XCTAssertTrue(start.ansiOutput.contains(CodexTUIState.bracketedPasteOn))
        XCTAssertTrue(startPlain.contains("◆  c o d e x"))
        XCTAssertTrue(startPlain.contains("~/ipad · local linux (riscv64)"))
        XCTAssertTrue(startPlain.contains("╭─ codex · GPT-6-Astra"))
        XCTAssertTrue(state.cursorParked)
        // Caret sits at col 6 (1-based after " │ ❯ ") on empty composer
        XCTAssertEqual(state.lastParkedCursor?.col, 6)

        // Type "abc" -> cursor parks at col 9 and live region erases previous lines in place
        let typed = state.handleRawInput(Data("abc".utf8))
        XCTAssertTrue(typed.ansiOutput.contains(CodexTUIState.cursorRestore))
        XCTAssertTrue(typed.ansiOutput.contains("\u{1B}[2K\u{1B}[1A"))
        XCTAssertEqual(state.lastParkedCursor?.col, 9)

        // Submit -> emits user band ONCE into static scrollback + requests sendPrompt
        let submitted = state.handleRawInput(Data("\r".utf8), now: 100.0)
        XCTAssertEqual(submitted.actions, [.sendPrompt(text: "abc", interruptActive: false)])
        XCTAssertTrue(state.isRunningTurn)

        // Exit cleans live composer and turns off bracketed paste
        let exitSeq = state.renderExitSequence()
        XCTAssertTrue(exitSeq.contains(CodexTUIState.bracketedPasteOff))
        XCTAssertTrue(exitSeq.contains(CodexTUIState.cursorShow))
        XCTAssertEqual(state.liveLineCount, 0)
    }

    func testStreamingHeightCapToolFoldCtrlOAndReceiptCard() {
        var state = CodexTUIState(cols: 76, rows: 18, cwd: "/workspace", model: "gpt-6-astra", tints: .ansi16)
        _ = state.startFrame()
        _ = state.beginTurn(prompt: "fix tests", now: 10.0)

        // Emit 6 tool steps -> live card caps at 4 shown ("… 2 earlier steps")
        for i in 1...6 {
            _ = state.applyCodexEvent(
                .itemStarted(.commandExecution(id: "c\(i)", command: "pytest test_\(i).py", output: "", exitCode: nil, status: .inProgress)),
                now: 10.0 + Double(i) * 0.2
            )
            _ = state.applyCodexEvent(
                .itemCompleted(.commandExecution(id: "c\(i)", command: "pytest test_\(i).py", output: "ok", exitCode: 0, status: .completed)),
                now: 10.0 + Double(i) * 0.2 + 0.1
            )
        }
        // Stream a 40-line reply inside an 18-row viewport -> live height MUST stay <= rows!
        let longReply = (1...40).map { "Streaming line number \($0)" }.joined(separator: "\n")
        let streamFrame = state.applyCodexEvent(.itemUpdated(.agentMessage(id: "m1", text: longReply)), now: 12.0)
        XCTAssertLessThanOrEqual(state.liveLineCount, state.rows, "Live region must never overflow viewport height")
        let streamPlain = CodexTUIWidth.stripANSI(streamFrame.ansiOutput)
        XCTAssertTrue(streamPlain.contains("lines above (shown whole when it finishes)") || state.liveLineCount <= state.rows)
        XCTAssertTrue(streamPlain.contains("2 earlier steps"))

        // Complete turn -> emits collapsed fold line + full reply + rounded receipt card with tokens & sparkline
        let doneFrame = state.applyCodexEvent(
            .turnCompleted(usage: CodexTurnUsage(inputTokens: 1200, cachedInputTokens: 200, outputTokens: 642)),
            now: 14.2
        )
        let donePlain = CodexTUIWidth.stripANSI(doneFrame.ansiOutput)
        XCTAssertFalse(state.isRunningTurn)
        XCTAssertTrue(donePlain.contains("╰ 6 steps"))
        XCTAssertTrue(donePlain.contains("● done"))
        XCTAssertTrue(donePlain.contains("1,842 tokens"))
        XCTAssertTrue(donePlain.contains("Streaming line number 1"))
        XCTAssertTrue(donePlain.contains("Streaming line number 40"))

        // Ctrl+O toggles expanded step list on historical fold cleanly
        XCTAssertFalse(state.stepsExpanded)
        let expandedFrame = state.handleRawInput(Data([0x0F]), now: 15.0)
        XCTAssertTrue(state.stepsExpanded)
        XCTAssertTrue(CodexTUIWidth.stripANSI(expandedFrame.ansiOutput).contains("pytest test_1.py"))
    }

    func testQueuedFollowUpAnd60msSendNowBounceGuard() {
        var state = CodexTUIState(cols: 80, rows: 24, cwd: "/workspace")
        _ = state.startFrame()
        _ = state.beginTurn(prompt: "turn 1", now: 100.0)

        // Type & submit while turn 1 is running -> queues in outbox (no immediate sendPrompt)
        _ = state.handleRawInput(Data("follow up\r".utf8), now: 100.5)
        XCTAssertEqual(state.outbox.count, 1)
        XCTAssertEqual(state.outbox[0].text, "follow up")

        // Enter within 30ms (< 60ms bounce guard) -> ignored!
        let bounced = state.handleRawInput(Data("\r".utf8), now: 100.53)
        XCTAssertTrue(bounced.actions.isEmpty)
        XCTAssertEqual(state.outbox.count, 1)

        // Enter after 100ms (>= 60ms) -> interrupts active turn and sends queued prompt immediately!
        let sentNow = state.handleRawInput(Data("\r".utf8), now: 100.65)
        XCTAssertEqual(sentNow.actions, [.sendPrompt(text: "follow up", interruptActive: true)])
        XCTAssertTrue(state.outbox.isEmpty)
    }

    func testSlashPaletteCopyOpenLoginResumeAndResize() {
        var state = CodexTUIState(cols: 80, rows: 24, cwd: "/workspace")
        _ = state.startFrame()

        // Typing "/" opens slash palette; Down/Tab/Esc behave cleanly
        let fSlash = state.handleRawInput(Data("/".utf8))
        XCTAssertEqual(state.activePaletteMatches.count, CodexTUISlashCatalog.commands.count)
        XCTAssertTrue(CodexTUIWidth.stripANSI(fSlash.ansiOutput).contains("╭─ commands"))

        _ = state.handleRawInput(Data("\u{1B}[B".utf8)) // Down -> /resume
        XCTAssertEqual(state.paletteSelected, 1)
        _ = state.handleRawInput(Data("\u{1B}".utf8)) // Esc dismisses
        XCTAssertTrue(state.activePaletteMatches.isEmpty)

        // Double slash "//hello" submits literal "/hello"
        _ = state.handleRawInput(Data("\u{15}//hello\r".utf8), now: 200.0)
        XCTAssertEqual(state.items.last, .user(text: "/hello"))

        // Finish assistant reply with code block #1 & link #1
        let reply = "See [Guide](https://example.com/guide)\n```swift\nlet x = 42\n```"
        _ = state.applyCodexEvent(.itemCompleted(.agentMessage(id: "a1", text: reply)), now: 201.0)
        _ = state.applyCodexEvent(.turnCompleted(usage: nil), now: 201.5)

        // /copy 1 copies code block #1; /open 1 opens link #1
        let copyFrame = state.handleRawInput(Data("/copy 1\r".utf8), now: 202.0)
        XCTAssertEqual(copyFrame.actions, [.copyText("let x = 42", notice: "Copied code block #1")])

        let openFrame = state.handleRawInput(Data("/open 1\r".utf8), now: 202.5)
        XCTAssertEqual(openFrame.actions, [.openURL("https://example.com/guide")])

        // /login displays rounded sign-in card
        let loginFrame = state.handleRawInput(Data("/login\r".utf8), now: 203.0)
        XCTAssertEqual(loginFrame.actions, [.startLogin])
        let withCode = state.setLoginOverlay(url: "https://auth.openai.com/codex/device", code: "ABCD-12345", running: true)
        XCTAssertTrue(CodexTUIWidth.stripANSI(withCode.ansiOutput).contains("sign in with ChatGPT"))
        XCTAssertTrue(CodexTUIWidth.stripANSI(withCode.ansiOutput).contains("ABCD-12345"))
        _ = state.dismissLoginOverlay(authenticated: true)

        // Resize clears screen and re-emits at new width
        let resized = state.handleResize(cols: 46, rows: 20)
        XCTAssertEqual(state.cols, 46)
        XCTAssertEqual(state.rows, 20)
        XCTAssertTrue(resized.ansiOutput.contains("\u{1B}[2J\u{1B}[3J\u{1B}[H"))
    }

    func testDefaultModelSlashModelPickerAndRapid30HzBackspaceLatency() {
        var state = CodexTUIState(cols: 80, rows: 24, cwd: "/workspace")
        _ = state.startFrame()
        XCTAssertEqual(state.modelSlug, "gpt-6-astra")
        XCTAssertEqual(state.modelName, "GPT-6-Astra")

        // Feed a dynamic 11-model account catalog to verify scrolling + per-model effort cycling
        let dynModels = (1...11).map { idx -> CodexModelOption in
            if idx == 1 {
                return CodexModelOption(slug: "gpt-6-astra", displayName: "GPT-6-Astra", description: "Flagship", priority: 1, defaultEffort: "medium", supportedEfforts: ["low", "medium", "high"])
            } else if idx == 2 {
                return CodexModelOption(slug: "gpt-5.4", displayName: "GPT-5.4", description: "General", priority: 2, defaultEffort: "low", supportedEfforts: ["low", "medium", "high", "xhigh"])
            }
            return CodexModelOption(slug: "gpt-model-\(idx)", displayName: "GPT-Model-\(idx)", description: "Model \(idx)", priority: idx, defaultEffort: "medium", supportedEfforts: ["low", "medium"])
        }
        _ = state.updateModelCatalog(CodexModelCatalog(source: .accountCache, models: dynModels))

        // /model opens scrollable rounded model picker & requests background catalog refresh
        let openPicker = state.handleRawInput(Data("/model\r".utf8))
        XCTAssertEqual(openPicker.actions, [.requestModelCatalogRefresh])
        let pickerPlain = CodexTUIWidth.stripANSI(openPicker.ansiOutput)
        XCTAssertTrue(pickerPlain.contains("╭─ models"))
        XCTAssertTrue(pickerPlain.contains("account · 11"))
        XCTAssertTrue(pickerPlain.contains("gpt-6-astra"))
        XCTAssertTrue(pickerPlain.contains("effort"))

        // Down -> selects gpt-5.4 (preserves supported medium); Right cycles effort (medium -> high); Enter applies both!
        _ = state.handleRawInput(Data("\u{1B}[B".utf8))
        _ = state.handleRawInput(Data("\u{1B}[C".utf8)) // medium -> high
        let picked = state.handleRawInput(Data("\r".utf8))
        XCTAssertEqual(state.modelSlug, "gpt-5.4")
        XCTAssertEqual(state.modelName, "GPT-5.4")
        XCTAssertEqual(state.reasoningEffort, "high")
        XCTAssertEqual(picked.actions, [.selectModel(slug: "gpt-5.4", effort: "high")])
        let pickedPlain = CodexTUIWidth.stripANSI(picked.ansiOutput)
        XCTAssertTrue(pickedPlain.contains("GPT-5.4 · high"))

        // Direct `/effort low` updates reasoning effort on active model
        let effLow = state.handleRawInput(Data("/effort low\r".utf8))
        XCTAssertEqual(state.reasoningEffort, "low")
        XCTAssertEqual(effLow.actions, [.selectModel(slug: "gpt-5.4", effort: "low")])

        // Direct `/model gpt-6-astra high` switches both model and effort in one command
        let back = state.handleRawInput(Data("/model gpt-6-astra high\r".utf8))
        XCTAssertEqual(state.modelSlug, "gpt-6-astra")
        XCTAssertEqual(state.reasoningEffort, "high")
        XCTAssertEqual(back.actions, [.selectModel(slug: "gpt-6-astra", effort: "high")])

        // `/effort default` clears explicit effort override
        let effReset = state.handleRawInput(Data("/effort default\r".utf8))
        XCTAssertNil(state.reasoningEffort)
        XCTAssertEqual(effReset.actions, [.selectModel(slug: "gpt-6-astra", effort: nil)])

        // 30 consecutive rapid Backspace (0x7F) repeats delete cleanly at < 1.0 ms avg
        _ = state.handleRawInput(Data("012345678901234567890123456789".utf8))
        XCTAssertEqual(state.editor.value.count, 30)
        let t0 = Date()
        for _ in 0..<30 {
            _ = state.handleRawInput(Data([0x7F]))
        }
        let elapsedMs = Date().timeIntervalSince(t0) * 1000.0
        XCTAssertEqual(state.editor.value, "")
        XCTAssertLessThan(elapsedMs / 30.0, 1.0, "Per-backspace redraw exceeded 1 ms (\(elapsedMs / 30.0) ms)")
    }

    func testDoubleErrorAndTurnFailedDeduplicatesErrorLineAndReceipt() {
        var state = CodexTUIState(cols: 80, rows: 24, cwd: "/workspace")
        _ = state.startFrame()
        _ = state.beginTurn(prompt: "test unsupported model", now: 100.0)

        let errMsg = "The 'gpt-6.1-terra' model is not supported when using Codex with a ChatGPT account."
        let f1 = state.applyCodexEvent(.error(message: errMsg), now: 120.3)
        let plain1 = CodexTUIWidth.stripANSI(f1.ansiOutput)
        let unwrapped1 = plain1.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        XCTAssertTrue(unwrapped1.contains(errMsg))
        XCTAssertTrue(plain1.contains("failed"))
        XCTAssertFalse(state.isRunningTurn)

        // Codex CLI immediately emits trailing `turn.failed` with the identical message -> MUST be suppressed!
        let f2 = state.applyCodexEvent(.turnFailed(message: errMsg), now: 120.35)
        XCTAssertEqual(f2.ansiOutput, "")
        XCTAssertTrue(f2.actions.isEmpty)

        let errorItems = state.items.filter { if case .error = $0 { return true }; return false }
        let receiptItems = state.items.filter { if case .receipt = $0 { return true }; return false }
        XCTAssertEqual(errorItems.count, 1, "Expected exactly 1 error item, got \(errorItems.count)")
        XCTAssertEqual(receiptItems.count, 1, "Expected exactly 1 failed receipt, got \(receiptItems.count)")

        // Starting a new turn clears dedupe so a fresh error on Turn 2 renders once cleanly.
        _ = state.beginTurn(prompt: "retry", now: 130.0)
        let f3 = state.applyCodexEvent(.turnFailed(message: errMsg), now: 131.5)
        let unwrapped3 = CodexTUIWidth.stripANSI(f3.ansiOutput).split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        XCTAssertTrue(unwrapped3.contains(errMsg))
        let errorItems2 = state.items.filter { if case .error = $0 { return true }; return false }
        XCTAssertEqual(errorItems2.count, 2)
    }

    func testMultilineBashCommandNeverCorruptsLiveLinesOrWidthAndFoldPolishOnProbeExit1() {
        // 1. CodexEventParser.cleanShellCommand sanitizes multi-line bash heredocs to a clean single line
        let multilineRaw = "/bin/sh -lc 'python3 - <<\'PY\'\nimport json\nprint(1)\nPY'"
        let cleaned = CodexEventParser.cleanShellCommand(multilineRaw)
        XCTAssertFalse(cleaned.contains("\n"))
        XCTAssertFalse(cleaned.contains("\r"))
        XCTAssertTrue(cleaned.contains("python3 - <<'PY' import json print(1) PY"))

        // 2. Feeding raw multi-line command_execution directly into CodexTUIState preserves ironclad liveLineCount & width!
        var state = CodexTUIState(cols: 76, rows: 24, cwd: "/workspace")
        _ = state.startFrame()
        _ = state.beginTurn(prompt: "draw omarchy", now: 100.0)

        let rawMultilineCmd = "python3 - <<'PY'\nimport json\n\tprint(1)\r\nPY"
        let workingFrame = state.applyCodexEvent(
            .itemStarted(.commandExecution(id: "c1", command: rawMultilineCmd, output: "", exitCode: nil, status: .inProgress)),
            now: 101.0
        )
        XCTAssertFalse(workingFrame.ansiOutput.isEmpty)

        let builtDuringTurn = state.buildLiveLines()
        XCTAssertEqual(state.liveLineCount, builtDuringTurn.lines.count, "liveLineCount must match built.lines.count exactly")
        for (idx, line) in builtDuringTurn.lines.enumerated() {
            XCTAssertFalse(line.contains("\n"), "Live line \(idx) must never contain embedded LF")
            XCTAssertFalse(line.contains("\r"), "Live line \(idx) must never contain embedded CR")
            let plain = CodexTUIWidth.stripANSI(line)
            XCTAssertLessThanOrEqual(CodexTUIWidth.displayWidth(plain), state.cols, "Live line \(idx) exceeded cols: \(plain)")
        }
        // Verify working card borders stayed intact on every row containing the command
        let plainWorking = builtDuringTurn.lines.map(CodexTUIWidth.stripANSI)
        XCTAssertTrue(plainWorking.contains { $0.contains("python3 - <<'PY'") && $0.hasSuffix("│") })

        // 3. Exploratory probe step exits with code 1, followed by succeeded turn.completed ->
        //    eraseLiveRegion matches exact liveLineCount AND fold line does NOT emit conflicting red ✗ above green ● done!
        let prevLiveCount = state.liveLineCount
        _ = state.applyCodexEvent(
            .itemCompleted(.commandExecution(id: "c1", command: rawMultilineCmd, output: "", exitCode: 1, status: .failed)),
            now: 102.0
        )
        _ = state.applyCodexEvent(.itemCompleted(.agentMessage(id: "a1", text: "All done!")), now: 102.5)
        let doneFrame = state.applyCodexEvent(.turnCompleted(usage: nil), now: 103.0)

        let expectedRewind = String(repeating: "\u{1B}[2K\u{1B}[1A", count: max(0, prevLiveCount - 1))
        XCTAssertTrue(doneFrame.ansiOutput.contains(expectedRewind), "eraseLiveRegion must rewind exact liveLineCount - 1 rows")
        let builtAfterDone = state.buildLiveLines()
        XCTAssertEqual(state.liveLineCount, builtAfterDone.lines.count)
        for line in builtAfterDone.lines {
            XCTAssertFalse(line.contains("\n"))
            XCTAssertFalse(line.contains("\r"))
        }

        // Fold line for succeeded turn with an exploratory probe error must NOT show red ✗ above green ● done!
        let foldLinePlain = CodexTUIWidth.stripANSI(doneFrame.ansiOutput)
        XCTAssertTrue(foldLinePlain.contains("╰ "))
        XCTAssertTrue(foldLinePlain.contains("● done"))
        XCTAssertFalse(foldLinePlain.contains("✗"), "Succeeded turn fold line must not render conflicting red ✗ above ● done")
    }
}
