import XCTest
import CoreGraphics

/// Batch B round 2 re-gate of 153dd6e: the fixes that are pure logic.
final class BatchBR2FixTests: XCTestCase {
    // MARK: P0-4: a local copy pending beats the peer's clip



    // MARK: P0-5: a manual pull is never dropped and never bypasses the guard



    // MARK: P0-6: the edge pull steps aside for selection, long-press and sideways scroll

    func testAHeldTouchIsALongPressNotAnEdgePull() {
        XCTAssertTrue(WebEdgePan.proceeds(heldFor: 0.05, pageGesture: false), "a crisp pull from the edge")
        XCTAssertFalse(WebEdgePan.proceeds(heldFor: 0.6, pageGesture: false), "held still first: text selection or link preview")
        XCTAssertFalse(WebEdgePan.proceeds(heldFor: WebEdgePan.holdLimit, pageGesture: false))
    }

    func testAPageGestureWinsOverThePull() {
        XCTAssertFalse(WebEdgePan.proceeds(heldFor: 0.05, pageGesture: true), "selection or a horizontal scroller under way")
    }

    // MARK: P1: each overlay is hidden on its own

    private enum Overlay: Hashable { case toasts, card, osd }

    func testHidingTheCardOverTheShotLeavesTheToastsUp() {
        let shot = CGRect(x: 0, y: 0, width: 800, height: 900)
        let hidden = CaptureOverlayCheck.hidden(shown: [Overlay.card: CGRect(x: 600, y: 700, width: 180, height: 120),
                                                        .toasts: CGRect(x: 900, y: 20, width: 300, height: 100)], target: shot)
        XCTAssertEqual(hidden, [.card])
        XCTAssertEqual(CaptureOverlayCheck.hidden(shown: [Overlay.osd: .infinite], target: shot), [.osd])
        XCTAssertEqual(CaptureOverlayCheck.hidden(shown: [Overlay: CGRect](), target: shot), [])
    }

    // MARK: P2: a running configured app is its own Dock item

    func testARunningWebAppIsItsOwnDockItem() {
        let app = UUID(), page = UUID()
        let items = DockModel.items(pinned: ["web", "notes"], windows: [(app, .web, "Mail", false), (page, .web, "Browser", false)],
                                    ownApps: [app])
        XCTAssertEqual(items.map(\.id), ["pin:web", "pin:notes", "win:" + app.uuidString])
        XCTAssertEqual(items[0].running, 1, "only the plain page runs under the Browser globe")
        XCTAssertEqual(items[2].title, "Mail")
        XCTAssertEqual(items[2].running, 1)
    }

    private static var repo: URL { URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent() }
}
