import XCTest

final class ScreensaverEffectsTests: XCTestCase {
    private let logo = ScreensaverState.asciiLogo
    private let columns = 101, rows = 37

    private func scene(_ lines: [String]? = nil) -> ScreensaverScene {
        ScreensaverScene(lines: lines ?? logo, canvasColumns: columns, canvasRows: rows)
    }

    /// The settled logo as (x, y, glyph) triples: every non-blank logo character at its centred canvas cell.
    private func expectedLogo(_ lines: [String], in scene: ScreensaverScene) -> [String] {
        var out: [String] = []
        for (row, line) in lines.enumerated() {
            for (column, ch) in line.enumerated() where !ch.isWhitespace {
                out.append("\(scene.originX + column),\(scene.originY + row),\(ch)")
            }
        }
        return out.sorted()
    }

    private func describe(_ frame: ScreensaverFrame, _ scene: ScreensaverScene) -> [String] {
        frame.live.map { "\(Int($0.x)),\(Int($0.y)),\(scene.glyphs[Int($0.glyph)])" }.sorted()
    }

    private func assertSane(_ frame: ScreensaverFrame, _ scene: ScreensaverScene, _ label: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(frame.dropped, 0, "\(label): frame overflowed", file: file, line: line)
        for s in frame.live {
            XCTAssertTrue(s.x.isFinite && s.y.isFinite, "\(label): non-finite position", file: file, line: line)
            XCTAssertTrue(s.x > -1 && s.x < Float(scene.canvasColumns) && s.y > -1 && s.y < Float(scene.canvasRows),
                          "\(label): (\(s.x), \(s.y)) outside the canvas", file: file, line: line)
            XCTAssertTrue((1...ScreensaverSprite.levels).contains(s.level), "\(label): bad level", file: file, line: line)
            XCTAssertLessThan(Int(s.glyph), scene.glyphs.count, "\(label): bad glyph", file: file, line: line)
        }
    }

    // MARK: Effects

    func testEveryEffectStartsMidAndSettlesExactlyOnTheLogo() {
        var s = scene()
        var frame = ScreensaverFrame(capacity: s.capacity)
        let expected = expectedLogo(logo, in: s)
        XCTAssertEqual(ScreensaverEffect.allCases.count, 8)
        for effect in ScreensaverEffect.allCases {
            XCTAssertTrue((3.5...4.5).contains(effect.duration), "\(effect) runs ~3.5-4.5 s")
            s.prepare(effect: effect, seed: 7)
            s.render(0, into: &frame)
            assertSane(frame, s, "\(effect) start")
            XCTAssertNotEqual(describe(frame, s), expected, "\(effect) does not start settled")

            s.render(effect.duration / 2, into: &frame)
            assertSane(frame, s, "\(effect) mid")
            XCTAssertGreaterThan(frame.count, 0, "\(effect) mid draws something")
            XCTAssertNotEqual(describe(frame, s), expected, "\(effect) is still animating mid-way")

            // Sample the whole run for NaN / bounds.
            var t = 0.0
            while t < effect.duration { s.render(t, into: &frame); assertSane(frame, s, "\(effect) @\(t)"); t += 1.0 / 30 }

            s.render(effect.duration, into: &frame)
            XCTAssertEqual(describe(frame, s), expected, "\(effect) settles on the logo")
            XCTAssertTrue(frame.live.allSatisfy { $0.ink == .accent && $0.level == ScreensaverSprite.levels && $0.x == $0.x.rounded() && $0.y == $0.y.rounded() })
        }
    }

    func testEffectsConvergeBeforeTheirEnd() {
        // No jump at the hand-off to the hold: the last animated frame already shows the logo in place.
        var s = scene()
        var frame = ScreensaverFrame(capacity: s.capacity)
        let expected = expectedLogo(logo, in: s)
        for effect in ScreensaverEffect.allCases {
            s.prepare(effect: effect, seed: 3)
            s.render(effect.duration - 0.02, into: &frame)
            XCTAssertEqual(describe(frame, s), expected, "\(effect) has converged by its last frame")
        }
    }

    func testFramesAreDeterministicPerSeed() {
        var a = scene(), b = scene()
        var fa = ScreensaverFrame(capacity: a.capacity), fb = ScreensaverFrame(capacity: b.capacity)
        for effect in ScreensaverEffect.allCases {
            a.prepare(effect: effect, seed: 99); b.prepare(effect: effect, seed: 99)
            a.render(1.7, into: &fa); b.render(1.7, into: &fb)
            XCTAssertEqual(Array(fa.live), Array(fb.live), "\(effect) is a pure function of seed and time")
        }
        a.prepare(effect: .vortex, seed: 1); b.prepare(effect: .vortex, seed: 2)
        a.render(1, into: &fa); b.render(1, into: &fb)
        XCTAssertNotEqual(Array(fa.live), Array(fb.live), "different seeds differ")
    }

