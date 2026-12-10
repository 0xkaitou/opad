import CoreGraphics
import XCTest

final class WallpaperTransitionTests: XCTestCase {
    private let screen = CGSize(width: 1366, height: 1024)

    /// Exact point-in-convex-quad test (polygon vertices ordered clockwise in screen coordinates: TL, TR, BR, BL).
    private func contains(_ point: CGPoint, in polygon: [CGPoint]) -> Bool {
        guard polygon.count == 4 else { return false }
        for i in 0..<4 {
            let a = polygon[i]
            let b = polygon[(i + 1) % 4]
            let cross = (b.x - a.x) * (point.y - a.y) - (b.y - a.y) * (point.x - a.x)
            if cross <= 0 { return false }
        }
        return true
    }

    func testUpstreamOmarchyConstants() {
        XCTAssertEqual(WallpaperTransition.slant, -0.18, accuracy: 1e-9)
        XCTAssertEqual(WallpaperTransition.durationMilliseconds, 840)
        XCTAssertGreaterThanOrEqual(WallpaperTransition.settleMilliseconds, WallpaperTransition.durationMilliseconds)
    }

    func testPolygonAtProgressZeroIsCollinearSlantedCenterLine() {
        let pts = WallpaperTransition.polygon(in: screen, progress: 0)
        XCTAssertEqual(pts.count, 4)

        let expectedCenterTop = screen.width / 2 - WallpaperTransition.slant * screen.height / 2
        let expectedCenterBottom = screen.width / 2 + WallpaperTransition.slant * screen.height / 2

        XCTAssertEqual(pts[0].x, expectedCenterTop, accuracy: 1e-6)
        XCTAssertEqual(pts[0].y, 0, accuracy: 1e-6)
        XCTAssertEqual(pts[1].x, expectedCenterTop, accuracy: 1e-6)
        XCTAssertEqual(pts[1].y, 0, accuracy: 1e-6)
        XCTAssertEqual(pts[2].x, expectedCenterBottom, accuracy: 1e-6)
        XCTAssertEqual(pts[2].y, screen.height, accuracy: 1e-6)
        XCTAssertEqual(pts[3].x, expectedCenterBottom, accuracy: 1e-6)
        XCTAssertEqual(pts[3].y, screen.height, accuracy: 1e-6)

        // Top is shifted right of bottom by |slant| * height (slope dx/dy == slant == -0.18).
        XCTAssertEqual((pts[2].x - pts[0].x) / screen.height, -0.18, accuracy: 1e-6)
    }

    func testPolygonAtHalfProgressIsSymmetricSlantedBand() {
        let pts = WallpaperTransition.polygon(in: screen, progress: 0.5)
        let centerTop = screen.width / 2 - WallpaperTransition.slant * screen.height / 2
        let centerBottom = screen.width / 2 + WallpaperTransition.slant * screen.height / 2
        let reach = screen.width / 2 + abs(WallpaperTransition.slant) * screen.height / 2 + 4
        let spread = reach * 0.5

        XCTAssertEqual(pts[0], CGPoint(x: centerTop - spread, y: 0))
        XCTAssertEqual(pts[1], CGPoint(x: centerTop + spread, y: 0))
        XCTAssertEqual(pts[2], CGPoint(x: centerBottom + spread, y: screen.height))
        XCTAssertEqual(pts[3], CGPoint(x: centerBottom - spread, y: screen.height))

        // Top and bottom segments are symmetric around their slanted centers and equal width.
        XCTAssertEqual((pts[0].x + pts[1].x) / 2, centerTop, accuracy: 1e-6)
        XCTAssertEqual((pts[2].x + pts[3].x) / 2, centerBottom, accuracy: 1e-6)
        XCTAssertEqual(pts[1].x - pts[0].x, pts[2].x - pts[3].x, accuracy: 1e-6)
        XCTAssertGreaterThan(pts[1].x - pts[0].x, 0)
    }

    func testPolygonAtFullProgressStrictlyCoversAllFourScreenCorners() {
        for size in [screen, CGSize(width: 1024, height: 1366), CGSize(width: 2732, height: 2048)] {
            let pts = WallpaperTransition.polygon(in: size, progress: 1.0)
            // Top edge spans past both left (0) and right (width) edges.
            XCTAssertLessThan(pts[0].x, 0)
            XCTAssertGreaterThan(pts[1].x, size.width)
            // Bottom edge spans past both right (width) and left (0) edges.
            XCTAssertGreaterThan(pts[2].x, size.width)
            XCTAssertLessThan(pts[3].x, 0)
            // Strict interior check slightly inset and exact corner coverage along y=0 / y=height.
            let corners = [
                CGPoint(x: 0, y: 0.001),
                CGPoint(x: size.width, y: 0.001),
                CGPoint(x: size.width, y: size.height - 0.001),
                CGPoint(x: 0, y: size.height - 0.001)
            ]
            for corner in corners {
                XCTAssertTrue(contains(corner, in: pts), "corner \(corner) not covered for size \(size)")
            }
        }
    }

