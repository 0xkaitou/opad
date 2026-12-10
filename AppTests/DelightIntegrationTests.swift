import XCTest
import PencilKit
import UIKit
@testable import OPad

@MainActor final class DelightIntegrationTests: XCTestCase {
    private func samplePixel(in image: UIImage, x: Int, y: Int) throws -> [Int] {
        let cg = try XCTUnwrap(image.cgImage)
        let crop = try XCTUnwrap(cg.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)))
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let ctx = try XCTUnwrap(CGContext(
            data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        ctx.draw(crop, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let ptr = try XCTUnwrap(ctx.data).assumingMemoryBound(to: UInt8.self)
        return (0..<3).map { Int(ptr[$0]) }
    }

    func testCaptureAnnotateCompositesUnderlayAndPencilStrokesToPNG() throws {
        // Create a solid red 200x100 underlay image.
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let underlay = UIGraphicsImageRenderer(size: CGSize(width: 200, height: 100), format: format).image { ctx in
            UIColor(red: 1, green: 0, blue: 0, alpha: 1).setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 200, height: 100))
        }

        // Draw a thick blue horizontal stroke across y = 50.
        let ink = PKInk(.pen, color: UIColor(red: 0, green: 0, blue: 1, alpha: 1))
        let points = (0...10).map { i in
            PKStrokePoint(
                location: CGPoint(x: 20 + i * 16, y: 50),
                timeOffset: Double(i) / 60,
                size: CGSize(width: 14, height: 14),
                opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2
            )
        }
        let stroke = PKStroke(ink: ink, path: PKStrokePath(controlPoints: points, creationDate: Date(timeIntervalSince1970: 0)))
        let drawing = PKDrawing(strokes: [stroke])

        let composited = CaptureAnnotate.composite(
            underlay: underlay,
            drawing: drawing,
            canvasBounds: CGRect(x: 0, y: 0, width: 200, height: 100),
            paperColor: .black,
            scale: 1
        )
        XCTAssertNotNil(composited.pngData())

        // Corner should reflect the red underlay.
        let bgPixel = try samplePixel(in: composited, x: 5, y: 5)
        XCTAssertGreaterThan(bgPixel[0], 220)
        XCTAssertLessThan(bgPixel[2], 30)

        // Center along the stroke should reflect the blue annotation on top of the underlay.
        let strokePixel = try samplePixel(in: composited, x: 100, y: 50)
        XCTAssertGreaterThan(strokePixel[2], 180)
    }

    func testCaptureUnderlayLifecycleAndEscapeDiscard() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let wm = WindowManager(storage: dir)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: CGSize(width: 80, height: 60), format: format).image { ctx in
            UIColor.green.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 80, height: 60))
        }
        let address = try CaptureAnnotate.saveUnderlay(image, in: dir)
        let id = try XCTUnwrap(wm.open(.pencil, address))
        let tile = try XCTUnwrap(wm.currentTile)
        XCTAssertEqual(tile.id, id)
        XCTAssertTrue(CaptureAnnotate.isCaptureTile(tile))
        XCTAssertEqual(wm.context(for: tile).title, "Annotate")
        let underlayURL = try XCTUnwrap(CaptureAnnotate.underlayURL(for: tile, in: dir))
        XCTAssertTrue(FileManager.default.fileExists(atPath: underlayURL.path))
        XCTAssertNotNil(CaptureAnnotate.loadUnderlay(for: tile, in: dir))

        // Pressing Escape discards the capture tile and removes its underlay file.
        wm.run("escape")
        XCTAssertNotEqual(wm.currentTile?.id, id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: underlayURL.path))
    }

    func testOSC52RecordsClipboardHistoryWithoutFocusAndPastesToTerminal() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }

        let wm = WindowManager(storage: dir)
        wm.clipboard.clear()
        let session = TerminalSession()
        let uniqueText = "osc52-yank-" + UUID().uuidString
        let generalBefore = UIPasteboard.general.changeCount
        session.clipboardCopy(source: session.view, content: Data(uniqueText.utf8))
        // Tests must never touch the system pasteboard (the Simulator syncs it to the host Mac and its clipboard bridges).
        XCTAssertTrue(AppPasteboard.board !== UIPasteboard.general)
        XCTAssertEqual(UIPasteboard.general.changeCount, generalBefore)
        XCTAssertEqual(AppPasteboard.board.string, uniqueText)

        XCTAssertEqual(wm.clipboard.history.items.first?.text, uniqueText)
        XCTAssertEqual(wm.clipboard.history.items.first?.source, .osc52)

        wm.open(.terminal)
        let tile = try XCTUnwrap(wm.currentTile)
        let pasted = expectation(forNotification: Notification.Name("opad.quickTerminalInput"), object: nil) { event in
            event.object as? UUID == tile.id && event.userInfo?["data"] as? Data == Data(uniqueText.utf8)
        }
        wm.pasteTextIntoFocusedTile(uniqueText)
        wait(for: [pasted], timeout: 1)
    }

    func testMakoNotificationsDNDAndReplayThroughWindowManager() throws {
        UserDefaults.standard.set(true, forKey: TerminalBellPolicy.preferenceKey) // bell toasts are opt-in
        defer { UserDefaults.standard.removeObject(forKey: TerminalBellPolicy.preferenceKey) }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer {
            try? FileManager.default.removeItem(at: dir)
            UserDefaults.standard.removeObject(forKey: NotificationStackState.dndPreferenceKey)
        }
        UserDefaults.standard.set(false, forKey: NotificationStackState.dndPreferenceKey)

        let wm = WindowManager(storage: dir)
        let tile = try XCTUnwrap(wm.desk.current.focus)
        wm.run("ws2")
        wm.bell(tile)
        XCTAssertEqual(wm.notifications.state.visible.first?.title, "Bell")
        XCTAssertEqual(wm.notifications.state.visible.first?.workspaceIndex, 0)

        wm.run("toggle-dnd")
        XCTAssertTrue(wm.notifications.doNotDisturb)
        XCTAssertTrue(wm.notifications.state.visible.isEmpty)

        wm.notifications.post(title: "Silent event", kind: .info)
        XCTAssertTrue(wm.notifications.state.visible.isEmpty)

        wm.run("replay-notifications")
        XCTAssertEqual(wm.notifications.state.visible.first?.title, "Silent event")
        wm.run("toggle-dnd")
        XCTAssertFalse(wm.notifications.doNotDisturb)
    }

    func testScreensaverStartAndWakeThroughWindowManager() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }

        let wm = WindowManager(storage: dir)
        XCTAssertFalse(wm.screensaver.isActive)
        wm.run("start-screensaver")
        XCTAssertTrue(wm.screensaver.isActive)
        XCTAssertTrue(wm.screensaver.recordActivity())
        XCTAssertFalse(wm.screensaver.isActive)
    }

    func testWallpaperCyclerCyclesBundledWallpapersAndReportsSingleBackground() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let singleDir = dir.appendingPathComponent("Wallpapers/single-user-theme", isDirectory: true)
        try FileManager.default.createDirectory(at: singleDir, withIntermediateDirectories: true)
        let suite = "opad.test.cycler.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer {
            try? FileManager.default.removeItem(at: dir)
            defaults.removePersistentDomain(forName: suite)
        }

        let wm = WindowManager(storage: dir)
        wm.choose("builtin:tokyo-night")

        let cycled = expectation(forNotification: WallpaperCycler.changedNotification, object: nil) { event in
            event.object as? String == "builtin:tokyo-night"
        }
        let result = WallpaperCycler.cycle(wm: wm, defaults: defaults)
        XCTAssertTrue(result.didChange)
        XCTAssertGreaterThanOrEqual(result.count, 2)
        wait(for: [cycled], timeout: 1)

        // Bundled Nord also ships with multiple wallpapers and cycles cleanly.
        wm.choose("builtin:nord")
        let nordResult = WallpaperCycler.cycle(wm: wm, defaults: defaults)
        XCTAssertTrue(nordResult.didChange)
        XCTAssertGreaterThanOrEqual(nordResult.count, 2)

        // A single-wallpaper user theme still posts "Only one background".
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: singleDir.appendingPathComponent("0-only.png"))
        let singleList = WallpaperCatalog.discover(
            themeID: "user:single-user-theme",
            hostStorageID: nil,
            documents: dir,
            bundleURL: Bundle.main.bundleURL
        )
        XCTAssertEqual(singleList.count, 1)
        let single = WallpaperCatalog.cycle(themeID: "user:single-user-theme", wallpapers: singleList, defaults: defaults)
        XCTAssertFalse(single.didChange)
    }

    func testS12TerminalZoomContextBarAndBonjourLifecycle() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let savedFont = UserDefaults.standard.object(forKey: TerminalZoom.preferenceKey)
        defer {
            try? FileManager.default.removeItem(at: dir)
            if let savedFont {
                UserDefaults.standard.set(savedFont, forKey: TerminalZoom.preferenceKey)
            } else {
                UserDefaults.standard.removeObject(forKey: TerminalZoom.preferenceKey)
            }
        }

        UserDefaults.standard.set(13, forKey: TerminalZoom.preferenceKey)
        let wm = WindowManager(storage: dir)

        wm.run("terminal-zoom-in")
        XCTAssertEqual(TerminalZoom.currentSize(), 14)
        XCTAssertEqual(wm.notifications.state.history.first?.title, "Terminal 14 pt")

        wm.run("terminal-zoom-out")
        XCTAssertEqual(TerminalZoom.currentSize(), 13)

        wm.setTerminalFontSize(22, notify: false)
        wm.run("terminal-zoom-reset")
        XCTAssertEqual(TerminalZoom.currentSize(), 13)
        XCTAssertEqual(wm.notifications.state.history.first?.title, "Terminal 13 pt")

        // Contextual touch bar toggles, dismisses on Esc, and auto-dismisses on action.
        XCTAssertNotNil(wm.currentTile)
        XCTAssertFalse(wm.contextBarOpen)
        wm.toggleContextBar()
        XCTAssertTrue(wm.contextBarOpen)
        wm.run("escape")
        XCTAssertFalse(wm.contextBarOpen)

        wm.toggleContextBar()
        XCTAssertTrue(wm.contextBarOpen)
        let beforeHeaders = wm.showsHeaders
        let tile = try XCTUnwrap(wm.currentTile)
        wm.performContextBarAction(.headers, for: tile)
        XCTAssertFalse(wm.contextBarOpen)
        XCTAssertNotEqual(wm.showsHeaders, beforeHeaders)
        // Restore header state
        wm.run("minimal")

        // Bonjour discovery starts and stops cleanly on simulator without crashing.
        let discovery = BonjourSSHDiscovery()
        discovery.start()
        XCTAssertTrue(discovery.isBrowsing)
        discovery.stop()
        XCTAssertFalse(discovery.isBrowsing)
    }

    func testVoiceDictationOnSimulatorDoesNotFallbackToServer() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }

        let wm = WindowManager(storage: dir)
        wm.run("voice-dictation")
        // On simulator without on-device speech, controller refuses immediately with the exact message
        // (or if on-device speech is supported, enters permission request without ever enabling server mode).
        if case .unavailable(let message) = wm.dictation.state.phase {
            XCTAssertEqual(message, VoiceDictationState.unavailableMessage)
            XCTAssertEqual(wm.notifications.state.history.first?.title, VoiceDictationState.unavailableMessage)
        } else {
            wm.dictation.cancel()
            XCTAssertEqual(wm.dictation.state.phase, .idle)
        }
    }

    func testGraveAsEscapeAndDictationHotkeySyncAndTerminalInput() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let savedGrave = UserDefaults.standard.object(forKey: GraveEscapePolicy.preferenceKey)
        let savedHotkey = UserDefaults.standard.object(forKey: DictationHotkey.preferenceKey)
        defer {
            try? FileManager.default.removeItem(at: dir)
            if let savedGrave {
                UserDefaults.standard.set(savedGrave, forKey: GraveEscapePolicy.preferenceKey)
            } else {
                UserDefaults.standard.removeObject(forKey: GraveEscapePolicy.preferenceKey)
            }
            if let savedHotkey {
                UserDefaults.standard.set(savedHotkey, forKey: DictationHotkey.preferenceKey)
            } else {
                UserDefaults.standard.removeObject(forKey: DictationHotkey.preferenceKey)
            }
        }

        let seedJSON = #"{"wm":{"leader":"option","graveAsEscape":true,"dictationHotkey":"capsLock"}}"#
        try Data(seedJSON.utf8).write(to: dir.appendingPathComponent("omarchy-pad.json"))

        let wm = WindowManager(storage: dir)
        XCTAssertTrue(wm.graveAsEscape)
        XCTAssertTrue(UserDefaults.standard.bool(forKey: GraveEscapePolicy.preferenceKey))
        XCTAssertEqual(wm.dictationHotkey, .capsLock)
        XCTAssertEqual(UserDefaults.standard.string(forKey: DictationHotkey.preferenceKey), "capsLock")

        // Option+` inserts literal backtick byte (0x60) into focused terminal.
        wm.open(.terminal)
        let tile = try XCTUnwrap(wm.currentTile)
        let backtickSent = expectation(forNotification: Notification.Name("opad.quickTerminalInput"), object: nil) { event in
            event.object as? UUID == tile.id && event.userInfo?["data"] as? Data == Data("`".utf8)
        }
        wm.run("insert-backtick", hardware: true)
        wait(for: [backtickSent], timeout: 1)

        // Caps Lock trigger deduplicates within 150ms and triggers again after 150ms.
        XCTAssertTrue(wm.triggerCapsLockDictation(at: 100.0))
        XCTAssertFalse(wm.triggerCapsLockDictation(at: 100.05))
        wm.dictation.cancel()
        XCTAssertTrue(wm.triggerCapsLockDictation(at: 100.25))
        wm.dictation.cancel()
    }

    func testRightOptionTapHardwareMonitorAndDualPathDeduplication() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let savedHotkey = UserDefaults.standard.object(forKey: DictationHotkey.preferenceKey)
        defer {
            try? FileManager.default.removeItem(at: dir)
            if let savedHotkey {
                UserDefaults.standard.set(savedHotkey, forKey: DictationHotkey.preferenceKey)
            } else {
                UserDefaults.standard.removeObject(forKey: DictationHotkey.preferenceKey)
            }
        }

        let seedJSON = #"{"wm":{"leader":"option","graveAsEscape":true,"dictationHotkey":"rightOptionTap"}}"#
        try Data(seedJSON.utf8).write(to: dir.appendingPathComponent("omarchy-pad.json"))

        let wm = WindowManager(storage: dir)
        XCTAssertEqual(wm.dictationHotkey, .rightOptionTap)

        // Non-matching hotkey modes are rejected.
        XCTAssertFalse(wm.triggerDictationHotkey(.controlTap, at: 200.0))
        XCTAssertFalse(wm.triggerDictationHotkey(.capsLock, at: 200.0))

        // GCKeyboard + UIKit arriving 10ms apart trigger dictation only once.
        XCTAssertTrue(wm.triggerDictationHotkey(.rightOptionTap, at: 200.00))
        XCTAssertFalse(wm.triggerDictationHotkey(.rightOptionTap, at: 200.01))
        wm.dictation.cancel()
        XCTAssertTrue(wm.triggerDictationHotkey(.rightOptionTap, at: 200.30))
        wm.dictation.cancel()

        // HardwareDictationMonitor drives clean Right Option tap and suppresses Option+Space chord.
        let monitor = HardwareDictationMonitor(observeSystem: false)
        var triggers: [DictationHotkey] = []
        var rightOptionStates: [Bool] = []
        monitor.install(handlers: .init(
            activeHotkey: { wm.dictationHotkey },
            onTrigger: { hotkey, _ in triggers.append(hotkey) },
            onRightOptionChanged: { rightOptionStates.append($0) },
            onAnyKeyDown: { false }
        ))
        monitor.reset()

        // Clean Right Option tap -> triggers once.
        monitor.processKeyEvent(code: .keyboardRightAlt, pressed: true, at: 300.00, otherModifiersHeld: false)
        monitor.processKeyEvent(code: .keyboardRightAlt, pressed: false, at: 300.14, otherModifiersHeld: false)
        XCTAssertEqual(triggers, [.rightOptionTap])
        XCTAssertEqual(rightOptionStates, [true, false])

        // Right Option + Space chord -> does NOT trigger dictation.
        monitor.processKeyEvent(code: .keyboardRightAlt, pressed: true, at: 301.00, otherModifiersHeld: false)
        monitor.processKeyEvent(code: .keyboardSpacebar, pressed: true, at: 301.04, otherModifiersHeld: true)
        monitor.processKeyEvent(code: .keyboardSpacebar, pressed: false, at: 301.08, otherModifiersHeld: true)
        monitor.processKeyEvent(code: .keyboardRightAlt, pressed: false, at: 301.12, otherModifiersHeld: false)
        XCTAssertEqual(triggers, [.rightOptionTap])

        // Dictation text routing posts opad.webInsertText when a web tile is focused.
        let webID = try XCTUnwrap(wm.open(.web))
        let webInsert = expectation(forNotification: Notification.Name("opad.webInsertText"), object: nil) { note in
            note.object as? UUID == webID && note.userInfo?["text"] as? String == "hello web dictation"
        }
        wm.insertTextIntoFocusedTile("hello web dictation")
        wait(for: [webInsert], timeout: 1)
    }
}

