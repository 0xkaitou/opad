import Foundation
import XCTest

/// Deterministic unit & randomized state-machine tests for Astra v3 MogCap AI Review & Annotate (`Core/MogCapReviewModel.swift`).
final class MogCapReviewModelTests: XCTestCase {

    // MARK: - 1. Palette & Modes

    func testAstraV3TenColorSpectrumAndContrastRules() {
        let colors = MogCapColorSwatch.spectrum
        XCTAssertEqual(colors.count, 10)
        XCTAssertEqual(
            colors.map { ($0.name, $0.hex) }.map { "\($0.0):\($0.1)" },
            [
                "coral:#ff725e",
                "orange:#ff922d",
                "gold:#ffca4b",
                "mint:#43d889",
                "cyan:#26d7e7",
                "blue:#358afe",
                "violet:#a377ff",
                "pink:#ff60b4",
                "white:#ffffff",
                "ink:#1e2230"
            ]
        )
        for swatch in colors.dropLast() {
            XCTAssertEqual(swatch.pinForegroundHex, "#1e2230")
            XCTAssertEqual(swatch.haloRGBA.a, 0.5, accuracy: 0.001)
        }
        let ink = colors[9]
        XCTAssertEqual(ink.pinForegroundHex, "#ffffff")
        XCTAssertEqual(ink.haloRGBA.r, 1.0, accuracy: 0.001)
        XCTAssertEqual(ink.haloRGBA.a, 0.75, accuracy: 0.001)
        XCTAssertEqual(MogCapColorSwatch.clamped(-5).index, 0)
        XCTAssertEqual(MogCapColorSwatch.clamped(99).index, 9)
    }

    func testTwoTopLevelModesAndDrawSubTrayVisibility() {
        var session = MogCapReviewSession(mediaWidth: 1280, mediaHeight: 720, isVideo: false)
        XCTAssertEqual(session.mode, .pin)
        XCTAssertFalse(session.isDrawTrayVisible, "Draw sub-tray must be hidden in Pin mode")
        XCTAssertFalse(session.isErasing)

        session.setMode(.draw)
        XCTAssertEqual(session.mode, .draw)
        XCTAssertTrue(session.isDrawTrayVisible)
        XCTAssertEqual(session.drawSubTool, .marker(colorIndex: 0))

        session.selectColor(5)
        XCTAssertEqual(session.selectedColorIndex, 5)
        XCTAssertEqual(session.drawSubTool, .marker(colorIndex: 5))

        session.selectEraser()
        XCTAssertEqual(session.mode, .draw)
        XCTAssertTrue(session.isDrawTrayVisible)
        XCTAssertTrue(session.isErasing)
        XCTAssertEqual(session.drawSubTool, .eraser)

        // Picking a color while erasing returns directly to marker drawing with that color.
        session.selectColor(3)
        XCTAssertEqual(session.mode, .draw)
        XCTAssertFalse(session.isErasing)
        XCTAssertEqual(session.drawSubTool, .marker(colorIndex: 3))

        // Returning to Pin hides the tray and remembers color 3.
        session.setMode(.pin)
        XCTAssertFalse(session.isDrawTrayVisible)
        session.setMode(.draw)
        XCTAssertEqual(session.drawSubTool, .marker(colorIndex: 3))
    }

    // MARK: - 2. Pins Lifecycle (Create / Edit / Drag / Delete / Undo)

    func testPinCreateCancelSaveEditDragDeleteAndUndo() {
        var session = MogCapReviewSession(mediaWidth: 1000, mediaHeight: 500, isVideo: false)

        // New pin cancelled leaves zero pins and zero undo entries.
        let cancelledID = session.beginNewPin(at: MogCapPoint(x: 0.25, y: 0.5))
        XCTAssertEqual(session.pins.count, 1)
        XCTAssertEqual(session.editingPinID, cancelledID)
        XCTAssertTrue(session.editingPinIsNew)
        session.cancelEditingPin()
        XCTAssertTrue(session.pins.isEmpty)
        XCTAssertTrue(session.undoStack.isEmpty)
        XCTAssertNil(session.editingPinID)

        // New pin saved commits one undo entry and trims text.
        let p1 = session.beginNewPin(at: MogCapPoint(x: 0.2, y: 0.4))
        session.updateDraftText("  Fix padding  ")
        session.saveEditingPin()
        XCTAssertEqual(session.pins.count, 1)
        XCTAssertEqual(session.pin(withID: p1)?.text, "Fix padding")
        XCTAssertEqual(session.undoStack.count, 1)

        // Edit pin text commits another undo entry.
        session.beginEditPin(id: p1)
        XCTAssertFalse(session.editingPinIsNew)
        session.saveEditingPin(text: "Fix button padding")
        XCTAssertEqual(session.pin(withID: p1)?.text, "Fix button padding")
        XCTAssertEqual(session.undoStack.count, 2)

        // Drag pin across multiple intermediate positions produces ONE undo entry.
        session.beginDragPin(id: p1)
        session.dragPin(id: p1, to: MogCapPoint(x: 0.4, y: 0.6))
        session.dragPin(id: p1, to: MogCapPoint(x: 0.75, y: 0.25))
        session.endDragPin(id: p1)
        XCTAssertEqual(session.pin(withID: p1)?.position, MogCapPoint(x: 0.75, y: 0.25))
        XCTAssertEqual(session.undoStack.count, 3)

        // Delete pin commits undo entry and removes pin.
        XCTAssertTrue(session.deletePin(id: p1))
        XCTAssertTrue(session.pins.isEmpty)
        XCTAssertEqual(session.undoStack.count, 4)

        // Undo 4 times restores delete -> drag -> edit -> creation cleanly.
        XCTAssertEqual(session.undo(), "Pin restored")
        XCTAssertEqual(session.pin(withID: p1)?.position, MogCapPoint(x: 0.75, y: 0.25))
        XCTAssertEqual(session.undo(), "Pin move undone")
        XCTAssertEqual(session.pin(withID: p1)?.position, MogCapPoint(x: 0.2, y: 0.4))
        XCTAssertEqual(session.undo(), "Pin edit undone")
        XCTAssertEqual(session.pin(withID: p1)?.text, "Fix padding")
        XCTAssertEqual(session.undo(), "Pin removed")
        XCTAssertTrue(session.pins.isEmpty)
        XCTAssertNil(session.undo())
    }

