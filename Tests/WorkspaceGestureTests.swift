import CoreGraphics
import XCTest

final class WorkspaceGestureTests: XCTestCase {
    func testNaturalSwipeDirectionThresholdsAndFastFlick() {
        var machine = WorkspaceSwipeMachine(source: .directTouch)

        // Small jitter below threshold does not trigger.
        machine.begin(at: 1.0)
        XCTAssertNil(machine.update(translation: CGPoint(x: -18, y: 0), velocity: CGPoint(x: -80, y: 0), at: 1.02))

        // Natural swipe left (negative dx) triggers next workspace (+1).
        let next = machine.update(translation: CGPoint(x: -52, y: 8), velocity: CGPoint(x: -120, y: 0), at: 1.05)
        XCTAssertEqual(next, .next)
        XCTAssertEqual(next?.step, 1)
        machine.end(at: 1.08)

        // Natural swipe right (positive dx) after cooldown triggers previous workspace (-1).
        machine.begin(at: 1.40)
        let prev = machine.update(translation: CGPoint(x: 54, y: -10), velocity: CGPoint(x: 110, y: 0), at: 1.44)
        XCTAssertEqual(prev, .previous)
        XCTAssertEqual(prev?.step, -1)
        machine.end(at: 1.48)

        // Fast short flick with aligned velocity triggers below full distance threshold.
        machine.begin(at: 1.80)
        XCTAssertNil(machine.update(translation: CGPoint(x: -28, y: 0), velocity: CGPoint(x: 500, y: 0), at: 1.81))
        let flick = machine.update(translation: CGPoint(x: -28, y: 2), velocity: CGPoint(x: -460, y: 0), at: 1.82)
        XCTAssertEqual(flick, .next)
        machine.end(at: 1.85)
    }

    func testHorizontalDominanceRejectsVerticalAndDiagonalScrolls() {
        var machine = WorkspaceSwipeMachine(source: .directTouch)

        // Pure vertical scroll never triggers.
        machine.begin(at: 1.0)
        XCTAssertNil(machine.update(translation: CGPoint(x: 0, y: -120), at: 1.03))
        XCTAssertTrue(machine.isLockedOutVertically)
        machine.end(at: 1.10)

        // 45-degree diagonal drag (ratio 1.2 <= 1.35) does not trigger.
        machine.begin(at: 1.5)
        XCTAssertNil(machine.update(translation: CGPoint(x: -60, y: 50), at: 1.53))
        machine.end(at: 1.6)

        // Vertical scroll followed by late horizontal drift remains locked out for the rest of the gesture.
        machine.begin(at: 2.0)
        XCTAssertNil(machine.update(translation: CGPoint(x: 4, y: 26), at: 2.02))
        XCTAssertTrue(machine.isLockedOutVertically)
        XCTAssertNil(machine.update(translation: CGPoint(x: -140, y: 30), velocity: CGPoint(x: -600, y: 0), at: 2.05))
        machine.end(at: 2.08)

        // A clean horizontal gesture after ending the vertical drag works immediately.
        machine.begin(at: 2.15)
        XCTAssertEqual(machine.update(translation: CGPoint(x: -55, y: 5), at: 2.18), .next)
        machine.end(at: 2.20)
    }

    func testSingleStepLatchAndTrackpadInertialTailSuppression() {
        var scroll = WorkspaceSwipeMachine(source: .trackpadScroll)

        // One continuous flick switches exactly once even as momentum keeps increasing translation.
        scroll.begin(at: 10.00)
        XCTAssertEqual(scroll.update(translation: CGPoint(x: -46, y: 2), velocity: CGPoint(x: -500, y: 0), at: 10.03), .next)
        XCTAssertNil(scroll.update(translation: CGPoint(x: -120, y: 4), velocity: CGPoint(x: -420, y: 0), at: 10.08))
        XCTAssertNil(scroll.update(translation: CGPoint(x: -280, y: 6), velocity: CGPoint(x: -250, y: 0), at: 10.16))
        XCTAssertNil(scroll.update(translation: CGPoint(x: -440, y: 8), velocity: CGPoint(x: -100, y: 0), at: 10.28))
        scroll.end(at: 10.30)

        // An inertial ghost gesture starting inside the cooldown window is latched out for its entire lifetime,
        // even if its tail continues past the cooldown timestamp.
        scroll.begin(at: 10.32)
        XCTAssertTrue(scroll.isSuppressedByCooldown)
        XCTAssertNil(scroll.update(translation: CGPoint(x: -90, y: 0), velocity: CGPoint(x: -400, y: 0), at: 10.35))
        XCTAssertNil(scroll.update(translation: CGPoint(x: -180, y: 0), velocity: CGPoint(x: -400, y: 0), at: 10.60))
        scroll.end(at: 10.65)

        // A deliberate new trackpad swipe after cooldown succeeds.
        scroll.begin(at: 10.70)
        XCTAssertFalse(scroll.isSuppressedByCooldown)
        XCTAssertEqual(scroll.update(translation: CGPoint(x: 48, y: 0), at: 10.74), .previous)
        scroll.end(at: 10.78)
    }

    func testTrackpadThreeFingerSingleStepLatch() {
        var trackpad = WorkspaceSwipeMachine(source: .trackpadThreeFinger)
        trackpad.begin(at: 5.0)
        XCTAssertEqual(trackpad.update(translation: CGPoint(x: -45, y: 4), at: 5.02), .next)
        XCTAssertNil(trackpad.update(translation: CGPoint(x: -150, y: 4), at: 5.05))
        trackpad.end(at: 5.08)

        // Rapid bounce inside cooldown suppressed.
        trackpad.begin(at: 5.15)
        XCTAssertNil(trackpad.update(translation: CGPoint(x: -60, y: 0), at: 5.17))
        trackpad.end(at: 5.20)

        // Deliberate next swipe after cooldown succeeds.
        trackpad.begin(at: 5.35)
        XCTAssertEqual(trackpad.update(translation: CGPoint(x: -60, y: 0), at: 5.37), .next)
        trackpad.end(at: 5.40)
    }

