import XCTest

final class H1DockFirstRunTests: XCTestCase {
    // MARK: Dock 4.6
    func testAutoHideConstantsMatchUpstream() {
        XCTAssertEqual(DockModel.triggerDepth, 10)
        XCTAssertEqual(DockModel.triggerMargin, 26)
        XCTAssertEqual(DockModel.tuckDistance, 51)
        // Upstream's 10 pt strip keeps its size; at the bottom it is lifted 10 pt so it starts 20 pt above the edge.
        XCTAssertEqual(DockModel.touchStrip(position: .bottom, frame: .init(x: 100, y: 700, width: 96, height: 48),
                                            in: .init(x: 0, y: 0, width: 400, height: 800)).height, DockModel.triggerDepth)
        XCTAssertEqual(DockModel.hideDelayMilliseconds, 150)
        XCTAssertEqual(DockModel.movingOpacity, 0.45)
    }

    func testDropIndexClampsAndRoundsBySlots() {
        let slot = DockModel.slot
        XCTAssertEqual(DockModel.dropIndex(from: 1, offset: slot * 0.4, count: 5), 1)
        XCTAssertEqual(DockModel.dropIndex(from: 1, offset: slot * 1.6, count: 5), 3)
        XCTAssertEqual(DockModel.dropIndex(from: 1, offset: -slot * 9, count: 5), 0)
        XCTAssertEqual(DockModel.dropIndex(from: 1, offset: slot * 9, count: 5), 4)
        XCTAssertEqual(DockModel.dropIndex(from: 2, offset: 100, count: 0), 2)
    }

    func testNeighboursStepAsideWhileDragging() {
        let slot = DockModel.slot
        // Dragging slot 1 to slot 3: slots 2 and 3 step back; slot 0 and 4 stay.
        XCTAssertEqual(DockModel.shift(index: 1, dragIndex: 1, dropIndex: 3, offset: 70), 70)
        XCTAssertEqual(DockModel.shift(index: 2, dragIndex: 1, dropIndex: 3, offset: 70), -slot)
        XCTAssertEqual(DockModel.shift(index: 3, dragIndex: 1, dropIndex: 3, offset: 70), -slot)
        XCTAssertEqual(DockModel.shift(index: 4, dragIndex: 1, dropIndex: 3, offset: 70), 0)
        XCTAssertEqual(DockModel.shift(index: 0, dragIndex: 1, dropIndex: 3, offset: 70), 0)
        // Dragging slot 3 to slot 1: slots 1 and 2 step forward.
        XCTAssertEqual(DockModel.shift(index: 1, dragIndex: 3, dropIndex: 1, offset: -90), slot)
        XCTAssertEqual(DockModel.shift(index: 2, dragIndex: 3, dropIndex: 1, offset: -90), slot)
        XCTAssertEqual(DockModel.shift(index: 0, dragIndex: 3, dropIndex: 1, offset: -90), 0)
        XCTAssertEqual(DockModel.shift(index: 2, dragIndex: nil, dropIndex: nil, offset: 0), 0)
    }

    func testReorderingSavesPinOrderAndKeepsHiddenPins() {
        let config = DockConfig(pinned: ["terminal", "web", "notes", "some-uninstalled"])
        let items = DockModel.items(pinned: DockModel.normalizedPins(config), windows: [])
        XCTAssertEqual(items.count, 3)
        let moved = DockModel.reordering(items, from: 0, to: 2, in: config)
        XCTAssertEqual(moved.pinned, ["web", "notes", "terminal", "some-uninstalled"])
        // Out-of-range moves leave the config alone.
        XCTAssertEqual(DockModel.reordering(items, from: 0, to: 9, in: config), config)
    }

    // MARK: Opt+F
    func testFullscreenIsOptFAndMonocleIsOptCtrlF() {
        XCTAssertTrue(BindingKey.all.contains { $0.code == .keyboardF && $0.action == "fullscreen" && $0.flags == .alternate })
        XCTAssertTrue(BindingKey.all.contains { $0.code == .keyboardF && $0.action == "monocle" && $0.flags == [.alternate, .control] })
        // ⌥⇧F is Files (Omarchy Folio), nothing else.
        XCTAssertEqual(BindingKey.all.filter { $0.code == .keyboardF && $0.flags == [.alternate, .shift] }.map(\.action), ["files"])
    }

