import CoreGraphics
import XCTest

final class ScreenRecorderTests: XCTestCase {
    func testOutputDimensionsAlwaysEvenAndCappedAt1920() {
        // 11-inch iPad Pro landscape (1194x834 @2x -> 2388x1668) caps long edge at 1920 and stays even
        let d1 = ScreenRecorderPolicy.outputDimensions(sourceWidth: 1194, sourceHeight: 834, scale: 2)
        XCTAssertLessThanOrEqual(max(d1.width, d1.height), 1920)
        XCTAssertEqual(d1.width, 1920)
        XCTAssertEqual(d1.width % 2, 0)
        XCTAssertEqual(d1.height % 2, 0)
        XCTAssertGreaterThan(d1.height, 1300)

        // Odd source dimensions round down to even H.264 values
        let d2 = ScreenRecorderPolicy.outputDimensions(sourceWidth: 835, sourceHeight: 1195, scale: 1)
        XCTAssertEqual(d2.width % 2, 0)
        XCTAssertEqual(d2.height % 2, 0)
        XCTAssertEqual(d2.width, 834)
        XCTAssertEqual(d2.height, 1194)

        // Tiny / degenerate dimensions stay >= 2x2 even
        let d3 = ScreenRecorderPolicy.outputDimensions(sourceWidth: 0, sourceHeight: 1, scale: 1)
        XCTAssertEqual(d3.width, 2)
        XCTAssertEqual(d3.height, 2)
    }

    func testElapsedClockAndFileNameFormat() {
        XCTAssertEqual(ScreenRecorderPolicy.formatElapsed(-5), "00:00")
        XCTAssertEqual(ScreenRecorderPolicy.formatElapsed(0), "00:00")
        XCTAssertEqual(ScreenRecorderPolicy.formatElapsed(12.9), "00:12")
        XCTAssertEqual(ScreenRecorderPolicy.formatElapsed(65), "01:05")
        XCTAssertEqual(ScreenRecorderPolicy.formatElapsed(600), "10:00")

        let fixed = Date(timeIntervalSince1970: 1_765_432_100) // 2025-12-11T05:48:20Z
        let name = ScreenRecorderPolicy.fileName(at: fixed)
        XCTAssertTrue(name.hasPrefix("recording-"))
        XCTAssertTrue(name.hasSuffix(".mp4"))
        XCTAssertEqual(name.count, "recording-YYYYMMDD-HHMMSS.mp4".count)
    }

    func testStateAndDiskSpaceGuard() {
        XCTAssertFalse(ScreenRecorderState.idle.isRecording)
        XCTAssertNil(ScreenRecorderState.idle.startedAt)
        let now = Date()
        let rec = ScreenRecorderState.recording(startedAt: now)
        XCTAssertTrue(rec.isRecording)
        XCTAssertEqual(rec.startedAt, now)
        XCTAssertFalse(ScreenRecorderState.finalizing.isRecording)

        XCTAssertTrue(ScreenRecorderPolicy.hasSufficientDiskSpace(at: FileManager.default.temporaryDirectory))
        XCTAssertEqual(ScreenRecorderPolicy.maxDurationSeconds, 600)
    }

    func testCaptureHotkeysRegisteredWithZeroSignatureCollisions() {
        // Verify zero duplicate code+flags signatures across BindingKey.all + SystemCaptureShortcut.keyCommands
        var seen = Set<String>()
        for key in BindingKey.all + SystemCaptureShortcut.keyCommands {
            let sig = key.signature
            XCTAssertTrue(seen.insert(sig).inserted, "Duplicate keyboard binding signature \(sig) for action \(key.action)")
        }

        // Verify Cmd+Shift+3 -> capture-workspace, Cmd+Shift+4 -> capture-annotate, Cmd+Shift+5 -> capture-record, Opt+Shift+R -> capture-record
        XCTAssertEqual(SystemCaptureShortcut.action(code: .keyboard3, flags: [.command, .shift]), "capture-workspace")
        XCTAssertEqual(SystemCaptureShortcut.action(code: .keyboard4, flags: [.command, .shift]), "capture-window")
        XCTAssertEqual(SystemCaptureShortcut.action(code: .keyboard5, flags: [.command, .shift]), "capture-record")
        XCTAssertNil(SystemCaptureShortcut.action(code: .keyboard3, flags: [.command]))

        let optR = BindingKey.all.first { $0.code == .keyboardR && $0.flags == [.alternate, .shift] }
        XCTAssertEqual(optR?.action, "capture-record")
        XCTAssertTrue(SystemCaptureShortcut.keyCommands.allSatisfy { !$0.flags.contains(.alternate) })

        // Catalog lists all capture & record shortcuts cleanly
        let entries = KeybindingsCatalog.entries(leader: .option)
        let actions = Set(entries.map(\.action))
        XCTAssertTrue(actions.contains("capture-workspace"))
        XCTAssertTrue(actions.contains("capture-annotate"))
        XCTAssertTrue(actions.contains("capture-record"))
    }

    func testOmarchyMenuTriggerAndControlUseIncludeRecordScreen() {
        let idleCtx = OmarchyMenuContext(
            webApps: [], tuiApps: [], themes: [], activeThemeID: "builtin:kanagawa",
            showsHeaders: false, animationsEnabled: true, barHidden: false,
            telemetryEnabled: false, waybarImportEnabled: false,
            scratchpadVisible: false, monocleActive: false, followFocus: false,
            screenRecording: false, screenRecordingElapsed: nil,
            leader: .option, activeHostName: nil, customWidgets: [], extensions: nil
        )
        let idleRoot = OmarchyMenuCatalog.buildRoot(context: idleCtx)
        let idleTrigger = idleRoot.children?.first { $0.label == "Trigger" }
        let idleRec = idleTrigger?.children?.first { $0.id == "trigger.record" }
        XCTAssertNotNil(idleRec)
        XCTAssertEqual(idleRec?.label, "Record Screen")
        XCTAssertEqual(idleRec?.checked, false)
        XCTAssertEqual(idleRec?.action, OmarchyMenuAction.toggleScreenRecording)

        let activeCtx = OmarchyMenuContext(
            webApps: [], tuiApps: [], themes: [], activeThemeID: "builtin:kanagawa",
            showsHeaders: false, animationsEnabled: true, barHidden: false,
            telemetryEnabled: false, waybarImportEnabled: false,
            scratchpadVisible: false, monocleActive: false, followFocus: false,
            screenRecording: true, screenRecordingElapsed: "00:12",
            leader: .option, activeHostName: nil, customWidgets: [], extensions: nil
        )
        let activeRoot = OmarchyMenuCatalog.buildRoot(context: activeCtx)
        let activeTrigger = activeRoot.children?.first { $0.label == "Trigger" }
        let activeRec = activeTrigger?.children?.first { $0.id == "trigger.record" }
        XCTAssertEqual(activeRec?.checked, true)
        XCTAssertEqual(activeRec?.description, "Recording 00:12 — tap to stop")

        // ControlUse allowlists capture-record
        XCTAssertEqual(ControlShellAction(rawValue: "capture-record"), .captureRecord)
    }
}
