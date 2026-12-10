import XCTest

/// R22b chaos audit: minimized focus, the lock key gate and the screensaver's waking key.
final class R22bChaosTests: XCTestCase {
    let area = CGRect(x: 0, y: 0, width: 1400, height: 900)

    private func floatingWorkspace(_ count: Int) -> (Workspace, [Tile]) {
        var ws = Workspace()
        var tiles: [Tile] = []
        for kind in [TileKind.terminal, .web, .notes, .pencil].prefix(count) {
            let t = Tile(kind: kind); ws.add(t, in: area); tiles.append(t)
        }
        ws.setMode(.floating, in: area)
        return (ws, tiles)
    }

    // MARK: w-NEW-1 / w-NEW-2 / d-N2: nothing is focused once every window is minimized

    func testMinimizingEveryWindowLeavesNoFocus() {
        var (ws, t) = floatingWorkspace(2)
        ws.setMinimized(t[1].id, true)
        XCTAssertEqual(ws.focus, t[0].id, "the visible window takes focus")
        ws.setMinimized(t[0].id, true)
        XCTAssertNil(ws.focus, "w-NEW-1: focus must not stay on a hidden window")
        XCTAssertNil(ws.visibleFocus)
        ws.setMinimized(t[1].id, false)
        XCTAssertEqual(ws.focus, t[1].id, "restoring focuses the restored window")
    }

    func testMinimizingLastFloatingWindowFocusesATiledOne() {
        var (ws, t) = floatingWorkspace(2)
        XCTAssertTrue(ws.tileFloating(t[0].id))
        ws.focus = t[1].id
        ws.setMinimized(t[1].id, true)
        XCTAssertEqual(ws.focus, t[0].id, "a window tiled on the floating workspace is still visible")
    }

    func testVisibleFocusHidesAMinimizedFocus() {
        var (ws, t) = floatingWorkspace(2)
        ws.setMinimized(t[0].id, true)
        ws.focus = t[0].id // any stale path that lands focus on a hidden window
        XCTAssertNil(ws.visibleFocus)
        var desk = Desktop(config: Config())
        desk.current = ws
        XCTAssertNil(desk.focusedTile, "no current tile: ⌥⇧N, terminal keys and chords have nothing to act on")
    }

    func testFullscreenAndMonocleRefuseAHiddenFocus() {
        var (ws, t) = floatingWorkspace(1)
        ws.setMinimized(t[0].id, true)
        XCTAssertFalse(ws.toggleFullscreen(), "w-NEW-2: no ghost fullscreen")
        XCTAssertFalse(ws.isFullscreen)
        XCTAssertFalse(ws.toggleMonocle())
        ws.focus = t[0].id
        XCTAssertFalse(ws.toggleFullscreen())
        XCTAssertFalse(ws.isFullscreen)
    }

    func testCloseWithEverythingMinimizedIsANoOp() {
        var (ws, t) = floatingWorkspace(2)
        ws.setMinimized(t[0].id, true); ws.setMinimized(t[1].id, true)
        ws.close()
        XCTAssertEqual(ws.root?.tiles.count, 2)
    }

    func testCycleFocusSkipsMinimizedWindows() {
        var (ws, t) = floatingWorkspace(3)
        ws.setMinimized(t[1].id, true)
        ws.focus = t[0].id
        for _ in 0..<4 {
            let next = ws.cycleFocus(forward: true)
            XCTAssertNotEqual(next, t[1].id)
        }
        ws.setMinimized(t[0].id, true); ws.setMinimized(t[2].id, true)
        XCTAssertNil(ws.focus)
        XCTAssertNil(ws.cycleFocus(forward: true), "nothing visible to cycle to")
    }

    // MARK: p-N1 / p-N2: the lock owns every key pressed under it until it comes back up

    func testOptionWUnderTheLockIsSwallowedThroughItsKeyUps() {
        var gate = LockKeyGate<String>()
        XCTAssertTrue(gate.began("alt", locked: true, at: 0))
        XCTAssertTrue(gate.began("w", locked: true, at: 0.05)) // W unlocks; the lock is down from here
        XCTAssertTrue(gate.ended("w", locked: false))
        XCTAssertTrue(gate.began("w", locked: false, at: 0.2), "a second W while ⌥ from the lock is held stays with the lock")
        XCTAssertTrue(gate.ended("w", locked: false))
        XCTAssertTrue(gate.ended("alt", locked: false))
        XCTAssertFalse(gate.began("w", locked: false, at: 0.4), "everything released: keys reach the desktop again")
    }

    func testLockGateReleasesAfterALostKeyUp() {
        var gate = LockKeyGate<String>()
        XCTAssertTrue(gate.began("ctrl", locked: true, at: 0))
        XCTAssertTrue(gate.began("q", locked: false, at: 1))
        XCTAssertFalse(gate.began("x", locked: false, at: 1 + LockKeyGate<String>.staleAfter + 0.1),
                       "a key-up that never came cannot wedge the keyboard")
        XCTAssertTrue(gate.held.isEmpty)
    }

    func testLockGatePassesKeysWhenNothingWasHeld() {
        var gate = LockKeyGate<String>()
        XCTAssertFalse(gate.began("a", locked: false, at: 0))
        XCTAssertFalse(gate.ended("a", locked: false))
        XCTAssertTrue(gate.ended("a", locked: true), "key-ups while locked are still the lock's")
    }

    // MARK: p-N3: the key that wakes the screensaver is swallowed

    func testKeyWakeMarksThePressForTheShell() {
        let start = Date(timeIntervalSince1970: 1_000_000)
        var saver = ScreensaverState(idleSeconds: 60, now: start)
        XCTAssertTrue(saver.triggerNow(suppressed: false))
        XCTAssertTrue(saver.recordKeyActivity(at: start.addingTimeInterval(1)), "GCKeyboard sees the key first and wakes")
        XCTAssertFalse(saver.recordActivity(at: start.addingTimeInterval(1.01)), "UIKit's press no longer wakes anything")
        XCTAssertTrue(saver.takeWakeKey(at: start.addingTimeInterval(1.01)), "but it is the waking key: swallow it")
        XCTAssertFalse(saver.takeWakeKey(at: start.addingTimeInterval(1.02)), "only that one press")
    }

    func testWakeKeyMarkExpiresAndIgnoresNonKeyWakes() {
        let start = Date(timeIntervalSince1970: 1_000_000)
        var saver = ScreensaverState(idleSeconds: 60, now: start)
        saver.triggerNow(suppressed: false)
        saver.recordKeyActivity(at: start)
        XCTAssertFalse(saver.takeWakeKey(at: start.addingTimeInterval(ScreensaverState.wakeKeyWindow + 0.1)))
        saver.triggerNow(suppressed: false)
        XCTAssertTrue(saver.wake(at: start.addingTimeInterval(5)))
        XCTAssertFalse(saver.takeWakeKey(at: start.addingTimeInterval(5)), "a tap or lock wake marks no key")
        XCTAssertFalse(saver.recordKeyActivity(at: start.addingTimeInterval(6)), "no saver up: nothing to wake")
        XCTAssertFalse(saver.takeWakeKey(at: start.addingTimeInterval(6)), "so the next key types normally")
    }
}