    func testPolygonClampsOutOfRangeProgress() {
        XCTAssertEqual(
            WallpaperTransition.polygon(in: screen, progress: -0.5),
            WallpaperTransition.polygon(in: screen, progress: 0)
        )
        XCTAssertEqual(
            WallpaperTransition.polygon(in: screen, progress: 1.5),
            WallpaperTransition.polygon(in: screen, progress: 1)
        )
    }

    func testShouldAnimateRules() {
        let a = WallpaperTransition.identity(themeID: "builtin:kanagawa", path: "/wallpapers/kanagawa/1.jpg")
        let b = WallpaperTransition.identity(themeID: "builtin:tokyo-night", path: "/wallpapers/tokyo-night/1.jpg")

        XCTAssertFalse(WallpaperTransition.shouldAnimate(from: nil, to: a, animated: true, motionEnabled: true),
                       "initial first render must not animate")
        XCTAssertFalse(WallpaperTransition.shouldAnimate(from: a, to: a, animated: true, motionEnabled: true),
                       "same wallpaper identity (resize/foreground) must not animate")
        XCTAssertFalse(WallpaperTransition.shouldAnimate(from: a, to: b, animated: false, motionEnabled: true),
                       "non-animated backdrops (GlassBackdrop/LockScreenView) must not animate")
        XCTAssertFalse(WallpaperTransition.shouldAnimate(from: a, to: b, animated: true, motionEnabled: false),
                       "Reduce Motion must swap immediately")
        XCTAssertTrue(WallpaperTransition.shouldAnimate(from: a, to: b, animated: true, motionEnabled: true))
    }

    func testRapidSwitchingAndGenerationGuardedSettle() {
        var state = WallpaperTransition.State()
        let a = WallpaperTransition.identity(themeID: "builtin:kanagawa", path: "/a.jpg")
        let b = WallpaperTransition.identity(themeID: "builtin:tokyo-night", path: "/b.jpg")
        let c = WallpaperTransition.identity(themeID: "builtin:everforest", path: "/c.jpg")

        // Initial load: no animation, no outgoing retained.
        let r1 = WallpaperTransition.apply(a, to: &state, animated: true, motionEnabled: true)
        XCTAssertFalse(r1.animate)
        XCTAssertEqual(state.current, a)
        XCTAssertNil(state.outgoing)
        XCTAssertEqual(state.revealProgress, 1)

        // First switch A -> B: animated cut starts from 0 with A as outgoing.
        let r2 = WallpaperTransition.apply(b, to: &state, animated: true, motionEnabled: true)
        XCTAssertTrue(r2.animate)
        XCTAssertEqual(state.current, b)
        XCTAssertEqual(state.outgoing, a)
        XCTAssertEqual(state.revealProgress, 0)

        // Mid-flight rapid switch B -> C: captures B as outgoing, resets progress to 0, bumps generation.
        let r3 = WallpaperTransition.apply(c, to: &state, animated: true, motionEnabled: true)
        XCTAssertTrue(r3.animate)
        XCTAssertGreaterThan(r3.generation, r2.generation)
        XCTAssertEqual(state.current, c)
        XCTAssertEqual(state.outgoing, b)
        XCTAssertEqual(state.revealProgress, 0)

        // Stale settle from A -> B is ignored.
        XCTAssertFalse(WallpaperTransition.settle(generation: r2.generation, in: &state))
        XCTAssertEqual(state.outgoing, b)

        // Same identity reload (e.g. resize during animation) leaves transition intact.
        let rSame = WallpaperTransition.apply(c, to: &state, animated: true, motionEnabled: true)
        XCTAssertFalse(rSame.animate)
        XCTAssertEqual(rSame.generation, r3.generation)
        XCTAssertEqual(state.outgoing, b)

        // Matching settle unmounts outgoing cleanly.
        XCTAssertTrue(WallpaperTransition.settle(generation: r3.generation, in: &state))
        XCTAssertNil(state.outgoing)
        XCTAssertEqual(state.revealProgress, 1)
    }

    func testReduceMotionSwapsImmediatelyWithNoOutgoingRetention() {
        var state = WallpaperTransition.State()
        let a = WallpaperTransition.identity(themeID: "builtin:kanagawa", path: "/a.jpg")
        let b = WallpaperTransition.identity(themeID: "builtin:tokyo-night", path: "/b.jpg")

        WallpaperTransition.apply(a, to: &state, animated: true, motionEnabled: false)
        let swap = WallpaperTransition.apply(b, to: &state, animated: true, motionEnabled: false)
        XCTAssertFalse(swap.animate)
        XCTAssertEqual(state.current, b)
        XCTAssertNil(state.outgoing)
        XCTAssertEqual(state.revealProgress, 1)
    }
}