    // MARK: - 3. Strokes & Individual Stroke Eraser (Preserves Older & Newer Strokes!)

    func testStrokeShapeRecognitionCircleArrowFreehandAndShortReject() {
        var session = MogCapReviewSession(mediaWidth: 1280, mediaHeight: 720, isVideo: false)
        session.setMode(.draw)

        // Too short (< 14 px) -> rejected cleanly.
        let tiny = session.addStroke(points: [MogCapPoint(x: 0.5, y: 0.5), MogCapPoint(x: 0.502, y: 0.502)])
        XCTAssertNil(tiny)
        XCTAssertTrue(session.strokes.isEmpty)

        // Straight segment (> 40 px) -> arrow.
        let arrow = session.addStroke(points: [
            MogCapPoint(x: 0.1, y: 0.2),
            MogCapPoint(x: 0.2, y: 0.2),
            MogCapPoint(x: 0.35, y: 0.2)
        ], colorIndex: 2)
        guard case .arrow = arrow?.shape else {
            return XCTFail("Expected arrow shape, got \(String(describing: arrow?.shape))")
        }

        // Closed circular loop -> circle.
        var circlePts: [MogCapPoint] = []
        let cx = 0.6, cy = 0.5, rx = 0.08, ry = 0.14
        for step in 0...32 {
            let theta = (Double(step) / 32.0) * 2.0 * Double.pi
            circlePts.append(MogCapPoint(x: cx + cos(theta) * rx, y: cy + sin(theta) * ry))
        }
        let circle = session.addStroke(points: circlePts, colorIndex: 0)
        guard case .circle = circle?.shape else {
            return XCTFail("Expected circle shape, got \(String(describing: circle?.shape))")
        }

        // Wavy S-curve -> freehand.
        let wave = session.addStroke(points: [
            MogCapPoint(x: 0.1, y: 0.7),
            MogCapPoint(x: 0.2, y: 0.6),
            MogCapPoint(x: 0.3, y: 0.8),
            MogCapPoint(x: 0.4, y: 0.65),
            MogCapPoint(x: 0.5, y: 0.82)
        ], colorIndex: 4)
        XCTAssertEqual(wave?.shape, .freehand)
    }

    func testIndividualStrokeEraserPreservesOlderAndNewerStrokesAndUndoRestoresCleanly() throws {
        var session = MogCapReviewSession(mediaWidth: 1280, mediaHeight: 720, isVideo: false)
        session.setMode(.draw)

        // Draw 3 separated horizontal strokes (top = oldest, middle = target, bottom = newest).
        let oldest = try XCTUnwrap(session.addStroke(
            points: [MogCapPoint(x: 0.1, y: 0.2), MogCapPoint(x: 0.4, y: 0.2)],
            colorIndex: 0
        ))
        let middle = try XCTUnwrap(session.addStroke(
            points: [MogCapPoint(x: 0.1, y: 0.5), MogCapPoint(x: 0.4, y: 0.5)],
            colorIndex: 3
        ))
        let newest = try XCTUnwrap(session.addStroke(
            points: [MogCapPoint(x: 0.1, y: 0.8), MogCapPoint(x: 0.4, y: 0.8)],
            colorIndex: 5
        ))
        XCTAssertEqual(session.strokes.map(\.id), [oldest.id, middle.id, newest.id])

        // Empty miss tap in eraser mode erases 0 strokes and pushes NO undo entry.
        session.selectEraser()
        let undoBeforeMiss = session.undoStack.count
        XCTAssertEqual(session.eraseAt(point: MogCapPoint(x: 0.9, y: 0.9)), 0)
        XCTAssertEqual(session.undoStack.count, undoBeforeMiss)

        // Tap/erase ONLY the middle stroke -> older and newer strokes stay intact!
        XCTAssertEqual(session.eraseAt(point: MogCapPoint(x: 0.25, y: 0.5)), 1)
        XCTAssertEqual(session.strokes.map(\.id), [oldest.id, newest.id], "Older and newer strokes must survive erasing middle stroke")

        // Single Undo restores middle stroke in exact original order.
        XCTAssertEqual(session.undo(), "Erase undone")
        XCTAssertEqual(session.strokes.map(\.id), [oldest.id, middle.id, newest.id])

        // Multi-stroke sweep erasing top + middle in ONE drag creates ONE undo entry, preserving newest.
        let undoBeforeSweep = session.undoStack.count
        var removed = session.beginEraseSweep(at: MogCapPoint(x: 0.25, y: 0.18))
        removed += session.continueEraseSweep(to: MogCapPoint(x: 0.25, y: 0.52))
        session.endEraseSweep()
        XCTAssertEqual(removed, 2)
        XCTAssertEqual(session.strokes.map(\.id), [newest.id])
        XCTAssertEqual(session.undoStack.count, undoBeforeSweep + 1)

        // One Undo restores both swept strokes cleanly.
        XCTAssertEqual(session.undo(), "Erase undone")
        XCTAssertEqual(session.strokes.map(\.id), [oldest.id, middle.id, newest.id])
    }

