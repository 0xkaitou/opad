import UIKit
import WebKit
import XCTest
@testable import OPad

@MainActor final class WorkspaceGestureIntegrationTests: XCTestCase {
    private func makeSandbox() -> (URL, WindowManager, ShellWindow) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("opad-gesture-\(UUID().uuidString)")
        let wm = WindowManager(storage: dir)
        let window = ShellWindow(frame: CGRect(x: 0, y: 0, width: 1194, height: 834))
        window.manager = wm
        wm.sceneWindow = window
        return (dir, wm, window)
    }

    func testShellWindowConfiguresTouchAndTrackpadGestureRecognizers() {
        let (dir, wm, window) = makeSandbox()
        defer { try? FileManager.default.removeItem(at: dir) }

        let gestures = window.workspaceGestures
        let attached = window.gestureRecognizers ?? []

        XCTAssertTrue(attached.contains(where: { $0 === gestures.directThreeFingerPan }))
        XCTAssertTrue(attached.contains(where: { $0 === gestures.trackpadThreeFingerPan }))
        XCTAssertTrue(attached.contains(where: { $0 === gestures.trackpadScrollPan }))

        // Direct 3-finger touch recognizer
        XCTAssertEqual(gestures.directThreeFingerPan.minimumNumberOfTouches, 3)
        XCTAssertEqual(gestures.directThreeFingerPan.maximumNumberOfTouches, 3)
        XCTAssertEqual(
            gestures.directThreeFingerPan.allowedTouchTypes,
            [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        )
        XCTAssertEqual(gestures.directThreeFingerPan.allowedScrollTypesMask, [])
        XCTAssertFalse(gestures.directThreeFingerPan.cancelsTouchesInView)
        XCTAssertTrue(gestures.directThreeFingerPan.delegate === gestures)

        // Trackpad 3-finger indirect recognizer
        XCTAssertEqual(gestures.trackpadThreeFingerPan.minimumNumberOfTouches, 3)
        XCTAssertEqual(gestures.trackpadThreeFingerPan.maximumNumberOfTouches, 3)
        let indirectTypes = Set(gestures.trackpadThreeFingerPan.allowedTouchTypes)
        XCTAssertTrue(indirectTypes.contains(NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)))
        XCTAssertTrue(indirectTypes.contains(NSNumber(value: UITouch.TouchType.indirect.rawValue)))
        XCTAssertEqual(gestures.trackpadThreeFingerPan.allowedScrollTypesMask, [])
        XCTAssertFalse(gestures.trackpadThreeFingerPan.cancelsTouchesInView)

        // Trackpad continuous scroll fallback recognizer
        XCTAssertEqual(gestures.trackpadScrollPan.allowedScrollTypesMask, .continuous)
        XCTAssertTrue(gestures.trackpadScrollPan.allowedTouchTypes.isEmpty)
        XCTAssertFalse(gestures.trackpadScrollPan.cancelsTouchesInView)

        // Touchscreen 2-finger recognizer
        XCTAssertTrue(attached.contains(where: { $0 === gestures.directTwoFingerPan }))
        XCTAssertEqual(gestures.directTwoFingerPan.minimumNumberOfTouches, 2)
        XCTAssertEqual(gestures.directTwoFingerPan.maximumNumberOfTouches, 2)
        XCTAssertEqual(gestures.directTwoFingerPan.allowedTouchTypes, [NSNumber(value: UITouch.TouchType.direct.rawValue)])
        XCTAssertEqual(gestures.directTwoFingerPan.allowedScrollTypesMask, [])
        XCTAssertFalse(gestures.directTwoFingerPan.cancelsTouchesInView)
        XCTAssertTrue(gestures.directTwoFingerPan.delegate === gestures)

        // System 3-finger text editing HUD disabled on shell root window & controller
        XCTAssertEqual(window.editingInteractionConfiguration, .none)
        let controller = ShellController(wm)
        XCTAssertEqual(controller.editingInteractionConfiguration, .none)
    }

    func testSimultaneousRecognitionWithWebViewAndTerminalGestures() {
        let (dir, _, window) = makeSandbox()
        defer { try? FileManager.default.removeItem(at: dir) }

        let gestures = window.workspaceGestures
        let webView = WKWebView(frame: CGRect(x: 0, y: 38, width: 600, height: 786))
        let terminalScroll = UIScrollView(frame: CGRect(x: 605, y: 38, width: 579, height: 786))
        let terminalPinch = UIPinchGestureRecognizer()
        terminalScroll.addGestureRecognizer(terminalPinch)

        let competitors: [UIGestureRecognizer] = [
            webView.scrollView.panGestureRecognizer,
            terminalScroll.panGestureRecognizer,
            terminalPinch
        ]

        for ours in [gestures.directThreeFingerPan, gestures.trackpadThreeFingerPan, gestures.trackpadScrollPan] {
            for other in competitors {
                XCTAssertTrue(
                    gestures.gestureRecognizer(ours, shouldRecognizeSimultaneouslyWith: other),
                    "Expected \(ours.name ?? "recognizer") to recognize simultaneously with \(type(of: other))"
                )
            }
        }
    }

    func testWorkspaceSwitchingSingleStepClampingAndSuppression() {
        let (dir, wm, window) = makeSandbox()
        defer { try? FileManager.default.removeItem(at: dir) }

        var clock: TimeInterval = 100.0
        window.workspaceGestures.nowProvider = { clock }
        XCTAssertEqual(wm.desk.active, 0)

        // Swiping right at workspace 1 clamps at 0.
        _ = window.workspaceGestures.processSample(state: .began, translation: .zero, velocity: .zero, source: .directTouch, useInputTarget: false)
        clock += 0.03
        XCTAssertEqual(
            window.workspaceGestures.processSample(state: .changed, translation: CGPoint(x: 60, y: 0), velocity: CGPoint(x: 200, y: 0), source: .directTouch, useInputTarget: false),
            .previous
        )
        XCTAssertEqual(wm.desk.active, 0)
        _ = window.workspaceGestures.processSample(state: .ended, translation: CGPoint(x: 80, y: 0), velocity: .zero, source: .directTouch, useInputTarget: false)

        // Natural swipe left advances exactly 1 workspace (0 -> 1) even as translation continues.
        clock += 0.40
        _ = window.workspaceGestures.processSample(state: .began, translation: .zero, velocity: .zero, source: .directTouch, useInputTarget: false)
        clock += 0.03
        XCTAssertEqual(
            window.workspaceGestures.processSample(state: .changed, translation: CGPoint(x: -56, y: 4), velocity: CGPoint(x: -220, y: 0), source: .directTouch, useInputTarget: false),
            .next
        )
        XCTAssertEqual(wm.desk.active, 1)
        clock += 0.04
        XCTAssertNil(
            window.workspaceGestures.processSample(state: .changed, translation: CGPoint(x: -240, y: 4), velocity: CGPoint(x: -500, y: 0), source: .directTouch, useInputTarget: false)
        )
        XCTAssertEqual(wm.desk.active, 1)
        _ = window.workspaceGestures.processSample(state: .ended, translation: CGPoint(x: -260, y: 4), velocity: .zero, source: .directTouch, useInputTarget: false)

        // Modal open blocks workspace swiping.
        wm.panel = "Command palette"
        clock += 0.50
        _ = window.workspaceGestures.processSample(state: .began, translation: .zero, velocity: .zero, source: .trackpadScroll, useInputTarget: false)
        clock += 0.03
        _ = window.workspaceGestures.processSample(state: .changed, translation: CGPoint(x: -60, y: 0), velocity: .zero, source: .trackpadScroll, useInputTarget: false)
        XCTAssertEqual(wm.desk.active, 1)
        _ = window.workspaceGestures.processSample(state: .ended, translation: CGPoint(x: -60, y: 0), velocity: .zero, source: .trackpadScroll, useInputTarget: false)
        wm.panel = nil

        // Compact iPhone mode clamps at workspace 5 (index 4).
        wm.isCompactLayout = true
        wm.desk.active = 4
        clock += 0.60
        _ = window.workspaceGestures.processSample(state: .began, translation: .zero, velocity: .zero, source: .directTouch, useInputTarget: false)
        clock += 0.03
        _ = window.workspaceGestures.processSample(state: .changed, translation: CGPoint(x: -60, y: 0), velocity: .zero, source: .directTouch, useInputTarget: false)
        XCTAssertEqual(wm.desk.active, 4)
        _ = window.workspaceGestures.processSample(state: .ended, translation: CGPoint(x: -60, y: 0), velocity: .zero, source: .directTouch, useInputTarget: false)
    }

    func testDualDisplayDirectVsTrackpadWorkspaceRanges() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("opad-dual-gesture-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }

        let tablet = WindowManager(storage: dir)
        let monitor = WindowManager(storage: dir)
        let coordinator = DisplayCoordinator()
        coordinator.connect(tablet, external: false)
        coordinator.connect(monitor, external: true)

        let tabletWindow = ShellWindow(frame: CGRect(x: 0, y: 0, width: 1194, height: 834))
        tabletWindow.manager = tablet
        tablet.sceneWindow = tabletWindow

        var clock: TimeInterval = 200.0
        tabletWindow.workspaceGestures.nowProvider = { clock }

        // Focus external monitor (workspaces 1–5 = indices 0...4).
        tablet.run("ws1", hardware: true)
        XCTAssertTrue(coordinator.inputTarget(for: tablet) === monitor)
        XCTAssertEqual(monitor.desk.active, 0)
        XCTAssertEqual(tablet.desk.active, 5)

        // Trackpad swipe (useInputTarget: true) switches external display (0 -> 1).
        _ = tabletWindow.workspaceGestures.processSample(state: .began, translation: .zero, velocity: .zero, source: .trackpadThreeFinger, useInputTarget: true)
        clock += 0.03
        _ = tabletWindow.workspaceGestures.processSample(state: .changed, translation: CGPoint(x: -55, y: 0), velocity: .zero, source: .trackpadThreeFinger, useInputTarget: true)
        _ = tabletWindow.workspaceGestures.processSample(state: .ended, translation: CGPoint(x: -60, y: 0), velocity: .zero, source: .trackpadThreeFinger, useInputTarget: true)
        XCTAssertEqual(monitor.desk.active, 1)
        XCTAssertEqual(tablet.desk.active, 5)

        // Direct 3-finger touch on iPad glass switches iPad's own workspaces (5 -> 6), never bleeding into 1–5.
        clock += 0.50
        _ = tabletWindow.workspaceGestures.processSample(state: .began, translation: .zero, velocity: .zero, source: .directTouch, useInputTarget: false)
        clock += 0.03
        _ = tabletWindow.workspaceGestures.processSample(state: .changed, translation: CGPoint(x: -55, y: 0), velocity: .zero, source: .directTouch, useInputTarget: false)
        _ = tabletWindow.workspaceGestures.processSample(state: .ended, translation: CGPoint(x: -60, y: 0), velocity: .zero, source: .directTouch, useInputTarget: false)
        XCTAssertEqual(tablet.desk.active, 6)
        XCTAssertEqual(monitor.desk.active, 1)
    }

    func testWaybarLocationAndOptionHeldEligibility() {
        let (dir, wm, window) = makeSandbox()
        defer { try? FileManager.default.removeItem(at: dir) }

        let gestures = window.workspaceGestures
        XCTAssertTrue(gestures.isOverWaybar(location: CGPoint(x: 240, y: 14), in: window, manager: wm))
        XCTAssertFalse(gestures.isOverWaybar(location: CGPoint(x: 240, y: 200), in: window, manager: wm))

        wm.barHidden = true
        XCTAssertFalse(gestures.isOverWaybar(location: CGPoint(x: 240, y: 14), in: window, manager: wm))
        wm.barHidden = false

        wm.desk.current.fullscreen = true
        XCTAssertFalse(gestures.isOverWaybar(location: CGPoint(x: 240, y: 14), in: window, manager: wm))
        wm.desk.current.fullscreen = nil

        XCTAssertFalse(gestures.isOptionHeld(recognizer: gestures.trackpadScrollPan, manager: wm))
        wm.rightOptionHeld = true
        XCTAssertTrue(gestures.isOptionHeld(recognizer: gestures.trackpadScrollPan, manager: wm))
        wm.rightOptionHeld = false
    }

    func testTwoFingerTouchSwitchesOneWorkspace() {
        let (dir, wm, window) = makeSandbox()
        defer { try? FileManager.default.removeItem(at: dir) }
        var clock: TimeInterval = 50
        window.workspaceGestures.nowProvider = { clock }
        wm.desk.active = 2
        _ = window.workspaceGestures.processSample(state: .began, translation: .zero, velocity: .zero, source: .directTwoFinger, useInputTarget: false)
        clock += 0.03
        XCTAssertEqual(window.workspaceGestures.processSample(state: .changed, translation: CGPoint(x: 70, y: 6), velocity: .zero, source: .directTwoFinger, useInputTarget: false), .previous)
        XCTAssertNil(window.workspaceGestures.processSample(state: .changed, translation: CGPoint(x: 260, y: 6), velocity: .zero, source: .directTwoFinger, useInputTarget: false))
        _ = window.workspaceGestures.processSample(state: .ended, translation: CGPoint(x: 260, y: 6), velocity: .zero, source: .directTwoFinger, useInputTarget: false)
        XCTAssertEqual(wm.desk.active, 1)
    }

    func testSwipeTargetFindsWebTilesAndTheirSidewaysEdges() {
        let (dir, _, window) = makeSandbox()
        defer { try? FileManager.default.removeItem(at: dir) }
        let web = TileWebView(frame: CGRect(x: 0, y: 0, width: 600, height: 600), configuration: WKWebViewConfiguration())
        let tile = BrowserContainerView(webView: web)
        tile.frame = CGRect(x: 100, y: 100, width: 600, height: 600)
        window.addSubview(tile)
        window.isHidden = false
        defer { window.isHidden = true }
        tile.layoutIfNeeded()
        let gestures = window.workspaceGestures

        var target = gestures.swipeTarget(at: CGPoint(x: 400, y: 400), in: window)
        XCTAssertTrue(target.overWebTile)
        XCTAssertTrue(target.webTile === tile)
        XCTAssertEqual(target.gate, .open, "a page that fits never blocks")

        web.scrollView.contentSize = CGSize(width: 1800, height: 600)
        web.scrollView.contentOffset = CGPoint(x: 300, y: 0)
        target = gestures.swipeTarget(at: CGPoint(x: 400, y: 400), in: window)
        XCTAssertEqual(target.gate, .closed, "mid-scroll the page scrolls first")

        XCTAssertFalse(gestures.swipeTarget(at: CGPoint(x: 900, y: 400), in: window).overWebTile)

        XCTAssertTrue(tile.gestureRecognizers?.contains(where: { $0 === tile.edgePan }) == true)
        XCTAssertEqual(tile.edgePan.maximumNumberOfTouches, 1)
        XCTAssertEqual(tile.edgePan.allowedTouchTypes, [NSNumber(value: UITouch.TouchType.direct.rawValue)])
        XCTAssertNil(tile.lastSidewaysScroll)
        tile.pageScrolledSideways()
        XCTAssertNotNil(tile.lastSidewaysScroll)
        tile.removeFromSuperview()
    }

    func testCommandIsReadFromTheEventFlags() {
        XCTAssertTrue(WorkspaceGestureController.isCommandHeld([.command]))
        XCTAssertTrue(WorkspaceGestureController.isCommandHeld([.command, .shift]))
    }

    func testBarPressDownRecognizerAcceptsOnlyPrimarySinglePressWithoutDelay() {
        let rec = BarPressDownRecognizer.Recognizer()
        XCTAssertFalse(rec.cancelsTouchesInView)
        XCTAssertFalse(rec.delaysTouchesBegan)
        XCTAssertFalse(rec.delaysTouchesEnded)
        let other = UITapGestureRecognizer()
        XCTAssertFalse(rec.canPrevent(other))
        XCTAssertFalse(rec.canBePrevented(by: other))

        XCTAssertTrue(BarPressDownRecognizer.Recognizer.acceptsPrimaryPress(touchCount: 1, totalTouches: 1, buttonMask: []))
        XCTAssertTrue(BarPressDownRecognizer.Recognizer.acceptsPrimaryPress(touchCount: 1, totalTouches: 1, buttonMask: .primary))
        XCTAssertFalse(BarPressDownRecognizer.Recognizer.acceptsPrimaryPress(touchCount: 1, totalTouches: 1, buttonMask: .secondary))
        XCTAssertFalse(BarPressDownRecognizer.Recognizer.acceptsPrimaryPress(touchCount: 2, totalTouches: 2, buttonMask: []))
        XCTAssertFalse(BarPressDownRecognizer.Recognizer.acceptsPrimaryPress(touchCount: 1, totalTouches: 2, buttonMask: .primary))
        // Stale ended/cancelled touches in UIEvent.allTouches during rapid trackpad clicks must not drop presses.
        XCTAssertEqual(BarPressDownRecognizer.Recognizer.activeTouchCount(phases: [.began, .ended]), 1)
        XCTAssertEqual(BarPressDownRecognizer.Recognizer.activeTouchCount(phases: [.began, .cancelled]), 1)
        XCTAssertEqual(BarPressDownRecognizer.Recognizer.activeTouchCount(phases: [.began, .stationary]), 2)
    }

    func testWorkspaceClickSwitchClaimsKeyboardFocusSynchronouslyLikeHotkey() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ws-click-focus-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let wm = WindowManager(storage: dir)
        wm.run("terminal")
        wm.run("ws2")
        wm.run("terminal")
        guard let ws2Tile = wm.currentTile?.id else {
            XCTFail("Expected terminal tile on workspace 2")
            return
        }
        wm.run("ws1")
        XCTAssertEqual(wm.desk.active, 0)

        var claimed = 0
        let token = wm.tileResponders.register(ws2Tile) {
            claimed += 1
            return true
        }
        defer { _ = token }

        // Clicking workspace 2 in the Waybar calls wm.run("ws2") with hardware: false.
        wm.run("ws2")
        XCTAssertEqual(wm.desk.active, 1)
        XCTAssertEqual(claimed, 1, "Workspace bar click must hand keyboard focus over synchronously like the hotkey")
    }
}
