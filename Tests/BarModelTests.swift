import XCTest

final class BarModelTests: XCTestCase {
    func testTopBarClearsTheMicPrivacyDotOnlyWhileTheMicIsLive() {
        XCTAssertEqual(BarTrailingInset.trailing(position: .top, micLive: false), 8)
        XCTAssertEqual(BarTrailingInset.trailing(position: .top, micLive: true), 24)
        XCTAssertEqual(BarTrailingInset.trailing(position: .bottom, micLive: true), 8)
        XCTAssertEqual(BarTrailingInset.trailing(position: .bottom, micLive: false), 8)
    }
    func testWorkspaceSlotsShowFirstFivePlusOccupiedHigher() {
        XCTAssertEqual(BarWorkspaces.slots(occupied: [], total: 9), [0, 1, 2, 3, 4])
        XCTAssertEqual(BarWorkspaces.slots(occupied: [1, 6], total: 9), [0, 1, 2, 3, 4, 6])
        XCTAssertEqual(BarWorkspaces.label(9), "0")
        XCTAssertEqual(BarWorkspaces.label(0), "1")
    }
    func testScrollClampsAtEnds() {
        let s = [0, 1, 2, 3, 4, 6]
        XCTAssertEqual(BarWorkspaces.scrollTarget(slots: s, active: 4, steps: 1), 6)
        XCTAssertNil(BarWorkspaces.scrollTarget(slots: s, active: 6, steps: 3))
        XCTAssertNil(BarWorkspaces.scrollTarget(slots: s, active: 0, steps: -2))
        XCTAssertEqual(BarWorkspaces.scrollTarget(slots: s, active: 1, steps: -5), 0)
        XCTAssertNil(BarWorkspaces.scrollTarget(slots: s, active: 8, steps: 1))
    }
    func testLayoutGlyphsAndOpacity() {
        XCTAssertEqual(BarWorkspaces.glyph(for: .tiling), "\u{F14FB}")
        XCTAssertEqual(BarWorkspaces.glyph(for: .scrolling), "\u{F0765}")
        XCTAssertEqual(BarWorkspaces.glyph(for: .floating), "\u{F0536}")
        XCTAssertEqual(BarWorkspaces.opacity(occupied: false, active: false), 0.5)
        XCTAssertEqual(BarWorkspaces.opacity(occupied: true, active: false), 1)
    }
    func testWheelAccumulatorCarriesRemainder() {
        var w = WheelAccumulator(notch: 40)
        XCTAssertEqual(w.add(30), 0)
        XCTAssertEqual(w.add(30), 1)
        XCTAssertEqual(w.remainder, 20, accuracy: 0.001)
        XCTAssertEqual(w.add(-100), -2)
    }
    func testMistStopsAreUpstream() {
        XCTAssertEqual(BarMist.stops.map(\.alpha), [0.62, 0.61, 0.54, 0.40, 0.24, 0.10, 0.02, 0.0])
        XCTAssertEqual(BarMist.stops.first?.location, 0)
        XCTAssertEqual(BarMist.stops.last?.location, 1)
    }
    func testClockFormatCycleAndSeconds() {
        XCTAssertEqual(ClockFormat.next(after: "dddd HH:mm"), "dddd h:mm AP")
        XCTAssertEqual(ClockFormat.next(after: "yyyy-MM-dd HH:mm"), "dddd HH:mm")
        XCTAssertEqual(ClockFormat.next(after: "custom"), "dddd HH:mm")
        XCTAssertTrue(ClockFormat.needsSeconds("dddd HH:mm:ss"))
        XCTAssertFalse(ClockFormat.needsSeconds("'Sat' HH:mm"))
    }
    func testClockFormatTranslation() {
        XCTAssertEqual(ClockFormat.dateFormat(qt: "dddd h:mm AP", isoWeek: 5), "EEEE h:mm a")
        XCTAssertEqual(ClockFormat.dateFormat(qt: "d MMMM 'W'ww yyyy", isoWeek: 5), "d MMMM 'W'05 yyyy")
        var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!
        let date = c.date(from: DateComponents(year: 2026, month: 11, day: 30, hour: 21, minute: 4))!
        let utc = TimeZone(identifier: "UTC")!
        XCTAssertEqual(ClockFormat.string("dddd HH:mm", from: date, timeZone: utc), "Monday 21:04")
        XCTAssertEqual(ClockFormat.string("d MMMM 'W'ww yyyy", from: date, timeZone: utc), "30 November W49 2026")
        XCTAssertEqual(ClockFormat.string("h:mm AP", from: date, timeZone: utc), "9:04 PM")
    }
    func testFontSizeNormalisesInkTo12pt() {
        for g in [BarGlyph.wifi, BarGlyph.volumeHigh, BarGlyph.battery(percent: 50, charging: false), BarGlyph.awake] {
            let ink = BarGlyphMetrics.ink[g.unicodeScalars.first!.value]!
            let k = BarGlyph.fontSize(for: g) / BarGlyphMetrics.unitsPerEm
            XCTAssertEqual(max(ink.xMax - ink.xMin, ink.yMax - ink.yMin) * k, 12, accuracy: 0.001)
        }
    }
    func testLayoutNotificationReplacesInsteadOfStacking() {
        var state = NotificationStackState()
        for mode in WorkspaceLayoutMode.allCases {
            _ = state.post(ToastNotification(title: LayoutNotice.text(for: mode), replaceKey: LayoutNotice.replaceKey, glyph: LayoutNotice.glyph))
        }
        XCTAssertEqual(state.visible.count, 1)
        XCTAssertEqual(state.history.count, 1)
        XCTAssertEqual(state.visible.first?.title, "Workspace layout set to scrolling")
        XCTAssertEqual(LayoutNotice.text(for: .tiling), "Workspace layout set to tiling")
        XCTAssertEqual(LayoutNotice.glyph, "\u{F10AC}")
        _ = state.post(ToastNotification(title: "other"))
        XCTAssertEqual(state.visible.count, 2)
    }