    // MARK: - 4. Video Clips, Timestamps, Visibility Window & Contact Sheet Markdown

    func testVideoTimestampedPinsStrokesVisibilityAndEraserIsolation() throws {
        var session = MogCapReviewSession(mediaWidth: 1280, mediaHeight: 720, isVideo: true, durationSec: 10.0)

        // Drop a pin & stroke at t = 6.00 first, then a pin at t = 2.50 -> numbering sorts by timestamp ascending!
        session.seek(to: 6.0)
        let laterPinID = session.beginNewPin(at: MogCapPoint(x: 0.5, y: 0.5))
        session.saveEditingPin(text: "Second moment")
        let laterStroke = try XCTUnwrap(session.addStroke(
            points: [MogCapPoint(x: 0.2, y: 0.5), MogCapPoint(x: 0.6, y: 0.5)],
            colorIndex: 2
        ))

        session.seek(to: 2.5)
        let earlyPinID = session.beginNewPin(at: MogCapPoint(x: 0.25, y: 0.4))
        session.saveEditingPin(text: "First moment")
        let earlyPinSameTimeID = session.beginNewPin(at: MogCapPoint(x: 0.3, y: 0.4))
        session.saveEditingPin(text: "Also at 2.5s")

        XCTAssertEqual(session.numberedPins.map(\.id), [earlyPinID, earlyPinSameTimeID, laterPinID])
        XCTAssertEqual(session.numberedPins.map(\.number), [1, 2, 3])

        // Timeline ticks group pins at the same timestamp into "1·2" and "3".
        XCTAssertEqual(session.timelineTicks.map(\.label), ["1·2", "3"])

        // At t = 2.5s, laterStroke (at 6.0s) is NOT visible and cannot be erased!
        XCTAssertTrue(session.visibleStrokes.isEmpty)
        session.selectEraser()
        XCTAssertEqual(session.eraseAt(point: MogCapPoint(x: 0.4, y: 0.5)), 0)
        XCTAssertEqual(session.strokes.count, 1)

        // At t = 7.35s (0.15s left in 1.5s hold window), laterStroke is visible at 0.5 fade opacity.
        session.seek(to: 7.35)
        XCTAssertEqual(session.visibleStrokes.map(\.id), [laterStroke.id])
        XCTAssertEqual(session.opacity(for: laterStroke), 0.5, accuracy: 0.01)

        // At t = 7.51s (past 1.5s hold window), laterStroke disappears.
        session.seek(to: 7.51)
        XCTAssertTrue(session.visibleStrokes.isEmpty)

        // Deterministic video AI Review Markdown & contact sheet moments.
        let md = session.generateReviewMarkdown(
            fileName: "recording-20261212.mp4",
            annotatedImagePath: "Documents/Captures/recording-20261212-contact-sheet.png",
            originalMediaPath: "Documents/Captures/recording-20261212.mp4"
        )
        XCTAssertTrue(md.contains("# Review: recording-20261212.mp4 (00:10.00, 1280×720)"))
        XCTAssertTrue(md.contains("3 pins, 1 sketch on 2 moments."))
        XCTAssertTrue(md.contains("## 00:02.50 · Frame 1"))
        XCTAssertTrue(md.contains("1. (320, 288) First moment"))
        XCTAssertTrue(md.contains("2. (384, 288) Also at 2.5s"))
        XCTAssertTrue(md.contains("## 00:06.00 · Frame 2"))
        XCTAssertTrue(md.contains("3. (640, 360) Second moment"))
        XCTAssertTrue(md.contains("- gold arrow from (256, 360) to (768, 360)"))
        XCTAssertTrue(md.contains("- Annotated: Documents/Captures/recording-20261212-contact-sheet.png"))
        XCTAssertTrue(md.contains("- Original: Documents/Captures/recording-20261212.mp4"))
    }

