import XCTest
import CoreGraphics

/// R22d: lock chord over the screensaver, workspace page clipping, and the Cmd+R settle pass.
final class R22dFixTests: XCTestCase {
    // MARK: p-R22d-1

    func testOnlyTheLockBindingPassesTheWakeGate() {
        XCTAssertTrue(WakeKeyGate<String>.passesThrough(action: "lock"))
        for action in ["close", "terminal", "ws2", "send2", "start-screensaver", "launcher"] {
            XCTAssertFalse(WakeKeyGate<String>.passesThrough(action: action), action)
        }
        XCTAssertFalse(WakeKeyGate<String>.passesThrough(action: nil))
    }

    /// ⌥ wakes the saver, ⌃ and Q go down while ⌥ is held: Q's chord is the lock, so the held keys move to the lock's
    /// gate. Their key-ups stay swallowed (Q) or finish in UIKit (the modifiers, p-NEW-2), and nothing is left wedged.
    func testLockChordOverSaverHandsHeldKeysToLockGate() {
        var wake = WakeKeyGate<String>()
        var lock = LockKeyGate<String>()
        wake.woke(by: ["alt"], at: 0)
        XCTAssertTrue(wake.began("ctrl", at: 0.1))
        XCTAssertTrue(wake.began("q", at: 0.2))
        let handed = wake.handOff()
        XCTAssertEqual(handed, ["alt", "ctrl", "q"])
        XCTAssertTrue(wake.held.isEmpty, "the wake gate opens once it hands off")
        for key in handed { _ = lock.began(key, locked: true, at: 0.2) }
        // Locked now: the lock owns those key-ups.
        XCTAssertTrue(lock.ended("q", locked: true))
        XCTAssertTrue(lock.ended("ctrl", locked: true, isModifier: true), "a held modifier's key-up is the lock's")
        XCTAssertTrue(lock.ended("alt", locked: true, isModifier: true))
        XCTAssertTrue(lock.held.isEmpty)
        // After unlock the next key goes through.
        XCTAssertFalse(lock.began("w", locked: false, at: 10))
        XCTAssertFalse(wake.began("w", at: 10))
    }

    /// ⌥W over the saver: W is not the lock, so it stays swallowed with its key-up and never closes the terminal.
    func testOptWOverSaverStaysSwallowed() {
        var wake = WakeKeyGate<String>()
        wake.woke(by: ["alt"], at: 0)
        XCTAssertFalse(WakeKeyGate<String>.passesThrough(action: "close"))
        XCTAssertTrue(wake.began("w", at: 0.1))
        XCTAssertTrue(wake.ended("w"))
        XCTAssertTrue(wake.ended("alt"))
        XCTAssertFalse(wake.began("w", at: 0.5), "after ⌥ is back up keys land again")
    }

    // MARK: w-NEW-D1

    func testColumnPastRightEdgeIsClippedToItsPage() {
        let page = CGRect(x: 0, y: 0, width: 1000, height: 700)
        let column = CGRect(x: 604, y: 0, width: 400, height: 700) // sticks 4 pt past the right edge
        let shown = WorkspaceSlide.shownPart(frame: column, page: page)
        XCTAssertEqual(shown.maxX, page.maxX)
        XCTAssertEqual(shown.width, 396)
        // The mask, in the window's own coordinates, ends exactly at the page edge.
        let clip = WorkspaceSlide.pageClip(frame: column, page: page)
        XCTAssertEqual(column.minX + clip.maxX, page.maxX)
        // Workspace 1 slid one page left while workspace 2 is active: nothing of it lands on page 2's screen.
        let slide = WorkspaceSlide.offset(space: 0, active: 1, width: page.width)
        let onScreen = shown.offsetBy(dx: slide, dy: 0)
        XCTAssertFalse(onScreen.intersects(page), "ws1's column never ghosts onto ws2")
        XCTAssertTrue(column.offsetBy(dx: slide, dy: 0).intersects(page), "unclipped it would (the bug)")
    }

    func testWindowInsideItsPageIsUntouched() {
        let page = CGRect(x: 0, y: 0, width: 1000, height: 700)
        let frame = CGRect(x: 100, y: 50, width: 300, height: 200)
        let clip = WorkspaceSlide.pageClip(frame: frame, page: page)
        XCTAssertTrue(clip.contains(CGRect(origin: .zero, size: frame.size)))
        XCTAssertEqual(WorkspaceSlide.shownPart(frame: frame, page: page), frame)
    }

    // MARK: n-R2

    func testSettleScriptOnlyRestoresWherePageStillSits() {
        // R22f: "the user moved it" is a real press on the page, not the page leaving where it landed.
        let script = WebModeReload.settleScript(scrollX: 0, scrollY: 1500)
        XCTAssertTrue(script.contains(WebModeReload.userInputFlag))
        XCTAssertTrue(script.contains(WebModeReload.restoreScript(scrollX: 0, scrollY: 1500)))
        XCTAssertTrue(script.hasPrefix("if ("))
    }

    func testRestoreReportingScriptReturnsLandedScroll() {
        let script = WebModeReload.restoreReportingScript(scrollX: 10, scrollY: 1500)
        // R22h: the restore now sits behind the "leave it alone" check (S-1 / S-2).
        XCTAssertTrue(script.hasPrefix("(\(WebModeReload.leftAlone)) ? ({ skipped: true }) : "))
        XCTAssertTrue(script.contains(WebModeReload.restoreScript(scrollX: 10, scrollY: 1500)))
        XCTAssertTrue(script.contains(WebModeReload.armScript(scrollX: 10, scrollY: 1500)))
        XCTAssertTrue(script.hasSuffix("return { x: window.scrollX || 0, y: window.scrollY || 0 }; })();"))
    }
}