    // MARK: R20 A01/A02/A03/A04/A08/A09/C3

    func testTrayOrderIsAudioNetworkPower() {
        XCTAssertEqual(BarPanelKind.trayOrder, [.calendar, .audio, .network, .power])
        XCTAssertEqual(BarPanelKind.audio.cycled(1), .network)
        XCTAssertEqual(BarPanelKind.power.cycled(1), .calendar)
        XCTAssertEqual(BarPanelKind.calendar.cycled(-1), .power)
        XCTAssertEqual(BarPanelKind.audio.cycled(-1), .calendar)
        XCTAssertEqual(BarPanelKind.network.cycled(1, available: [.audio, .network]), .audio)
    }

    func testWiFiActionOpensNetworkDropdown() {
        XCTAssertEqual(BarPanelKind.panelName(for: "Wi-Fi"), BarPanelKind.network.rawValue)
        XCTAssertEqual(BarPanelKind.panelName(for: "Themes"), "Themes")
    }

    func testDismissBackdropLeavesTheBarTappable() {
        let size = CGSize(width: 1194, height: 834)
        let rect = BarPanelLayout.dismissRect(in: size, barVisible: true)
        XCTAssertEqual(rect.minY, ShellGeometry.waybarHeight)
        XCTAssertEqual(rect.maxY, 834)
        XCTAssertFalse(rect.contains(CGPoint(x: 1100, y: 13)), "bar icons stay hittable")
        XCTAssertEqual(BarPanelLayout.dismissRect(in: size, barVisible: false), CGRect(origin: .zero, size: size))
    }

    func testPanelPlacementAndMorph() {
        XCTAssertEqual(BarPanelLayout.originX(iconMidX: 1180, screenWidth: 1194), 1194 - 5 - 380)
        XCTAssertEqual(BarPanelLayout.originX(iconMidX: 10, screenWidth: 1194), 5)
        XCTAssertEqual(BarPanelLayout.scaleAnchorX(iconMidX: 1180, originX: 809), (1180 - 809) / 380, accuracy: 0.0001)
        XCTAssertEqual(BarPanelLayout.morphScale, 0.97)
        XCTAssertEqual(BarPanelLayout.inMilliseconds, 180)
        XCTAssertEqual(BarPanelLayout.outMilliseconds, 120)
    }

    func testPanelCursorClampsAndStartsAtTop() {
        var c = BarPanelCursor()
        XCTAssertFalse(c.active)
        c.move(1, count: 3); XCTAssertEqual(c.index, 0)
        c.move(1, count: 3); c.move(1, count: 3); c.move(1, count: 3); XCTAssertEqual(c.index, 2)
        c.move(-5, count: 3); XCTAssertEqual(c.index, 0)
        c.move(2, count: 3); c.clamp(count: 1); XCTAssertEqual(c.index, 0)
        c.clamp(count: 0); XCTAssertNil(c.index)
        XCTAssertEqual(BarPanelKeyAction(rawValue: "modal-mute"), .mute)
        XCTAssertEqual(BarPanelKeyAction(rawValue: "modal-shift-tab"), .previousPanel)
    }