    // MARK: Startup cover
    func testWordmarkSizeFollowsUpstream() {
        XCTAssertEqual(SplashModel.wordmarkSize(containerWidth: 1366).width, 810)
        XCTAssertEqual(SplashModel.wordmarkSize(containerWidth: 500).width, 420)
        XCTAssertEqual(SplashModel.wordmarkSize(containerWidth: 810).height, 730 * 19 / 81, accuracy: 0.001)
        XCTAssertEqual(SplashModel.wordmarkSize(containerWidth: 40).width, 0)
        XCTAssertEqual(SplashModel.barGap, 59)
        XCTAssertEqual(SplashModel.fadeMilliseconds, 420)
    }

    func testSplashBandsCoverNineteenRowsFromAccent() {
        let bands = SplashModel.bands(accent: 0.4, 0.6, 0.9)
        XCTAssertEqual(bands.map(\.start), [0, 5, 7, 11, 14])
        XCTAssertEqual(bands.map(\.end), [5, 7, 11, 14, 19])
        XCTAssertTrue(bands.allSatisfy { $0.rgb.count == 3 && $0.rgb.allSatisfy { (0...1.0001).contains($0) } })
        let lum = bands.map { $0.rgb.reduce(0, +) }
        XCTAssertGreaterThan(lum[0], lum[2]); XCTAssertGreaterThan(lum[2], lum[4])
    }

    func testHSLRoundTrip() {
        let (h, s, l) = SplashModel.hsl(0.2, 0.5, 0.8)
        let rgb = SplashModel.rgb(h, s, l)
        XCTAssertEqual(rgb[0], 0.2, accuracy: 0.001); XCTAssertEqual(rgb[1], 0.5, accuracy: 0.001); XCTAssertEqual(rgb[2], 0.8, accuracy: 0.001)
    }

    func testFirstRunHasTheTwoStockToasts() {
        XCTAssertEqual(FirstRunToasts.all.map(\.title), ["Try a different theme", "Learn Keybindings"])
        XCTAssertEqual(Set(FirstRunToasts.all.map(\.key)).count, 2)
    }

    /// R22 C3 + C8: each welcome toast opens its upstream target when tapped and has a Nerd Font glyph (md-palette-outline,
    /// md-keyboard; both checked for ink in the bundled JetBrainsMono NF with fontTools).
    func testFirstRunToastsCarryTheirActionAndGlyph() {
        XCTAssertEqual(FirstRunToasts.all.map(\.action), ["Themes", "Keybindings"])
        XCTAssertEqual(FirstRunToasts.all.map { $0.glyph.unicodeScalars.map(\.value) }, [[0xF0E0C], [0xF030C]])
    }

    /// R22 C2: persistent (upstream critical) toasts never expire on their own; ordinary ones still do.
    func testPersistentToastsOutliveTheExpiryCutoff() {
        var stack = NotificationStackState()
        let t0 = Date(timeIntervalSince1970: 1_000)
        let sticky = ToastNotification(title: "Learn Keybindings", action: "Keybindings", persistent: true, createdAt: t0)
        let plain = ToastNotification(title: "Copied", createdAt: t0)
        stack.post(sticky); stack.post(plain)
        let expired = stack.expire(olderThan: t0.addingTimeInterval(3600))
        XCTAssertEqual(expired, [plain.id])
        XCTAssertEqual(stack.visible.map(\.id), [sticky.id])
        XCTAssertEqual(stack.visible.first?.action, "Keybindings")
        stack.dismiss(id: sticky.id)
        XCTAssertTrue(stack.visible.isEmpty, "a tap or dismiss still clears it")
    }

    // MARK: Screensaver
    func testScreensaverDefaultsAndLogoAreStock() {
        XCTAssertEqual(ScreensaverState.defaultIdleSeconds, 150)
        XCTAssertTrue(ScreensaverState.idleChoices.map(\.value).contains(ScreensaverState.defaultIdleSeconds),
                      "R22 C7: the Settings picker shows the default as selected")
        XCTAssertEqual(ScreensaverState.idleChoices.map(\.value), ScreensaverState.idleChoices.map(\.value).sorted())
        XCTAssertEqual(ScreensaverState.asciiLogo.count, 10)
        XCTAssertFalse(ScreensaverState.asciiLogo.joined().contains("o m a r c h y"))
        XCTAssertEqual(ScreensaverState.asciiLogo[1], " ▄█████▄    ▄███████████▄    ▄███████   ▄███████   ▄███████   ▄█   █▄    ▄█   █▄")
    }
}