    func testWorkspaceRangesAndClampingAcrossSingleDualAndCompactModes() {
        // 1. Single iPad: workspaces 1–9 (indices 0...8).
        let single = WorkspaceNavigation.availableSpaces(visibleSpaces: Array(0..<9), isCompact: false, isExternal: false)
        XCTAssertEqual(single, Array(0..<9))
        XCTAssertNil(WorkspaceNavigation.targetWorkspace(current: 0, direction: .previous, spaces: single))
        XCTAssertEqual(WorkspaceNavigation.targetWorkspace(current: 0, direction: .next, spaces: single), 1)
        XCTAssertEqual(WorkspaceNavigation.targetWorkspace(current: 8, direction: .previous, spaces: single), 7)
        XCTAssertNil(WorkspaceNavigation.targetWorkspace(current: 8, direction: .next, spaces: single))

        // 2. Dual display — external monitor: workspaces 1–5 (indices 0...4).
        let external = WorkspaceNavigation.availableSpaces(visibleSpaces: Array(0..<5), isCompact: false, isExternal: true)
        XCTAssertEqual(external, Array(0..<5))
        XCTAssertNil(WorkspaceNavigation.targetWorkspace(current: 0, direction: .previous, spaces: external))
        XCTAssertEqual(WorkspaceNavigation.targetWorkspace(current: 3, direction: .next, spaces: external), 4)
        XCTAssertNil(WorkspaceNavigation.targetWorkspace(current: 4, direction: .next, spaces: external))

        // 3. Dual display — iPad screen: workspaces 6–9 (indices 5...8).
        let dualTablet = WorkspaceNavigation.availableSpaces(visibleSpaces: Array(5..<9), isCompact: false, isExternal: false)
        XCTAssertEqual(dualTablet, Array(5..<9))
        XCTAssertNil(WorkspaceNavigation.targetWorkspace(current: 5, direction: .previous, spaces: dualTablet))
        XCTAssertEqual(WorkspaceNavigation.targetWorkspace(current: 5, direction: .next, spaces: dualTablet), 6)
        XCTAssertNil(WorkspaceNavigation.targetWorkspace(current: 8, direction: .next, spaces: dualTablet))

        // 4. Compact iPhone mode: workspaces 1–5 (indices 0...4).
        let compact = WorkspaceNavigation.availableSpaces(visibleSpaces: Array(0..<9), isCompact: true, isExternal: false)
        XCTAssertEqual(compact, Array(0..<5))
        XCTAssertNil(WorkspaceNavigation.targetWorkspace(current: 0, direction: .previous, spaces: compact))
        XCTAssertEqual(WorkspaceNavigation.targetWorkspace(current: 4, direction: .previous, spaces: compact), 3)
        XCTAssertNil(WorkspaceNavigation.targetWorkspace(current: 4, direction: .next, spaces: compact))

        // Defensive recovery when active workspace was above compact range (e.g. ws 7 = index 6).
        XCTAssertEqual(WorkspaceNavigation.targetWorkspace(current: 6, direction: .previous, spaces: compact), 4)
        XCTAssertNil(WorkspaceNavigation.targetWorkspace(current: 6, direction: .next, spaces: compact))

        // Empty range never crashes.
        XCTAssertNil(WorkspaceNavigation.targetWorkspace(current: 0, direction: .next, spaces: []))
    }

    func testWaybarStripHitZone() {
        XCTAssertTrue(WorkspaceNavigation.isPointInWaybarStrip(CGPoint(x: 200, y: 14), safeAreaTop: 0, barHidden: false, isFullscreen: false))
        XCTAssertTrue(WorkspaceNavigation.isPointInWaybarStrip(CGPoint(x: 200, y: 36), safeAreaTop: 0, barHidden: false, isFullscreen: false))
        XCTAssertFalse(WorkspaceNavigation.isPointInWaybarStrip(CGPoint(x: 200, y: 60), safeAreaTop: 0, barHidden: false, isFullscreen: false))
        XCTAssertFalse(WorkspaceNavigation.isPointInWaybarStrip(CGPoint(x: 200, y: 14), safeAreaTop: 0, barHidden: true, isFullscreen: false))
        XCTAssertFalse(WorkspaceNavigation.isPointInWaybarStrip(CGPoint(x: 200, y: 14), safeAreaTop: 0, barHidden: false, isFullscreen: true))

        // Notched compact screen with top safe area inset.
        XCTAssertTrue(WorkspaceNavigation.isPointInWaybarStrip(CGPoint(x: 150, y: 80), safeAreaTop: 59, barHidden: false, isFullscreen: false))
        XCTAssertFalse(WorkspaceNavigation.isPointInWaybarStrip(CGPoint(x: 150, y: 120), safeAreaTop: 59, barHidden: false, isFullscreen: false))
    }

    func testKeybindingsCatalogDocumentsTouchAndTrackpadSwipeGestures() {
        let swipeSections = KeybindingsCatalog.sections(query: "swipe", leader: .option)
        XCTAssertEqual(swipeSections.count, 1)
        XCTAssertEqual(swipeSections[0].category, .workspacesTiling)
        let ids = Set(swipeSections[0].items.map(\.id))
        XCTAssertTrue(ids.contains("gesture-workspace-touch"))
        XCTAssertTrue(ids.contains("gesture-workspace-trackpad-waybar"))
        XCTAssertTrue(ids.contains("gesture-workspace-trackpad-option"))
    }
}
