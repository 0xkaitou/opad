import XCTest

/// R22b P2 polish: toast placement, the minimize hint, the bar notice, the screensaver search, the dock and QuickKeys.
final class R22bPolishTests: XCTestCase {
    // MARK: Upstream Omarchy 4.6 notification placement (Delivery.deckMargins)

    func testToastStackHangsFixedBelowTheTopBarLikeOmarchy() {
        XCTAssertEqual(NotificationStackLayout.edgeGap, 5)
        XCTAssertEqual(NotificationStackLayout.topInset, ShellGeometry.waybarHeight + 5)
        XCTAssertEqual(NotificationStackLayout.topInset(barOnTop: true), ShellGeometry.waybarHeight + 5)
        XCTAssertEqual(NotificationStackLayout.topInset(barOnTop: false), 5)
        XCTAssertEqual(NotificationStackLayout.trailingInset, 5)
    }

    func testOnlyActionableToastsTakeTaps() {
        XCTAssertFalse(ToastNotification(title: "Layout: Tiling").isActionable, "informational toasts let taps through")
        XCTAssertTrue(ToastNotification(title: "Pick a theme", action: "themes").isActionable)
        XCTAssertTrue(ToastNotification(title: "Done", workspaceIndex: 2).isActionable)
    }

    // MARK: w-NEW-3 / d-N10: ⌥⌃M outside floating explains itself

    func testMinimizeHintNamesTheLayoutSwitch() {
        XCTAssertTrue(MinimizeNotice.floatingOnly.contains("floating"))
        XCTAssertTrue(MinimizeNotice.floatingOnly.contains("⌥⇧T"))
    }

    // MARK: p-N5: transient bar messages clear themselves; "screensaver" finds the local one

    func testBarNoticesExpire() {
        XCTAssertNil(BarNotice.lifetime(for: ""))
        XCTAssertEqual(BarNotice.lifetime(for: "Screensaver: no SSH host"), BarNotice.status)
        XCTAssertEqual(BarNotice.lifetime(for: "Reboot…"), BarNotice.inProgress, "an in-progress message waits for its result")
        XCTAssertLessThan(BarNotice.inProgress, 60, "nothing sticks for minutes")
    }

    private func context(host: String?) -> OmarchyMenuContext {
        OmarchyMenuContext(webApps: [], tuiApps: [], themes: [], activeThemeID: "builtin:tokyo-night", showsHeaders: true,
                           animationsEnabled: true, barHidden: false, telemetryEnabled: false, waybarImportEnabled: false,
                           scratchpadVisible: false, monocleActive: false, followFocus: false, fontFamily: .menlo, fontSizeDelta: 1,
                           leader: .option, activeHostName: host, customWidgets: [], extensions: nil)
    }

    func testScreensaverSearchPicksTheLocalSaverWithoutAHost() {
        var nav = OmarchyMenuNavigator(root: OmarchyMenuCatalog.buildRoot(context: context(host: nil)))
        nav.query = "screensaver"
        XCTAssertEqual(nav.visibleItems.first?.id, "system.localScreensaver")
        XCTAssertFalse(nav.visibleItems.contains { $0.id == "system.screensaver" }, "SSH-only item is hidden without a host")
    }

    func testScreensaverSearchStillRanksLocalFirstWithAHost() {
        var nav = OmarchyMenuNavigator(root: OmarchyMenuCatalog.buildRoot(context: context(host: "arch")))
        nav.query = "screensaver"
        let ids = nav.visibleItems.map(\.id)
        XCTAssertEqual(ids.first, "system.localScreensaver")
        XCTAssertTrue(ids.contains("system.screensaver"), "the host saver is still reachable")
    }

    // MARK: d-N4: restoring several minimized windows keeps the dock out

    func testDockStaysOutWhileMoreWindowsWaitToBeRestored() {
        XCTAssertTrue(DockModel.staysOutAfterActivate(hiddenBefore: 3, hiddenAfter: 2))
        XCTAssertFalse(DockModel.staysOutAfterActivate(hiddenBefore: 1, hiddenAfter: 0), "the last restore tucks it")
        XCTAssertFalse(DockModel.staysOutAfterActivate(hiddenBefore: 2, hiddenAfter: 2), "focusing a visible window tucks it")
        XCTAssertFalse(DockModel.staysOutAfterActivate(hiddenBefore: 0, hiddenAfter: 0))
    }

    // MARK: d-N6: QuickKeys does not flash before GameController reports the keyboard

    func testLaunchTrustsTheLastKnownKeyboard() {
        XCTAssertTrue(KeyboardPresenceLaunch.initial(coalesced: false, lastKnown: true))
        XCTAssertTrue(KeyboardPresenceLaunch.initial(coalesced: true, lastKnown: false))
        XCTAssertFalse(KeyboardPresenceLaunch.initial(coalesced: false, lastKnown: false))
        XCTAssertLessThanOrEqual(KeyboardPresenceLaunch.grace, 2)
    }
}