    func testAudioLevelNamesAndSteps() {
        XCTAssertEqual(AudioPanelModel.levelName(volume: 0.5, muted: true), "Muted")
        XCTAssertEqual(AudioPanelModel.levelName(volume: 0, muted: false), "Silenced")
        XCTAssertEqual(AudioPanelModel.levelName(volume: 1, muted: false), "Concert hall")
        XCTAssertEqual(AudioPanelModel.levelName(volume: 0.9, muted: false), "Party mode")
        XCTAssertEqual(AudioPanelModel.levelName(volume: 0.5, muted: false), "Steady groove")
        XCTAssertEqual(AudioPanelModel.levelName(volume: 0.05, muted: false), "Whisper")
        XCTAssertEqual(AudioPanelModel.caption(volume: 0.72, muted: false), "CRANKED UP")
        XCTAssertEqual(AudioPanelModel.percent(0.426), "43%")
        XCTAssertEqual(AudioPanelModel.stepped(0.5, by: 1), 0.55, accuracy: 0.0001)
        XCTAssertEqual(AudioPanelModel.stepped(0.02, by: -1), 0)
        XCTAssertEqual(AudioPanelModel.stepped(0.98, by: 1), 1)
        XCTAssertEqual(AudioPanelModel.heroGlyph(volume: 0.8, muted: true, headphones: false), "\u{EEE8}")
        XCTAssertEqual(AudioPanelModel.heroGlyph(volume: 0.8, muted: false, headphones: false), "\u{F028}")
    }

    func testNetworkTitleCaptionAndGrid() {
        XCTAssertEqual(NetworkPanelModel.title(ssid: nil), "Wi-Fi")
        XCTAssertEqual(NetworkPanelModel.title(ssid: " "), "Wi-Fi")
        XCTAssertEqual(NetworkPanelModel.title(ssid: "Cafe"), "Cafe")
        XCTAssertEqual(NetworkPanelModel.caption(connected: false, phraseIndex: 3), "NOT CONNECTED")
        XCTAssertEqual(NetworkPanelModel.caption(connected: true, phraseIndex: 0), "WIRING BITS")
        XCTAssertEqual(NetworkPanelModel.caption(connected: true, phraseIndex: 7), "WIRING BITS")
        let empty = NetworkPanelModel.grid(.init())
        XCTAssertEqual(empty.map(\.label), ["Ping", "Packet Loss", "Receiving", "Sending", "Downloaded", "Uploaded", "IP Address", "Gateway"])
        XCTAssertTrue(empty.allSatisfy { $0.value == "—" && !$0.copyable })
        let full = NetworkPanelModel.grid(.init(pingMs: 23.4, probes: 4, failedProbes: 1, receivedPerSecond: 2048, sentPerSecond: 12,
                                                receivedTotal: 5 * 1024 * 1024, sentTotal: 900, ip: "100.64.0.1", gateway: nil))
        XCTAssertEqual(full.map(\.value), ["23 ms", "25%", "2.0 KB/s", "12 B/s", "5.0 MB", "900 B", "100.64.0.1", "—"])
        XCTAssertEqual(full.filter(\.copyable).map(\.label), ["IP Address"])
        XCTAssertEqual(NetworkPanelModel.grid(.init(probes: 2, failedProbes: 2))[0].value, "Timeout")
        XCTAssertEqual(NetworkPanelModel.formatPing(4.3), "4.3 ms")
        XCTAssertEqual(NetworkPanelModel.rate(previous: 1000, current: 3000, seconds: 2), 1000)
        XCTAssertEqual(NetworkPanelModel.rate(previous: (1 << 32) - 100, current: 100, seconds: 1), 200)
        XCTAssertEqual(NetworkPanelModel.qrGlyph, "\u{F0432}")
        XCTAssertEqual(NetworkPanelModel.speedGlyph, "\u{F04C5}")
    }

    // MARK: R20 C1/C2

    func testTerminalClaimsFirstResponderWithoutHardwareKeyboardGate() {
        XCTAssertTrue(TerminalFocusPolicy.claimsFirstResponder(focused: true))
        XCTAssertFalse(TerminalFocusPolicy.claimsFirstResponder(focused: true, isFirstResponder: true))
        XCTAssertFalse(TerminalFocusPolicy.claimsFirstResponder(focused: false))
    }

