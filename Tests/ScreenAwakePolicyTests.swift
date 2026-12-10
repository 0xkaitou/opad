import XCTest
import Foundation

/// iPadOS Auto-Lock owns the display unless the user opted into Stay Awake, and even then never under OPad's own
/// screensaver or lock screen, or in the background.
final class ScreenAwakePolicyTests: XCTestCase {
    func testOffUnlessTheUserSwitchedItOn() {
        XCTAssertFalse(ScreenAwakePolicy.keepAwake(stored: nil, explicit: false), "fresh install")
        XCTAssertFalse(ScreenAwakePolicy.keepAwake(stored: true, explicit: false), "an older build's default-on value")
        XCTAssertFalse(ScreenAwakePolicy.keepAwake(stored: false, explicit: false))
        XCTAssertFalse(ScreenAwakePolicy.keepAwake(stored: nil, explicit: true))
        XCTAssertTrue(ScreenAwakePolicy.keepAwake(stored: true, explicit: true), "opted in")
    }

    func testTheIdleTimerIsOnlyDisabledInFrontUncoveredAndOptedIn() {
        typealias P = ScreenAwakePolicy
        let covers: [Set<P.Cover>] = [[], [.saver], [.lock], [.saver, .lock]]
        for keep in [false, true] { for front in [false, true] { for cover in covers {
            XCTAssertEqual(P.idleTimerDisabled(keepAwake: keep, foreground: front, covers: cover),
                           keep && front && cover.isEmpty, "keep \(keep) front \(front) covers \(cover)")
        } } }
    }
}