/// R20-A: shell key routing for bar panels and the lock, and Settings PIN storage.
@MainActor final class R20PanelsLockIntegrationTests: XCTestCase {
    func testBarPanelKeysMapToModalActions() {
        XCTAssertEqual(ShellWindow.barPanelKey(.keyboardUpArrow, []), .up)
        XCTAssertEqual(ShellWindow.barPanelKey(.keyboardDownArrow, []), .down)
        XCTAssertEqual(ShellWindow.barPanelKey(.keyboardLeftArrow, []), .left)
        XCTAssertEqual(ShellWindow.barPanelKey(.keyboardRightArrow, []), .right)
        XCTAssertEqual(ShellWindow.barPanelKey(.keyboardReturnOrEnter, []), .activate)
        XCTAssertEqual(ShellWindow.barPanelKey(.keyboardTab, []), .nextPanel)
        XCTAssertEqual(ShellWindow.barPanelKey(.keyboardTab, .shift), .previousPanel)
        XCTAssertEqual(ShellWindow.barPanelKey(.keyboardM, []), .mute)
        XCTAssertNil(ShellWindow.barPanelKey(.keyboardM, .alternate))
        XCTAssertNil(ShellWindow.barPanelKey(.keyboardEscape, []), "Esc stays the shared panel escape")
    }

    func testWiFiActionTogglesNetworkDropdown() {
        let wm = WindowManager()
        wm.run("Wi-Fi")
        XCTAssertEqual(wm.panel, BarPanelKind.network.rawValue)
        wm.run("Wi-Fi")
        XCTAssertNil(wm.panel)
    }

    func testStoringPINKeepsDigitsLengthAndClears() {
        let set = LockController.storing(pin: "2468", in: LockConfig(afterMinutes: 5), salt: "s")
        XCTAssertEqual(set.pinLength, 4)
        XCTAssertEqual(set.pinSalt, "s")
        XCTAssertEqual(set.afterMinutes, 5)
        XCTAssertTrue(LockController.verify(pin: "2468", config: set))
        XCTAssertFalse(LockController.verify(pin: "2469", config: set))
        let cleared = LockController.storing(pin: "", in: set)
        XCTAssertFalse(cleared.pinConfigured)
        XCTAssertNil(cleared.pinLength)
        XCTAssertEqual(cleared.afterMinutes, 5)
    }
}
