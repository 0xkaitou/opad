import UIKit
import XCTest

@MainActor
final class KioskChromeTests: XCTestCase {
    private final class Spy: UIViewController {
        var homeIndicator = 0, edges = 0
        override func setNeedsUpdateOfHomeIndicatorAutoHidden() { homeIndicator += 1; super.setNeedsUpdateOfHomeIndicatorAutoHidden() }
        override func setNeedsUpdateOfScreenEdgesDeferringSystemGestures() { edges += 1; super.setNeedsUpdateOfScreenEdgesDeferringSystemGestures() }
    }

    func testPolicyHidesThePillAndNeverDefersTheBottomEdge() {
        XCTAssertTrue(KioskChrome.hidesHomeIndicator)
        XCTAssertTrue(KioskChrome.hidesStatusBar)
        XCTAssertEqual(KioskChrome.deferredEdges, [.top, .left, .right])
        XCTAssertFalse(KioskChrome.deferredEdges.contains(.bottom), "a deferred bottom edge makes iPadOS draw the pill whatever auto-hide says")
    }

    func testGuidedAccessWakeAndKeyWindowChangesReassertThePolicy() {
        XCTAssertTrue(KioskChrome.refreshNotifications.contains(UIAccessibility.guidedAccessStatusDidChangeNotification))
        XCTAssertTrue(KioskChrome.refreshNotifications.contains(UIApplication.didBecomeActiveNotification))
        XCTAssertTrue(KioskChrome.refreshNotifications.contains(UIWindow.didBecomeKeyNotification))
        let center = NotificationCenter(), spy = Spy()
        let tokens = KioskChrome.observe(spy, center: center)
        for name in KioskChrome.refreshNotifications { center.post(name: name, object: nil) }
        XCTAssertEqual(spy.homeIndicator, KioskChrome.refreshNotifications.count)
        XCTAssertEqual(spy.edges, KioskChrome.refreshNotifications.count)
        KioskChrome.stopObserving(tokens, center: center)
        center.post(name: UIAccessibility.guidedAccessStatusDidChangeNotification, object: nil)
        XCTAssertEqual(spy.homeIndicator, KioskChrome.refreshNotifications.count, "stopped observers stay quiet")
    }
}
