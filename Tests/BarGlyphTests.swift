import XCTest

final class BarGlyphTests: XCTestCase {
    func testBatteryIsUpstreamTenStepFloor() {
        XCTAssertEqual(BarGlyph.battery(percent: 100, charging: false), "\u{F0079}")
        XCTAssertEqual(BarGlyph.battery(percent: 70, charging: false), "\u{F0081}")
        XCTAssertEqual(BarGlyph.battery(percent: 3, charging: false), "\u{F007A}")   // never an alert glyph
        XCTAssertEqual(BarGlyph.battery(percent: 0, charging: false), "\u{F007A}")
        XCTAssertEqual(BarGlyph.battery(percent: 89, charging: false), "\u{F0082}")
        XCTAssertEqual(BarGlyph.battery(percent: 55, charging: true), "\u{F0089}")
        XCTAssertEqual(BarGlyph.battery(percent: 3, charging: true), "\u{F089C}")
        XCTAssertEqual(BarGlyph.battery(percent: 100, charging: true), "\u{F0085}")
        XCTAssertEqual(BarGlyph.battery(percent: 80, charging: true, full: true), "\u{F0085}")
    }
    func testVolumeGlyphThresholds() {
        XCTAssertEqual(BarGlyph.volume(level: 0.9, muted: false), "\u{F028}")
        XCTAssertEqual(BarGlyph.volume(level: 0.5, muted: false), "\u{F027}")
        XCTAssertEqual(BarGlyph.volume(level: 0.1, muted: false), "\u{F026}")
        XCTAssertEqual(BarGlyph.volume(level: 0.9, muted: true), "\u{EEE8}")
    }
    func testEveryGlyphIsOneScalarInThePrivateUseSupplement() {
        let all = [BarGlyph.wifi, BarGlyph.wifiOff, BarGlyph.volume, BarGlyph.headphones, BarGlyph.cast, BarGlyph.mic, BarGlyph.micOff,
                   BarGlyph.awake, BarGlyph.awakeOff, BarGlyph.chevronLeft, BarGlyph.chevronRight, BarGlyph.bellOff, BarGlyph.clipboardPush, BarGlyph.tileActions, BarGlyph.recordDot, BarGlyph.agentBg, BarGlyph.wifiLimited, BarGlyph.volumeMid, BarGlyph.volumeLow, BarGlyph.volumeMuted, BarGlyph.layoutTiling, BarGlyph.layoutScrolling, BarGlyph.layoutFloating]
            + stride(from: 0, through: 100, by: 5).flatMap { [BarGlyph.battery(percent: $0, charging: false), BarGlyph.battery(percent: $0, charging: true)] }
        for glyph in all {
            XCTAssertEqual(glyph.unicodeScalars.count, 1)
            XCTAssertTrue(BarGlyphMetrics.ink[glyph.unicodeScalars.first!.value] != nil, glyph)
        }
    }
}

final class DockGlyphTests: XCTestCase {
    func testEveryTileKindHasAMeasuredNerdFontGlyph() {
        let glyphs = TileKind.allCases.map(DockGlyph.glyph)
        XCTAssertEqual(Set(glyphs).count, TileKind.allCases.count, "one distinct glyph per kind")
        for glyph in glyphs {
            XCTAssertEqual(glyph.unicodeScalars.count, 1)
            XCTAssertNotNil(BarGlyphMetrics.ink[glyph.unicodeScalars.first!.value], "metrics regenerated for \(glyph)")
        }
    }
}

final class DockIconTests: XCTestCase {
    func testGlyphInkScaledToTarget() {
        for kind in TileKind.allCases {
            let glyph = DockGlyph.glyph(kind)
            let m = BarGlyphMetrics.ink[glyph.unicodeScalars.first!.value]!
            let size = DockGlyph.fontSize(for: glyph)
            let side = max(m.xMax - m.xMin, m.yMax - m.yMin) * size / BarGlyphMetrics.unitsPerEm
            XCTAssertEqual(side, DockGlyph.ink, accuracy: 0.001, "\(kind)")
        }
        XCTAssertGreaterThanOrEqual(DockGlyph.badge, 30)
        XCTAssertLessThanOrEqual(DockGlyph.badge, 32)
    }
    func testBadgeColoursDistinctAnsi() {
        let all = TileKind.allCases.map(DockGlyph.badgeANSI)
        XCTAssertEqual(Set(all).count, all.count)
        XCTAssertTrue(all.allSatisfy { (1...7).contains($0) || (9...15).contains($0) }, "a colour, never black or grey")
    }
    func testAppsGridMatchesUpstream() {
        let g = DockGlyph.appsGrid(iconSize: 36)
        XCTAssertEqual(g.square, 7); XCTAssertEqual(g.spacing, 3)
    }
}

final class OpticalGlyphTests: XCTestCase {
    func testInkCentreLandsOnBoxCentre() {
        let size = BarGlyph.size, w = size + 3, h = 26.0
        let samples = [BarGlyph.wifi, BarGlyph.volume, BarGlyph.mic, BarGlyph.awake, BarGlyph.chevronLeft,
                       BarGlyph.battery(percent: 70, charging: false), BarGlyph.battery(percent: 70, charging: true)]
        for glyph in samples {
            let ink = BarGlyphMetrics.ink[glyph.unicodeScalars.first!.value]!
            let o = OpticalGlyph.offset(for: glyph, size: size, boxWidth: w, boxHeight: h)
            let k = size / BarGlyphMetrics.unitsPerEm
            let cx = o.dx + (ink.xMin + ink.xMax) / 2 * k
            // Ink centre measured from the frame top: frame centre + (line centre - ink centre) offset applied.
            let baselineFromTop = h / 2 + (BarGlyphMetrics.ascent - BarGlyphMetrics.descent) / 2 * k   // baseline y with line box centred
            let cy = baselineFromTop + o.dy + OpticalGlyph.renderBias - (ink.yMin + ink.yMax) / 2 * k
            XCTAssertEqual(cx, w / 2, accuracy: 0.001, glyph)
            XCTAssertEqual(cy, h / 2, accuracy: 0.001, glyph)
        }
    }
    func testEveryBarGlyphHasMeasuredInk() {
        for p in stride(from: 0, through: 100, by: 10) {
            for c in [false, true] { XCTAssertNotNil(BarGlyphMetrics.ink[BarGlyph.battery(percent: p, charging: c).unicodeScalars.first!.value]) }
        }
    }
}