    func testQuickCommandMenuRows() {
        XCTAssertEqual(QuickCommandMenu.glyph, "\u{F01D8}")
        let panel = QuickCommandMenu.entries(panelOpen: true, terminal: true)
        XCTAssertEqual(Array(panel.prefix(2).map(\.title)), ["Select highlighted row", "Dismiss"])
        XCTAssertEqual(panel[1].item, .key("ESC"))
        let terminal = QuickCommandMenu.entries(panelOpen: false, terminal: true, control: true)
        XCTAssertEqual(Array(terminal.prefix(6).map(\.title)), ["Ctrl+Return", "Ctrl+Space", "Ctrl+C", "Ctrl+D", "Ctrl+L", "Ctrl+Z"])
        let plain = QuickCommandMenu.entries(panelOpen: false, terminal: false)
        XCTAssertEqual(plain.first?.title, "Command palette")
        XCTAssertEqual(plain.last?.title, "Switch workspace")
        XCTAssertEqual(plain.last?.submenu?.count, 9)
        XCTAssertEqual(plain.last?.submenu?.last?.item, .command("ws9"))
    }

    // R21: Calendar rides the shared bar-panel slot and the shared key handler.
    func testCalendarIsABarPanelWithItsOwnKeys() {
        XCTAssertEqual(BarPanelKind(rawValue: "Bar Calendar"), .calendar)
        XCTAssertEqual(BarPanelKind.audio.cycled(-1), .calendar)
        XCTAssertEqual(BarPanelKind.calendar.cycled(1), .audio)
        XCTAssertEqual(BarPanelKeyAction(rawValue: "modal-prev-month"), .prevMonth)
        XCTAssertEqual(BarPanelKeyAction(rawValue: "modal-today"), .today)
    }
}

/// H2: A05 power panel model, A10 bar battery order, A11 bar audio scroll / mute.
final class H2PowerChromeCoreTests: XCTestCase {
    func testPowerCaptionRotatesUpstreamPhrasesUppercased() {
        XCTAssertEqual(PowerPanelModel.chargingPhrases.count, 9)
        XCTAssertEqual(PowerPanelModel.dischargingPhrases.count, 9)
        XCTAssertEqual(PowerPanelModel.caption(.charging, percent: 40, phraseIndex: 0), "PUMPING POWER")
        XCTAssertEqual(PowerPanelModel.caption(.charging, percent: 40, phraseIndex: 9), "PUMPING POWER", "wraps")
        XCTAssertEqual(PowerPanelModel.caption(.charging, percent: 40, phraseIndex: 8), "INHALING KILOWATTS")
        XCTAssertEqual(PowerPanelModel.caption(.unplugged, percent: 40, phraseIndex: 1), "SPENDING JOULES")
        XCTAssertEqual(PowerPanelModel.caption(.unplugged, percent: 40, phraseIndex: -1), "MUNCHING RESERVES")
        XCTAssertEqual(PowerPanelModel.caption(.full, percent: 100, phraseIndex: 3), "FULLY CHARGED")
        XCTAssertEqual(PowerPanelModel.caption(.charging, percent: 100, phraseIndex: 3), "FULLY CHARGED")
        XCTAssertEqual(PowerPanelModel.caption(.unknown, percent: nil, phraseIndex: 0), "NO BATTERY")
        XCTAssertTrue(PowerPanelModel.rotates(.unplugged, percent: 50))
        XCTAssertTrue(PowerPanelModel.rotates(.charging, percent: 50))
        XCTAssertFalse(PowerPanelModel.rotates(.full, percent: 100))
        XCTAssertFalse(PowerPanelModel.rotates(.unplugged, percent: nil))
        XCTAssertEqual(PowerPanelModel.phraseInterval, 2.8)
        XCTAssertEqual(PowerPanelModel.title, "Battery")
    }

    func testPowerGridLevelStateLowPowerThermal() {
        let grid = PowerPanelModel.grid(percent: 73, battery: .unplugged, lowPower: true, thermal: .serious)
        XCTAssertEqual(grid.map(\.label), ["Level", "State", "Low-Power Mode", "Thermal state"])
        XCTAssertEqual(grid.map(\.value), ["73%", "On battery", "On", "Serious"])
        XCTAssertEqual(PowerPanelModel.grid(percent: 100, battery: .full, lowPower: false, thermal: .nominal).map(\.value),
                       ["100%", "Fully charged", "Off", "Nominal"])
        XCTAssertEqual(PowerPanelModel.grid(percent: 20, battery: .charging, lowPower: false, thermal: .fair).map(\.value),
                       ["20%", "Charging", "Off", "Fair"])
        XCTAssertEqual(PowerPanelModel.grid(percent: nil, battery: .unknown, lowPower: false, thermal: .critical).map(\.value),
                       ["—", "—", "Off", "Critical"])
        XCTAssertEqual(PowerPanelModel.stateLabel(.unknown, percent: 50), "Unknown")
        XCTAssertEqual(PowerPanelModel.rowIDs, ["awake"], "no non-upstream Lock button row")
    }