    func testScreenshotReviewMarkdownDeterministicFormat() throws {
        var session = MogCapReviewSession(mediaWidth: 1280, mediaHeight: 720, isVideo: false)
        _ = session.beginNewPin(at: MogCapPoint(x: 0.75, y: 0.25))
        session.saveEditingPin(text: "Make the light warmer.")
        _ = session.beginNewPin(at: MogCapPoint(x: 0.5, y: 0.5))
        session.saveEditingPin(text: "")
        _ = try XCTUnwrap(session.addStroke(
            points: [MogCapPoint(x: 0.1, y: 0.1), MogCapPoint(x: 0.3, y: 0.1)],
            colorIndex: 0
        ))

        let md1 = session.generateReviewMarkdown(
            fileName: "capture-01.png",
            annotatedImagePath: "Documents/Captures/capture-01-annotated.png",
            originalMediaPath: "Documents/Captures/capture-01.png"
        )
        let md2 = session.generateReviewMarkdown(
            fileName: "capture-01.png",
            annotatedImagePath: "Documents/Captures/capture-01-annotated.png",
            originalMediaPath: "Documents/Captures/capture-01.png"
        )
        XCTAssertEqual(md1, md2, "Markdown generation must be 100% deterministic")
        XCTAssertTrue(md1.contains("# Review: capture-01.png (1280×720)"))
        XCTAssertTrue(md1.contains("1. (960, 180) Make the light warmer."))
        XCTAssertTrue(md1.contains("2. (640, 360) [no note: look here]"))
        XCTAssertTrue(md1.contains("Sketches:\n- coral arrow from (128, 72) to (384, 72)"))
    }

    // MARK: - 5. Quick Capture Memory

    func testQuickCaptureMemoryPersistenceAndActionMapping() {
        let suiteName = "org.omarchypad.tests.mogcap.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let initial = MogCapQuickCaptureMemory.load(from: defaults)
        XCTAssertEqual(initial, MogCapQuickCaptureMemory(kind: .shot, target: .currentTile))
        XCTAssertEqual(initial.actionName, "capture-annotate")

        let desktop = MogCapQuickCaptureMemory(kind: .shot, target: .fullDesktop)
        XCTAssertEqual(desktop.actionName, "capture-workspace")
        desktop.save(to: defaults)
        XCTAssertEqual(MogCapQuickCaptureMemory.load(from: defaults), desktop)

        let region = MogCapQuickCaptureMemory(kind: .shot, target: .region)
        XCTAssertEqual(region.actionName, "capture-region")
        region.save(to: defaults)
        XCTAssertEqual(MogCapQuickCaptureMemory.load(from: defaults), region)

        let record = MogCapQuickCaptureMemory(kind: .record, target: .region)
        XCTAssertEqual(record.actionName, ScreenRecorderPolicy.actionName)
        record.save(to: defaults)
        XCTAssertEqual(MogCapQuickCaptureMemory.load(from: defaults), record)
    }

    func testMogCapStyleDefaultsToOmarchyPersistsAndParsesAgentAliases() {
        let suiteName = "MogCapStyleTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        // Default style is Astra 6.3 Omarchy Theme-Aware UI.
        XCTAssertEqual(MogCapStyle.defaultStyle, .omarchy)
        XCTAssertEqual(MogCapStyle.stored(in: defaults), .omarchy)

        // Agent aliases parse cleanly and case-insensitively.
        XCTAssertEqual(MogCapStyle.parse("omarchy"), .omarchy)
        XCTAssertEqual(MogCapStyle.parse("  OMARCHY "), .omarchy)
        XCTAssertEqual(MogCapStyle.parse("theme"), .omarchy)
        XCTAssertEqual(MogCapStyle.parse("default"), .omarchy)
        XCTAssertEqual(MogCapStyle.parse("mognet"), .mognet)
        XCTAssertEqual(MogCapStyle.parse("MogNet"), .mognet)
        XCTAssertEqual(MogCapStyle.parse("pixel"), .mognet)
        XCTAssertNil(MogCapStyle.parse("invalid-style"))

        // Persists switches round-trip.
        MogCapStyle.save(.mognet, in: defaults)
        XCTAssertEqual(MogCapStyle.stored(in: defaults), .mognet)
        XCTAssertEqual(MogCapStyle.stored(in: defaults).toggled, .omarchy)

        MogCapStyle.save(.omarchy, in: defaults)
        XCTAssertEqual(MogCapStyle.stored(in: defaults), .omarchy)
        XCTAssertEqual(MogCapStyle.stored(in: defaults).toggled, .mognet)
    }

