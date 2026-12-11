import XCTest
import CoreGraphics

/// Batch B round 2 re-gate of 153dd6e: the fixes that are pure logic.
final class BatchBR2FixTests: XCTestCase {
    // MARK: P0-4: a local copy pending beats the peer's clip

    func testARemoteClipNeverLandsOverALocalCopyStillPending() {
        var state = ClipSyncState()
        let old = ClipPayload(kind: .text, data: Data("old".utf8), at: 1_000)
        state.note(old)
        // The user copies "mine"; before it goes out, the peer has a newer "theirs".
        let mine = ClipPayload(kind: .text, data: Data("mine".utf8), at: 2_000)
        let theirs = ClipPayload(kind: .text, data: Data("theirs".utf8), at: 3_000)
        let localPending = state.shouldSend(mine)
        XCTAssertTrue(localPending)
        XCTAssertTrue(state.shouldApply(theirs), "on its own the peer's clip is newer")
        let race = ClipboardPollRace.after(startCount: 7, nowCount: 7, localPending: localPending)
        XCTAssertFalse(race.applyRemote, "the local copy wins and is sent; the peer's clip is not written over it")
        // Once it went out, the next poll may take a newer peer clip again.
        state.note(mine)
        XCTAssertFalse(state.shouldSend(mine))
        XCTAssertTrue(ClipboardPollRace.after(startCount: 7, nowCount: 7, localPending: false).applyRemote)
    }

    func testACopyMadeMidPollStillWins() {
        XCTAssertFalse(ClipboardPollRace.after(startCount: 7, nowCount: 8).applyRemote)
        XCTAssertTrue(ClipboardPollRace.after(startCount: 7, nowCount: 7).applyRemote)
    }

    // MARK: P0-5: a manual pull is never dropped and never bypasses the guard

    func testAManualActionDuringAPollIsQueuedNotDropped() {
        XCTAssertEqual(ClipboardPollRace.admit(busy: false, manual: true), .run)
        XCTAssertEqual(ClipboardPollRace.admit(busy: false, manual: false), .run)
        XCTAssertEqual(ClipboardPollRace.admit(busy: true, manual: true), .queue, "a pull right after a copy runs after the poll")
        XCTAssertEqual(ClipboardPollRace.admit(busy: true, manual: false), .skip, "an automatic poll just waits for the next tick")
    }

    func testTheControllerHasNoManualBypass() throws {
        let source = try String(contentsOf: Self.repo.appendingPathComponent("App/ClipboardSyncController.swift"), encoding: .utf8)
        XCTAssertFalse(source.contains("|| manual"), "a manual pull goes through the same pending-copy guard")
        XCTAssertTrue(source.contains("race.applyRemote"))
        XCTAssertTrue(source.contains("queuedManual"))
    }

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