    func testFullCanvasEffectsReachBeyondTheLogo() {
        var s = scene()
        var frame = ScreensaverFrame(capacity: s.capacity)
        let logoBox = (x: s.originX..<(s.originX + s.logoColumns), y: s.originY..<(s.originY + s.logoRows))
        for (effect, t) in [(ScreensaverEffect.beams, 1.2), (.matrix, 2.0), (.rain, 1.0), (.vortex, 0.3)] {
            s.prepare(effect: effect, seed: 11)
            s.render(t, into: &frame)
            XCTAssertTrue(frame.live.contains { !logoBox.x.contains(Int($0.x)) || !logoBox.y.contains(Int($0.y)) },
                          "\(effect) uses the full canvas")
        }
    }

    func testDissolveClearsEverything() {
        var s = scene()
        s.prepare(effect: .print, seed: 5)
        var frame = ScreensaverFrame(capacity: s.capacity)
        s.dissolve(0, into: &frame)
        XCTAssertEqual(describe(frame, s), expectedLogo(logo, in: s))
        s.dissolve(ScreensaverTimeline.dissolve * 0.5, into: &frame)
        XCTAssertGreaterThan(frame.count, 0)
        XCTAssertLessThan(frame.count, s.cells.count + 1)
        s.dissolve(ScreensaverTimeline.dissolve, into: &frame)
        XCTAssertEqual(frame.count, 0)
    }

    // MARK: Timeline

    func testTimelinePhaseBoundaries() {
        var timeline = ScreensaverTimeline(seed: 1)
        let first = ScreensaverTimeline.effect(cycle: 0, seed: 1)
        let d = first.duration, hold = ScreensaverTimeline.hold, dissolve = ScreensaverTimeline.dissolve
        XCTAssertEqual(timeline.position(at: 0).phase, .effect)
        XCTAssertEqual(timeline.position(at: 0).effect, first)
        XCTAssertEqual(timeline.position(at: d - 0.001).phase, .effect)
        XCTAssertEqual(timeline.position(at: d).phase, .hold)
        XCTAssertEqual(timeline.position(at: d + hold - 0.001).phase, .hold)
        let dis = timeline.position(at: d + hold)
        XCTAssertEqual(dis.phase, .dissolve)
        XCTAssertEqual(dis.local, 0, accuracy: 1e-9)
        let next = timeline.position(at: d + hold + dissolve)
        XCTAssertEqual(next.cycle, 1)
        XCTAssertEqual(next.phase, .effect)
        XCTAssertEqual(next.local, 0, accuracy: 1e-9)
        XCTAssertEqual(next.effect, ScreensaverTimeline.effect(cycle: 1, seed: 1))
        XCTAssertNotEqual(next.seed, dis.seed, "each cycle reseeds")
        // Going backwards (a new activation) restarts the walk.
        XCTAssertEqual(timeline.position(at: 0.5).cycle, 0)
        // Hours in, it still lands on the right cycle (matches a fresh walk).
        var fresh = ScreensaverTimeline(seed: 1)
        XCTAssertEqual(timeline.position(at: 3600), fresh.position(at: 3600))
        XCTAssertEqual(timeline.position(at: .nan).cycle, 0)
    }

    func testCycleLengthsMatchSpec() {
        for effect in ScreensaverEffect.allCases {
            XCTAssertEqual(ScreensaverTimeline.cycleLength(effect), effect.duration + 3.0 + 0.6, accuracy: 1e-9)
        }
    }

    func testShuffleNeverRepeatsWithinABagOrBackToBack() {
        for seed: UInt64 in [0, 1, 42, 0xDEAD_BEEF, .max] {
            var previous: ScreensaverEffect?
            var window: [ScreensaverEffect] = []
            for cycle in 0..<(8 * 40) {
                let e = ScreensaverTimeline.effect(cycle: cycle, seed: seed)
                XCTAssertNotEqual(e, previous, "seed \(seed) cycle \(cycle): back-to-back repeat")
                previous = e
                window.append(e)
                if window.count == 8 {
                    XCTAssertEqual(Set(window), Set(ScreensaverEffect.allCases), "seed \(seed): every bag plays all eight once")
                    window.removeAll()
                }
            }
        }
        // Bags are actually shuffled, not a fixed order.
        let orders = Set((0..<10).map { ScreensaverTimeline.bag($0, seed: 9).map(\.rawValue).joined(separator: ",") })
        XCTAssertGreaterThan(orders.count, 1)
    }

    func testPlayerWalksTheLoop() {
        var player = ScreensaverPlayer(lines: logo, canvasColumns: columns, canvasRows: rows, seed: 4)
        let first = ScreensaverTimeline.effect(cycle: 0, seed: 4)
        XCTAssertEqual(player.advance(to: 1).phase, .effect)
        XCTAssertEqual(player.scene.effect, first)
        let hold = player.advance(to: first.duration + 1)
        XCTAssertEqual(hold.phase, .hold)
        XCTAssertEqual(player.frame.count, player.scene.cells.count)
        let next = player.advance(to: ScreensaverTimeline.cycleLength(first) + 0.5)
        XCTAssertEqual(next.cycle, 1)
        XCTAssertEqual(player.scene.effect, next.effect)
        XCTAssertNotEqual(player.scene.effect, first)
    }