    func testResolvedPaletteWCAGLegibilityAcrossDarkLightAndMogNetModes() throws {
        let darkTOML = """
        background = "#1a1b26"
        foreground = "#a9b1d6"
        bright_foreground = "#c0caf5"
        dark_foreground = "#565f89"
        lighter_background = "#20212d"
        muted = "#414868"
        accent = "#7aa2f7"
        red = "#f7768e"
        green = "#9ece6a"
        yellow = "#e0af68"
        blue = "#7aa2f7"
        magenta = "#bb9af7"
        cyan = "#7dcfff"
        """
        let lightTOML = """
        mode = "light"
        background = "#eff1f5"
        foreground = "#4c4f69"
        bright_foreground = "#4c4f69"
        dark_foreground = "#9ca0b0"
        lighter_background = "#e8ebef"
        muted = "#acb0be"
        accent = "#1e66f5"
        red = "#d20f39"
        green = "#40a02b"
        yellow = "#df8e1d"
        blue = "#1e66f5"
        magenta = "#8839ef"
        cyan = "#179299"
        """

        let darkPal = try OmarchyPalette(darkTOML)
        let lightPal = try OmarchyPalette(lightTOML)

        let darkResolved = MogCapResolvedThemePalette.resolve(style: .omarchy, palette: darkPal)
        XCTAssertEqual(darkResolved.style, .omarchy)
        XCTAssertFalse(darkResolved.isLight)
        XCTAssertFalse(darkResolved.isMogNet)
        XCTAssertNil(darkResolved.outerRim)
        XCTAssertEqual(darkResolved.bg.hexString, "#1a1b26")
        XCTAssertGreaterThanOrEqual(darkResolved.soft.contrastRatio(against: darkResolved.bg), 5.6)
        XCTAssertGreaterThanOrEqual(darkResolved.hi.contrastRatio(against: darkResolved.bg), 5.2)
        XCTAssertGreaterThanOrEqual(darkResolved.warn.contrastRatio(against: darkResolved.bg), 5.2)
        XCTAssertGreaterThanOrEqual(darkResolved.strong.contrastRatio(against: darkResolved.sel), 4.6)

        let lightResolved = MogCapResolvedThemePalette.resolve(style: .omarchy, palette: lightPal)
        XCTAssertEqual(lightResolved.style, .omarchy)
        XCTAssertTrue(lightResolved.isLight)
        XCTAssertEqual(lightResolved.bg.hexString, "#eff1f5")
        XCTAssertGreaterThanOrEqual(lightResolved.soft.contrastRatio(against: lightResolved.bg), 5.6)
        XCTAssertGreaterThanOrEqual(lightResolved.hi.contrastRatio(against: lightResolved.bg), 5.2)
        XCTAssertGreaterThanOrEqual(lightResolved.warn.contrastRatio(against: lightResolved.bg), 5.2)
        XCTAssertGreaterThanOrEqual(lightResolved.strong.contrastRatio(against: lightResolved.sel), 4.6)

        let mogNetResolved = MogCapResolvedThemePalette.resolve(style: .mognet, palette: darkPal)
        XCTAssertEqual(mogNetResolved.style, .mognet)
        XCTAssertTrue(mogNetResolved.isMogNet)
        XCTAssertEqual(mogNetResolved.bg.hexString, "#fbf7ef")
        XCTAssertEqual(mogNetResolved.hi.hexString, "#1d6a3c")
        XCTAssertEqual(mogNetResolved.playhead.hexString, "#ffc355")
        XCTAssertNotNil(mogNetResolved.outerRim)
        XCTAssertGreaterThanOrEqual(mogNetResolved.hi.contrastRatio(against: mogNetResolved.bg), 4.8)
        XCTAssertGreaterThanOrEqual(mogNetResolved.bfg.contrastRatio(against: mogNetResolved.bg), 12.0)

        // All 3 MogNet palettes (pistachio, post, ivalice) resolve cleanly with WCAG legibility.
        XCTAssertEqual(MogCapMogNetPalette.parse("pi"), .pistachio)
        XCTAssertEqual(MogCapMogNetPalette.parse("po"), .post)
        XCTAssertEqual(MogCapMogNetPalette.parse("iv"), .ivalice)
        XCTAssertNil(MogCapMogNetPalette.parse("unknown"))

        let post = MogCapResolvedThemePalette.mognet(palette: .post)
        XCTAssertEqual(post.bg.hexString, "#fffaf0")
        XCTAssertEqual(post.normal.hexString, "#e2f1fb")
        XCTAssertEqual(post.fg.hexString, "#1e2a52")
        XCTAssertGreaterThanOrEqual(post.hi.contrastRatio(against: post.bg), 4.8)
        XCTAssertGreaterThanOrEqual(post.soft.contrastRatio(against: post.bg), 5.2)

        let ivalice = MogCapResolvedThemePalette.mognet(palette: .ivalice)
        XCTAssertEqual(ivalice.bg.hexString, "#e9dbb4")
        XCTAssertEqual(ivalice.normal.hexString, "#f8efd0")
        XCTAssertEqual(ivalice.fg.hexString, "#2a1a10")
        XCTAssertGreaterThanOrEqual(ivalice.hi.contrastRatio(against: ivalice.bg), 4.8)
        XCTAssertGreaterThanOrEqual(ivalice.soft.contrastRatio(against: ivalice.bg), 5.2)
    }

