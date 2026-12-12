import XCTest
import UIKit
@testable import OPad

/// R22b chaos audit fixes driven through the real WindowManager, lock controller and popup placement.
@MainActor final class R22bChaosIntegrationTests: XCTestCase {
    private var dir: URL!

    override func setUp() {
        super.setUp()
        dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: dir)
        super.tearDown()
    }

    /// A floating workspace whose every window is minimized, as in the w-NEW-1 / w-NEW-2 repros.
    private func allMinimized(_ count: Int = 1) throws -> (WindowManager, [UUID]) {
        let wm = WindowManager(storage: dir)
        wm.desk.current = Workspace()
        var ids: [UUID] = []
        for _ in 0..<count { ids.append(try XCTUnwrap(wm.open(.terminal))) }
        wm.desk.current.setMode(.floating, in: wm.area)
        for _ in 0..<count { wm.run("minimize") }
        XCTAssertEqual(Set(wm.desk.current.floating?.minimized ?? []), Set(ids))
        return (wm, ids)
    }

    /// w-NEW-1 (P0): ⌥⇧2 with every window hidden sends nothing, so no window lives in two workspaces.
    func testSendWithEveryWindowMinimizedDoesNotDuplicate() throws {
        let (wm, ids) = try allMinimized(2)
        let source = wm.desk.active
        let target = source == 1 ? 2 : 1
        let before = wm.desk.spaces[target].root?.tiles.count ?? 0
        XCTAssertNil(wm.currentTile)
        wm.run("send\(target + 1)")
        XCTAssertEqual(wm.desk.active, source, "nothing was sent, so the desktop stays put")
        XCTAssertEqual(wm.desk.spaces[target].root?.tiles.count ?? 0, before)
        XCTAssertEqual(Set(wm.desk.spaces[source].root?.tiles.map(\.id) ?? []), Set(ids))
        wm.run("close")
        XCTAssertEqual(wm.desk.current.root?.tiles.count, 2, "⌥W never kills a hidden window")
    }

    /// w-NEW-2 (P1): ⌥F with every window hidden is a no-op; the next new window opens normally.
    func testFullscreenWithEveryWindowMinimizedIsANoOp() throws {
        let (wm, _) = try allMinimized()
        wm.run("fullscreen")
        XCTAssertFalse(wm.desk.current.isFullscreen)
        let fresh = try XCTUnwrap(wm.open(.terminal))
        XCTAssertFalse(wm.desk.current.isFullscreen, "a new window must not inherit a ghost fullscreen")
        XCTAssertEqual(wm.currentTile?.id, fresh)
    }

    /// d-N2 (P1): with only hidden windows nothing owns typing, and the hidden terminal reports itself unfocused.
    func testHiddenTerminalIsNotTheKeyTarget() throws {
        let (wm, ids) = try allMinimized()
        XCTAssertNil(wm.desk.current.focus)
        XCTAssertNil(wm.currentTile)
        XCTAssertNotEqual(wm.currentTile?.id, ids[0])
        wm.run("unminimize")
        XCTAssertEqual(wm.currentTile?.id, ids[0], "restoring hands focus back")
    }

    /// p-N4 (P0): the idle saver is suppressed while locked, and unlocking restarts the idle clock.
    func testScreensaverIsSuppressedUnderTheLock() {
        let wm = WindowManager(storage: dir)
        XCTAssertEqual(wm.screensaver.isSuppressed?(), false)
        wm.lock.lock()
        XCTAssertEqual(wm.screensaver.isSuppressed?(), true)
        let lockedAt = wm.screensaver.state.lastActivity
        wm.lock.activate()
        XCTAssertFalse(wm.lock.isLocked)
        XCTAssertEqual(wm.screensaver.isSuppressed?(), false)
        XCTAssertGreaterThanOrEqual(wm.screensaver.state.lastActivity, lockedAt, "the unlock counts as activity")
    }

    /// p-N4: locking takes down a running saver.
    func testLockingDismissesTheSaver() {
        let wm = WindowManager(storage: dir)
        wm.screensaver.startNow()
        XCTAssertTrue(wm.screensaver.isActive)
        wm.lock.lock()
        XCTAssertFalse(wm.screensaver.isActive)
    }

    /// p-N3 (P0): the controller marks a GCKeyboard wake so the shell swallows the same key's press.
    func testControllerKeyWakeIsSwallowedOnce() {
        let wm = WindowManager(storage: dir)
        let start = Date()
        wm.screensaver.startNow(at: start)
        // R24g t-N1: past the start grace (keys inside it neither wake nor type).
        let later = start.addingTimeInterval(ScreensaverState.startGrace + 0.1)
        XCTAssertTrue(wm.screensaver.recordKeyActivity(at: later))
        XCTAssertFalse(wm.screensaver.isActive)
        XCTAssertFalse(wm.screensaver.recordActivity(at: later))
        XCTAssertTrue(wm.screensaver.takeWakeKey(at: later))
        XCTAssertFalse(wm.screensaver.takeWakeKey(at: later))
    }

    /// p-N1: modifiers alone never act on the lock.
    func testModifierKeysAreRecognised() {
        for code: UIKeyboardHIDUsage in [.keyboardLeftAlt, .keyboardRightAlt, .keyboardLeftControl, .keyboardRightControl,
                                         .keyboardLeftShift, .keyboardRightShift, .keyboardLeftGUI, .keyboardRightGUI] {
            XCTAssertTrue(ShellWindow.isModifierKey(code), "\(code.rawValue)")
        }
        for code: UIKeyboardHIDUsage in [.keyboardW, .keyboardQ, .keyboardReturnOrEnter, .keyboardSpacebar, .keyboard1] {
            XCTAssertFalse(ShellWindow.isModifierKey(code), "\(code.rawValue)")
        }
    }

    /// d-N1 (P0): a view that joins a window only after a delay still becomes first responder within the retry budget.
    func testFirstResponderRetryClaimsAViewThatJoinsAWindowLate() async throws {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 400, height: 300))
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        let editor = UITextView(frame: CGRect(x: 0, y: 0, width: 200, height: 100))
        var result: Bool?
        let task = FirstResponderRetry.claim(editor, while: { true }) { result = $0 }
        try await Task.sleep(for: .milliseconds(150)) // ~3 failed tries: the old one-shot claim gave up here
        XCTAssertNil(result)
        window.addSubview(editor)
        await task.value
        XCTAssertEqual(result, true)
        XCTAssertTrue(editor.isFirstResponder)
        editor.resignFirstResponder()
    }

    func testFirstResponderRetryStopsWhenFocusMovesAway() async {
        let editor = UITextView()
        var wanted = true
        var result: Bool?
        let task = FirstResponderRetry.claim(editor, while: { wanted }) { result = $0 }
        wanted = false
        await task.value
        XCTAssertEqual(result, false)
    }

    /// d-N3 (P1) + A7/B4: the parent card's measured size ignores the open submenu, so it never moves; submenus stay in room.
    func testSubmenuOpensBesideTheCardInsideItsRoom() {
        let card = CGSize(width: 160, height: 120), sub = CGSize(width: 150, height: 90)
        XCTAssertEqual(StockPopupMenu.submenuOrigin(card: card, submenu: sub, row: 1, room: nil), CGPoint(x: 160, y: 28))
        let open = CGRect(x: -500, y: -500, width: 2000, height: 2000)
        XCTAssertEqual(StockPopupMenu.submenuOrigin(card: card, submenu: sub, row: 1, room: open), CGPoint(x: 160, y: 28))
        // Right-edge dock: no room to the right of the card, so the submenu flips left instead of covering the dock.
        let rightDock = CGRect(x: -800, y: -400, width: 960, height: 1200)
        XCTAssertEqual(StockPopupMenu.submenuOrigin(card: card, submenu: sub, row: 1, room: rightDock).x, -150)
        // Bottom dock: the room ends just under the card, so the submenu slides up rather than over the icons.
        let bottomDock = CGRect(x: -300, y: -1000, width: 1000, height: 1120)
        let low = StockPopupMenu.submenuOrigin(card: card, submenu: sub, row: 3, room: bottomDock)
        XCTAssertEqual(low.y + sub.height, bottomDock.maxY, accuracy: 0.5)
    }

    func testDockMenuRoomExcludesTheDock() {
        let stage = CGRect(x: 0, y: 0, width: 1032, height: 1376)
        let bottomSlot = CGRect(x: 400, y: 1320, width: 48, height: 48)
        let bottom = DockView.menuRoom(stage, slot: bottomSlot, position: .bottom)
        XCTAssertLessThanOrEqual(bottom.maxY, bottomSlot.minY)
        let rightSlot = CGRect(x: 980, y: 500, width: 48, height: 48)
        let right = DockView.menuRoom(stage, slot: rightSlot, position: .right)
        XCTAssertLessThanOrEqual(right.maxX, rightSlot.minX)
        let leftSlot = CGRect(x: 4, y: 500, width: 48, height: 48)
        XCTAssertGreaterThanOrEqual(DockView.menuRoom(stage, slot: leftSlot, position: .left).minX, leftSlot.maxX)
    }

    func testScratchpadOverlayBlocksWorkspaceLayoutAndMinimizeActions() throws {
        let wm = WindowManager(storage: dir)
        wm.area = CGRect(x: 0, y: 0, width: 1194, height: 800)
        wm.desk.spaces = Array(repeating: Workspace(), count: 9)
        wm.desk.active = 0
        wm.run("scratchpad")
        _ = try XCTUnwrap(wm.open(.terminal))
        wm.run("layout")
        XCTAssertEqual(wm.desk.current.mode, .floating)
        wm.run("move-scratchpad")
        XCTAssertTrue(wm.desk.scratchpad?.visible == true)

        let tilesBefore = wm.desk.current.root?.tiles.map(\.id) ?? []
        let focusBefore = wm.desk.current.focus
        wm.run("minimize")
        wm.run("layout")
        wm.run("popout-toggle")
        XCTAssertEqual(wm.desk.current.mode, .floating, "layout must not mutate workspace while scratchpad is visible")
        XCTAssertEqual(wm.desk.current.floating?.minimized ?? [], [], "minimize must not act on workspace behind scratchpad")
        XCTAssertEqual(wm.desk.current.focus, focusBefore)
        XCTAssertTrue(tilesBefore.contains(try XCTUnwrap(wm.desk.current.focus)))
    }

    func testPlaceUncoversFocusWhenAllSlotsCoveredByPinnedPopouts() throws {
        let wm = WindowManager(storage: dir)
        wm.area = CGRect(x: 0, y: 0, width: 1194, height: 800)
        wm.desk.spaces = Array(repeating: Workspace(), count: 9)
        wm.desk.active = 0
        // Pin two pop-outs on ws0 covering left and right halves of the stage.
        let p1 = try XCTUnwrap(wm.open(.terminal))
        let p2 = try XCTUnwrap(wm.open(.terminal))
        wm.desk.spaces[0].popOut(p1, pin: true, in: wm.area)
        wm.desk.spaces[0].popOut(p2, pin: true, in: wm.area)
        wm.desk.spaces[0].setPopoutFrame(p1, CGRect(x: 0, y: 30, width: 600, height: 770), in: wm.area)
        wm.desk.spaces[0].setPopoutFrame(p2, CGRect(x: 594, y: 30, width: 600, height: 770), in: wm.area)
        // Open two tiles on ws1 directly via wm.open (as Dock / AppGrid / ControlAPI do).
        wm.run("ws2")
        _ = try XCTUnwrap(wm.open(.terminal))
        _ = try XCTUnwrap(wm.open(.terminal))
        XCTAssertFalse(wm.desk.focusCovered(in: wm.area), "keys must never stay parked on a tile hidden under pinned pop-outs")
        XCTAssertNotNil(wm.desk.guestTile, "a covering pinned pop-out takes guest focus when every tile on the workspace is hidden")
    }

    func testScreensaverStartNowRespectsLockScreenSuppression() {
        let wm = WindowManager(storage: dir)
        wm.agentUsage.stop()
        wm.lock.lock()
        XCTAssertTrue(wm.lock.isLocked)
        wm.screensaver.startNow()
        XCTAssertFalse(wm.screensaver.isActive, "screensaver.startNow() must respect isSuppressed?() while Lock Screen is active")
    }
}
