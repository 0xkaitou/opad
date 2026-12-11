import CoreGraphics
import XCTest

final class PointerFocusTests: XCTestCase {
    func testDefaultEffectiveFollowFocusIsTrueAndExplicitFalseIsRespected() {
        XCTAssertTrue(PointerPreferences.defaultFollowFocus)
        XCTAssertTrue(PointerPreferences.effectiveFollowFocus(nil))
        XCTAssertTrue(PointerPreferences().effectiveFollowFocus)
        XCTAssertTrue(PointerPreferences(followFocus: nil).effectiveFollowFocus)
        XCTAssertTrue(PointerPreferences(followFocus: true).effectiveFollowFocus)
        XCTAssertFalse(PointerPreferences(followFocus: false).effectiveFollowFocus)
        XCTAssertFalse(PointerPreferences.effectiveFollowFocus(PointerPreferences(followFocus: false)))
    }

    func testFloatingRegionWinsOverOverlappingTiledRegion() {
        let tiledID = UUID()
        let floatingID = UUID()
        let frontFloatID = UUID()

        let tiled = PointerFocusPolicy.Candidate(id: tiledID, zOrder: 0, isFocused: false)
        let floating = PointerFocusPolicy.Candidate(id: floatingID, zOrder: 1, isFocused: false)
        let frontFloat = PointerFocusPolicy.Candidate(id: frontFloatID, zOrder: 2, isFocused: false)

        // Regardless of NSHashTable iteration order, floating always beats tiled, and higher z beats lower z.
        XCTAssertEqual(PointerFocusPolicy.pickTarget(from: [tiled, floating])?.id, floatingID)
        XCTAssertEqual(PointerFocusPolicy.pickTarget(from: [floating, tiled])?.id, floatingID)
        XCTAssertEqual(PointerFocusPolicy.pickTarget(from: [tiled, frontFloat, floating])?.id, frontFloatID)
    }

    func testEnteringNewTileFocusesItImmediately() {
        let tileA = UUID()
        let tileB = UUID()
        var state = PointerFocusPolicy.State()

        let first = PointerFocusPolicy.evaluate(
            candidates: [.init(id: tileA, zOrder: 0, isFocused: false)],
            at: CGPoint(x: 100, y: 100),
            state: &state
        )
        XCTAssertEqual(first, tileA)
        XCTAssertEqual(state.lastRegionID, tileA)

        // Entering tile B immediately focuses tile B.
        let second = PointerFocusPolicy.evaluate(
            candidates: [.init(id: tileB, zOrder: 0, isFocused: false)],
            at: CGPoint(x: 500, y: 100),
            state: &state
        )
        XCTAssertEqual(second, tileB)
        XCTAssertEqual(state.lastRegionID, tileB)
    }

    func testStationaryCursorInUnfocusedTileDoesNotStealKeyboardFocus() {
        let tileB = UUID()
        var state = PointerFocusPolicy.State()

        // Pointer enters B -> B becomes focused.
        XCTAssertEqual(
            PointerFocusPolicy.evaluate(
                candidates: [.init(id: tileB, zOrder: 0, isFocused: false)],
                at: CGPoint(x: 600, y: 300),
                state: &state
            ),
            tileB
        )

        // Keyboard chord shifts focus away from B (now B is unfocused while cursor rests at (600, 300)).
        // Stationary event or tiny sub-threshold jitter (< 6 pt) must NOT steal keyboard focus back to B.
        XCTAssertNil(
            PointerFocusPolicy.evaluate(
                candidates: [.init(id: tileB, zOrder: 0, isFocused: false)],
                at: CGPoint(x: 600, y: 300),
                state: &state
            )
        )
        XCTAssertNil(
            PointerFocusPolicy.evaluate(
                candidates: [.init(id: tileB, zOrder: 0, isFocused: false)],
                at: CGPoint(x: 604, y: 303), // hypot(4, 3) = 5 < 6
                state: &state
            )
        )
    }

    func testMovingCursorSixPointsOrMoreInsideUnfocusedTileRefocusesIt() {
        let tileB = UUID()
        var state = PointerFocusPolicy.State()

        // Pointer enters B at (600, 300).
        XCTAssertEqual(
            PointerFocusPolicy.evaluate(
                candidates: [.init(id: tileB, zOrder: 0, isFocused: false)],
                at: CGPoint(x: 600, y: 300),
                state: &state
            ),
            tileB
        )

        // While B is focused, cursor moves to (640, 320) -> updates anchor without redundant refocus.
        XCTAssertNil(
            PointerFocusPolicy.evaluate(
                candidates: [.init(id: tileB, zOrder: 0, isFocused: true)],
                at: CGPoint(x: 640, y: 320),
                state: &state
            )
        )
        XCTAssertEqual(state.lastFocusPoint, CGPoint(x: 640, y: 320))

        // Keyboard chord shifts focus to A -> B is now unfocused.
        // Moving cursor >= 6 pt from (640, 320) inside B MUST re-focus B!
        XCTAssertEqual(
            PointerFocusPolicy.evaluate(
                candidates: [.init(id: tileB, zOrder: 0, isFocused: false)],
                at: CGPoint(x: 646, y: 320), // distance == 6.0 pt
                state: &state
            ),
            tileB
        )
        XCTAssertEqual(state.lastFocusPoint, CGPoint(x: 646, y: 320))
    }
}