    func testUnifiedHoldMenuKeyboardNavigationScrollAudioAndHotkey() {
        var mem = MogCapQuickCaptureMemory(kind: .shot, target: .currentTile, recordMic: false, recordSystemAudio: false)
        var menu = MogCapHoldMenu(memory: mem, isRecording: false)
        XCTAssertEqual(menu.targets, [.currentTile, .fullDesktop, .region, .longScroll])

        // Arrows move through W -> F -> D -> L
        XCTAssertEqual(menu.press(.down), .stay)
        XCTAssertEqual(menu.selectedTarget, .fullDesktop)
        XCTAssertEqual(menu.press(.down), .stay)
        XCTAssertEqual(menu.selectedTarget, .region)
        XCTAssertEqual(menu.press(.down), .stay)
        XCTAssertEqual(menu.selectedTarget, .longScroll)

        // Tab flips to Record and clamps longScroll back to currentTile (Record has W/F/D)
        XCTAssertEqual(menu.press(.tab), .stay)
        XCTAssertEqual(menu.kind, .record)
        XCTAssertEqual(menu.targets, [.currentTile, .fullDesktop, .region])
        XCTAssertEqual(menu.selectedTarget, .currentTile)

        // A and M toggle audio in Record mode
        XCTAssertEqual(menu.press(.letter("A")), .stay)
        XCTAssertTrue(menu.recordSystemAudio)
        XCTAssertEqual(menu.press(.letter("M")), .stay)
        XCTAssertTrue(menu.recordMic)

        // D starts drag-region recording, R toggles back to Shot when idle, L triggers Scroll Capture in Shot
        XCTAssertEqual(menu.press(.letter("D")), .startRecord(.region))
        XCTAssertEqual(menu.press(.letter("R")), .stay)
        XCTAssertEqual(menu.kind, .shot)
        XCTAssertEqual(menu.press(.letter("L")), .runShot(.longScroll))
        XCTAssertEqual(menu.press(.digit(2)), .runShot(.fullDesktop))
        XCTAssertEqual(menu.press(.letter("H")), .openHotkeyPicker)
        XCTAssertEqual(menu.press(.escape), .cancel)

        // When recording is active, R or Enter stops recording
        mem.kind = .record
        var recMenu = MogCapHoldMenu(memory: mem, isRecording: true)
        XCTAssertEqual(recMenu.press(.letter("R")), .stopRecord)
        XCTAssertEqual(recMenu.press(.enter), .stopRecord)
    }

    func testConfigurableHotkeyPersistenceAndConflictChecker() {
        let suite = "MogCapHotkeyTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        XCTAssertEqual(MogCapHotkey.stored(in: defaults), .defaultHotkey)
        let custom = MogCapHotkey(key: "p", alternate: true, shift: false, control: true, command: false)
        XCTAssertEqual(custom.badge, "⌃⌥P")
        XCTAssertEqual(custom.displayTitle, "⌃ ⌥ P")
        XCTAssertTrue(custom.isValid)
        MogCapHotkey.save(custom, in: defaults)
        XCTAssertEqual(MogCapHotkey.stored(in: defaults), custom)

        // Plain key without modifier is rejected as invalid
        let bare = MogCapHotkey(key: "c", alternate: false, shift: false, control: false, command: false)
        XCTAssertFalse(bare.isValid)

        // Conflict detection flags collisions with other bindings, ignores capture-annotate itself
        let existing: [(signature: String, action: String, title: String)] = [
            (MogCapHotkey.defaultHotkey.signature, "capture-annotate", "Capture"),
            (custom.signature, "open-something", "Open Something"),
        ]
        XCTAssertEqual(MogCapHotkey.defaultHotkey.conflicts(in: existing), [])
        XCTAssertEqual(custom.conflicts(in: existing), ["Open Something"])
    }

    func testReviewSessionHardwareKeyboardShortcutsAndAINoteChunkAlignment() throws {
        var session = MogCapReviewSession(mediaWidth: 1280, mediaHeight: 720, isVideo: true, durationSec: 10.0)
        XCTAssertEqual(session.mode, .pin)
        XCTAssertEqual(session.applyKey(.draw), .handled)
        XCTAssertEqual(session.mode, .draw)
        XCTAssertEqual(session.applyKey(.colorDigit(3)), .handled)
        XCTAssertEqual(session.selectedColorIndex, 2) // 3 -> gold (index 2)
        XCTAssertEqual(session.applyKey(.colorDigit(0)), .handled)
        XCTAssertEqual(session.selectedColorIndex, 9) // 0 -> ink (index 9)
        XCTAssertEqual(session.applyKey(.erase), .handled)
        XCTAssertTrue(session.isErasing)
        XCTAssertEqual(session.applyKey(.pin), .handled)
        XCTAssertEqual(session.mode, .pin)
        // Digit key ignored in Pin mode
        XCTAssertEqual(session.applyKey(.colorDigit(1)), .ignored)
        // Video transport keys
        XCTAssertEqual(session.applyKey(.togglePlayPause), .triggerPlayPause)
        XCTAssertEqual(session.applyKey(.scrubForward), .triggerSeek(0.1))
        XCTAssertEqual(session.applyKey(.done), .triggerDone)
        XCTAssertEqual(session.applyKey(.escape), .triggerEscape)

        // PNG iTXt keyword aligns 1:1 with Omarchy Linux `ai_note` and still reads legacy `mogcap_note`.
        XCTAssertEqual(MogCapPNGMetadata.keyword, "ai_note")
        var minimalPNG = Data(MogCapPNGMetadata.pngSignature)
        func makeChunk(_ type: [UInt8], _ body: Data) -> Data {
            var typeAndBody = Data(type); typeAndBody.append(body)
            let crc = MogCapPNGMetadata.crc32(typeAndBody)
            var out = Data()
            var len = UInt32(body.count).bigEndian
            out.append(Data(bytes: &len, count: 4))
            out.append(typeAndBody)
            var crcBE = crc.bigEndian
            out.append(Data(bytes: &crcBE, count: 4))
            return out
        }
        minimalPNG.append(makeChunk([0x49, 0x48, 0x44, 0x52], Data(repeating: 0, count: 13)))
        minimalPNG.append(makeChunk([0x49, 0x45, 0x4E, 0x44], Data()))

        let note = session.embeddedNote(source: "clip.mp4")
        let legacyData = try MogCapPNGMetadata.embed(keyword: MogCapPNGMetadata.legacyKeyword, utf8Text: try note.encodeJSON(), into: minimalPNG)
        XCTAssertEqual(MogCapPNGMetadata.extractNote(from: legacyData), note)
    }