    func testPowerBarFractionAndFillMatchUpstream() {
        XCTAssertEqual(PowerPanelModel.barHeight, 8)
        XCTAssertEqual(PowerPanelModel.barRadius, 4)
        XCTAssertEqual(PowerPanelModel.trackAlpha, 0.12)
        XCTAssertEqual(PowerPanelModel.fillMilliseconds, 320)
        XCTAssertEqual(PowerPanelModel.fraction(50), 0.5)
        XCTAssertEqual(PowerPanelModel.fraction(140), 1)
        XCTAssertEqual(PowerPanelModel.fraction(-3), 0)
        XCTAssertEqual(PowerPanelModel.fraction(nil), 0)
        XCTAssertEqual(PowerPanelModel.fillWidth(track: 352, percent: 50), 176)
        XCTAssertEqual(PowerPanelModel.fillWidth(track: 352, percent: 1), 8, "never thinner than the bar is tall")
        XCTAssertEqual(PowerPanelModel.fillWidth(track: 352, percent: 100), 352)
        XCTAssertEqual(PowerPanelModel.fillWidth(track: 352, percent: nil), 0)
    }

    func testBarBatteryLabelSitsLeftOfIconWithSixPointGap() {
        XCTAssertEqual(BarBatteryLayout.items(percent: 42, showPercent: true), [.label("42%"), .icon])
        XCTAssertEqual(BarBatteryLayout.items(percent: 42, showPercent: false), [.icon])
        XCTAssertEqual(BarBatteryLayout.items(percent: 120, showPercent: true), [.label("100%"), .icon])
        XCTAssertEqual(BarBatteryLayout.spacing, 6)
        XCTAssertEqual(BarBatteryLayout.trailingPad, 0)
    }

    func testBarVolumeScrollStepsFivePercentAndClamps() {
        XCTAssertEqual(BarVolume.step, 0.05)
        XCTAssertEqual(BarVolume.scrolled(volume: 0.5, steps: 1), 0.55, accuracy: 1e-9)
        XCTAssertEqual(BarVolume.scrolled(volume: 0.5, steps: -1), 0.45, accuracy: 1e-9)
        XCTAssertEqual(BarVolume.scrolled(volume: 0.5, steps: 3), 0.65, accuracy: 1e-9)
        XCTAssertEqual(BarVolume.scrolled(volume: 0.98, steps: 1), 1)
        XCTAssertEqual(BarVolume.scrolled(volume: 0.02, steps: -1), 0)
        XCTAssertEqual(BarVolume.scrolled(volume: 0.333, steps: 1), 0.38, accuracy: 1e-9, "snapped to whole percent")
        let muted = BarVolume.MuteState(muted: true, restore: 0.6)
        XCTAssertEqual(BarVolume.scrolled(volume: 0, steps: 1, mute: muted), 0.65, accuracy: 1e-9, "steps from the restore level")
    }

    func testBarVolumeScrollShowsVolumeOSD() {
        XCTAssertEqual(BarVolume.scrollOSD(volume: 0.55), .volume(percent: 55, muted: false))
        let content = OSDModel.content(for: BarVolume.scrollOSD(volume: 0.55))
        XCTAssertEqual(content.label, "55%")
        XCTAssertEqual(content.progress ?? -1, 0.55, accuracy: 1e-9)
        XCTAssertEqual(content.glyph, OSDModel.volumeHigh)
        XCTAssertEqual(OSDModel.content(for: BarVolume.scrollOSD(volume: 0)).glyph, OSDModel.volumeMuted)
    }

    func testBarVolumeMuteToggleParksAtZeroAndRestores() {
        var state = BarVolume.MuteState()
        XCTAssertEqual(state.toggle(current: 0.7), 0)
        XCTAssertTrue(state.muted)
        XCTAssertEqual(state.restore, 0.7)
        XCTAssertEqual(state.toggle(current: 0), 0.7)
        XCTAssertFalse(state.muted)
        // Muting at 0 keeps the previous restore level.
        XCTAssertEqual(state.toggle(current: 0), 0)
        XCTAssertEqual(state.toggle(current: 0), 0.7)
    }
}