    // MARK: Branding

    func testBrandingLoadsCustomFileAndFallsBack() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ss-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        XCTAssertEqual(ScreensaverBranding.load(documents: dir), logo, "missing file: stock logo")

        let file = dir.appendingPathComponent(ScreensaverBranding.fileName)
        try Data().write(to: file)
        XCTAssertEqual(ScreensaverBranding.load(documents: dir), logo, "empty file: stock logo")
        try "  \n\t\n   \r\n".write(to: file, atomically: true, encoding: .utf8)
        XCTAssertEqual(ScreensaverBranding.load(documents: dir), logo, "blank file: stock logo")
        try Data([0xFF, 0xFE, 0x00, 0xD8]).write(to: file)
        XCTAssertEqual(ScreensaverBranding.load(documents: dir), logo, "non-UTF-8 file: stock logo")

        try "\n\r\n HELLO  \r\n\tWORLD\n\n".write(to: file, atomically: true, encoding: .utf8)
        XCTAssertEqual(ScreensaverBranding.load(documents: dir), [" HELLO", "    WORLD"])
    }

    func testMixedBlockAndASCIIInput() {
        let lines = ["█▀▄ OPAD", "▄█▀ v1.0!", "", "░▒▓ ok"]
        var s = scene(lines)
        XCTAssertEqual(s.cells.count, lines.joined().filter { !$0.isWhitespace }.count)
        let shapes = Dictionary(s.cells.map { (s.glyphs[Int($0.glyph)], s.shapes[Int($0.glyph)]) }, uniquingKeysWith: { a, _ in a })
        XCTAssertEqual(shapes["█"], .blocks([SIMD4(0, 0, 1, 1)], shade: 1))
        XCTAssertEqual(shapes["▀"], .blocks([SIMD4(0, 0, 1, 0.5)], shade: 1))
        XCTAssertEqual(shapes["▄"], .blocks([SIMD4(0, 0.5, 1, 1)], shade: 1))
        XCTAssertEqual(shapes["O"], .text)
        XCTAssertEqual(shapes["!"], .text)
        if case .blocks(_, let shade) = shapes["░"]! { XCTAssertLessThan(shade, 1) } else { XCTFail("░ is a block") }
        var frame = ScreensaverFrame(capacity: s.capacity)
        for effect in ScreensaverEffect.allCases {
            s.prepare(effect: effect, seed: 2)
            s.render(effect.duration * 0.4, into: &frame)
            assertSane(frame, s, "mixed \(effect)")
            s.render(effect.duration, into: &frame)
            XCTAssertEqual(describe(frame, s), expectedLogo(lines, in: s), "mixed \(effect) settles")
        }
    }

    func testBlockShapesTileWithoutGaps() {
        // Eighth blocks grow from the bottom / left edge and the full block covers the cell.
        XCTAssertEqual(ScreensaverGlyphShape.of("▁"), .blocks([SIMD4(0, 0.875, 1, 1)], shade: 1))
        XCTAssertEqual(ScreensaverGlyphShape.of("▇"), .blocks([SIMD4(0, 0.125, 1, 1)], shade: 1))
        XCTAssertEqual(ScreensaverGlyphShape.of("▏"), .blocks([SIMD4(0, 0, 0.125, 1)], shade: 1))
        XCTAssertEqual(ScreensaverGlyphShape.of("▉"), .blocks([SIMD4(0, 0, 0.875, 1)], shade: 1))
        XCTAssertEqual(ScreensaverGlyphShape.of("▚"), .blocks([SIMD4(0, 0, 0.5, 0.5), SIMD4(0.5, 0.5, 1, 1)], shade: 1))
        XCTAssertEqual(ScreensaverGlyphShape.of("a"), .text)
        XCTAssertEqual(ScreensaverGlyphShape.of("é"), .text)
    }

    func testTinyCanvasStillFitsTheLogo() {
        var s = ScreensaverScene(lines: logo, canvasColumns: 10, canvasRows: 3)
        XCTAssertGreaterThanOrEqual(s.canvasColumns, s.logoColumns)
        XCTAssertGreaterThanOrEqual(s.canvasRows, s.logoRows)
        var frame = ScreensaverFrame(capacity: s.capacity)
        for effect in ScreensaverEffect.allCases {
            s.prepare(effect: effect, seed: 8)
            s.render(1.5, into: &frame)
            assertSane(frame, s, "tiny \(effect)")
        }
    }

    func testANSIIndexMapping() {
        XCTAssertNil(ScreensaverInk.accent.ansiIndex)
        XCTAssertEqual(ScreensaverInk.red.ansiIndex, 1)
        XCTAssertEqual(ScreensaverInk.cyan.ansiIndex, 6)
        XCTAssertEqual(ScreensaverInk.brightRed.ansiIndex, 9)
        XCTAssertEqual(ScreensaverInk.brightCyan.ansiIndex, 14)
    }
}