    // MARK: - 5b. PNG iTXt Lossless JSON Metadata (`mogcap_note`)

    func testPNGITXtEmbedAndExtractRoundTripsExactSchemaAndUTF8() throws {
        // Minimal valid PNG (signature + IHDR + IEND) for pure-Swift CoreTests verification.
        func makeChunk(type: String, payload: Data) -> Data {
            var typeAndPayload = Data(type.utf8)
            typeAndPayload.append(payload)
            let crc = MogCapPNGMetadata.crc32(typeAndPayload)
            var out = Data()
            var len = UInt32(payload.count).bigEndian
            out.append(Data(bytes: &len, count: 4))
            out.append(typeAndPayload)
            var crcBE = crc.bigEndian
            out.append(Data(bytes: &crcBE, count: 4))
            return out
        }
        var minimalPNG = Data(MogCapPNGMetadata.pngSignature)
        var ihdr = Data(repeating: 0, count: 13)
        ihdr[3] = 1; ihdr[7] = 1; ihdr[8] = 8; ihdr[9] = 2
        minimalPNG.append(makeChunk(type: "IHDR", payload: ihdr))
        minimalPNG.append(makeChunk(type: "IEND", payload: Data()))

        // Screenshot session -> t must serialize explicitly as JSON `null`.
        var imgSession = MogCapReviewSession(mediaWidth: 1280, mediaHeight: 720, isVideo: false)
        _ = imgSession.beginNewPin(at: MogCapPoint(x: 0.5, y: 0.25))
        imgSession.saveEditingPin(text: "Fix 日本語 spacing — kupo!")
        _ = imgSession.addStroke(points: [MogCapPoint(x: 0.1, y: 0.1), MogCapPoint(x: 0.3, y: 0.1)], colorIndex: 0)

        let imgNote = imgSession.embeddedNote(source: "capture-01.png")
        let imgJSON = try imgNote.encodeJSONString()
        XCTAssertTrue(imgJSON.contains(#""v":1"#))
        XCTAssertTrue(imgJSON.contains(#""kind":"image""#))
        XCTAssertTrue(imgJSON.contains(#""t":null"#), "Screenshot pins must encode explicit t:null, got \(imgJSON)")
        XCTAssertTrue(imgJSON.contains(#""strokes":1"#))

        let embedded = try MogCapPNGMetadata.embed(note: imgNote, into: minimalPNG)
        let decoded = try XCTUnwrap(MogCapPNGMetadata.extractNote(from: embedded))
        XCTAssertEqual(decoded, imgNote)

        // Re-embedding replaces existing mogcap_note chunk idempotently.
        var videoSession = MogCapReviewSession(mediaWidth: 1920, mediaHeight: 1080, isVideo: true, durationSec: 12.0)
        videoSession.seek(to: 3.75)
        _ = videoSession.beginNewPin(at: MogCapPoint(x: 0.25, y: 0.5))
        videoSession.saveEditingPin(text: "Frame drop right here")
        let vidNote = videoSession.embeddedNote(source: "recording-01.mp4")
        let reEmbedded = try MogCapPNGMetadata.embed(note: vidNote, into: embedded)
        let decodedVid = try XCTUnwrap(MogCapPNGMetadata.extractNote(from: reEmbedded))
        XCTAssertEqual(decodedVid, vidNote)
        XCTAssertEqual(decodedVid.kind, "video")
        XCTAssertEqual(decodedVid.pins.first?.t, 3.75)

        // Corrupting a byte inside the iTXt chunk fails CRC verification cleanly.
        var corrupted = reEmbedded
        corrupted[corrupted.count - 20] ^= 0xFF
        XCTAssertNil(MogCapPNGMetadata.extractNote(from: corrupted))
        XCTAssertThrowsError(try MogCapPNGMetadata.embed(note: imgNote, into: Data("not-a-png".utf8)))
    }

    // MARK: - 6. 250 Randomized Seeded Model Sequences (Invariant Stress Test)

    func test250RandomizedReviewSequencesHoldAllInvariants() {
        struct SplitMix64 {
            var state: UInt64
            mutating func next() -> UInt64 {
                state &+= 0x9e3779b97f4a7c15
                var z = state
                z = (z ^ (z >> 30)) &* 0xbf58476d1ce4e5b9
                z = (z ^ (z >> 27)) &* 0x94d049bb133111eb
                return z ^ (z >> 31)
            }
            mutating func nextInt(_ bound: Int) -> Int { Int(next() % UInt64(max(1, bound))) }
            mutating func nextUnit() -> Double { Double(next() % 10_000) / 10_000.0 }
        }

        for seed in UInt64(1)...UInt64(250) {
            var rng = SplitMix64(state: seed * 1337 + 42)
            let isVideo = (seed % 2 == 0)
            var session = MogCapReviewSession(
                mediaWidth: 1280,
                mediaHeight: 720,
                isVideo: isVideo,
                durationSec: isVideo ? 10.0 : 0
            )

            for step in 0..<35 {
                let op = rng.nextInt(13)
                switch op {
                case 0:
                    session.setMode(rng.nextInt(2) == 0 ? .pin : .draw)
                case 1:
                    session.selectColor(rng.nextInt(10))
                case 2:
                    session.selectEraser()
                case 3:
                    let id = session.beginNewPin(at: MogCapPoint(x: rng.nextUnit(), y: rng.nextUnit()))
                    if rng.nextInt(3) == 0 {
                        session.cancelEditingPin()
                    } else {
                        session.saveEditingPin(text: "note-\(seed)-\(step)")
                    }
                    _ = id
                case 4:
                    if !session.pins.isEmpty {
                        let existing = session.pins[rng.nextInt(session.pins.count)]
                        session.beginEditPin(id: existing.id)
                        session.saveEditingPin(text: "edited-\(step)")
                    }
                case 5:
                    if !session.pins.isEmpty {
                        let p = session.pins[rng.nextInt(session.pins.count)]
                        session.beginDragPin(id: p.id)
                        session.dragPin(id: p.id, to: MogCapPoint(x: rng.nextUnit(), y: rng.nextUnit()))
                        session.endDragPin(id: p.id)
                    }
                case 6:
                    if !session.pins.isEmpty {
                        let p = session.pins[rng.nextInt(session.pins.count)]
                        _ = session.deletePin(id: p.id)
                    }
                case 7:
                    let x0 = rng.nextUnit() * 0.7
                    let y0 = rng.nextUnit() * 0.7
                    _ = session.addStroke(
                        points: [
                            MogCapPoint(x: x0, y: y0),
                            MogCapPoint(x: min(1, x0 + 0.15), y: min(1, y0 + 0.08)),
                            MogCapPoint(x: min(1, x0 + 0.25), y: max(0, y0 - 0.05))
                        ],
                        colorIndex: rng.nextInt(10)
                    )
                case 8:
                    session.selectEraser()
                    if let target = session.visibleStrokes.first, let hitPt = target.points.first {
                        let beforeCount = session.strokes.count
                        let removed = session.eraseAt(point: hitPt)
                        XCTAssertGreaterThanOrEqual(removed, 1, "seed \(seed) step \(step)")
                        XCTAssertEqual(session.strokes.count, beforeCount - removed)
                    } else {
                        _ = session.eraseAt(point: MogCapPoint(x: rng.nextUnit(), y: rng.nextUnit()))
                    }
                case 9:
                    _ = session.undo()
                case 10:
                    if isVideo {
                        session.seek(to: Double(rng.nextInt(101)) / 10.0)
                    }
                case 11:
                    if isVideo {
                        session.togglePlayback()
                        session.advancePlayback(by: 0.4)
                    }
                default:
                    session.prepareForExport()
                    let md = session.generateReviewMarkdown(fileName: isVideo ? "clip.mp4" : "shot.png")
                    XCTAssertTrue(md.hasPrefix("# Review: "))
                }

                // Core invariants that MUST hold after every single step:
                XCTAssertEqual(session.isDrawTrayVisible, session.mode == .draw, "Draw tray visibility invariant")
                XCTAssertTrue((0..<10).contains(session.selectedColorIndex), "Color index bounds")
                let numbered = session.numberedPins
                XCTAssertEqual(numbered.count, session.pins.count)
                let expectedNumbers = session.pins.isEmpty ? [] : Array(1...session.pins.count)
                XCTAssertEqual(numbered.map(\.number), expectedNumbers)
                XCTAssertEqual(Set(session.pins.map(\.id)).count, session.pins.count, "Unique pin IDs")
                XCTAssertEqual(Set(session.strokes.map(\.id)).count, session.strokes.count, "Unique stroke IDs")
                for pin in session.pins {
                    XCTAssertTrue((0.0...1.0).contains(pin.position.x))
                    XCTAssertTrue((0.0...1.0).contains(pin.position.y))
                    if isVideo {
                        let t = pin.timestampSec ?? -1
                        XCTAssertTrue((0.0...session.durationSec).contains(t))
                    } else {
                        XCTAssertNil(pin.timestampSec)
                    }
                }
                if isVideo {
                    XCTAssertTrue((0.0...session.durationSec).contains(session.currentTimeSec))
                    // Numbered pins must be non-decreasing in timestamp.
                    if numbered.count > 1 {
                        for i in 1..<numbered.count {
                            let prevT = numbered[i - 1].pin.timestampSec ?? 0
                            let curT = numbered[i].pin.timestampSec ?? 0
                            XCTAssertLessThanOrEqual(prevT, curT + 0.0005)
                        }
                    }
                }
            }

            // Draining undo stack all the way must eventually return cleanly to 0 pins & 0 strokes.
            var guardCount = 0
            while session.canUndo && guardCount < 200 {
                _ = session.undo()
                guardCount += 1
            }
            XCTAssertTrue(session.pins.isEmpty, "seed \(seed): full undo must clear all pins")
            XCTAssertTrue(session.strokes.isEmpty, "seed \(seed): full undo must clear all strokes")
        }
    }
}
