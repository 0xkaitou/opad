import Foundation

// Omarchy's screensaver runs `tte` (TerminalTextEffects, now `ttfx`) with a random effect over `logo.txt` / the
// branding `screensaver.txt`. This is a Swift re-implementation of eight of those effects in their spirit (beams,
// rain, matrix, decrypt, waves, slide, a vortex and print), not a port: the timing and symbol sets follow tte's
// defaults where noted (see THIRD_PARTY.md). Everything here is pure and seeded, so a frame is a function of
// (effect, seed, time): the same inputs always give the same cells, and the per-frame path writes into
// preallocated buffers only.

/// One of the eight looping effects.
enum ScreensaverEffect: String, CaseIterable, Sendable {
    case beams, rain, matrix, decrypt, waves, slide, vortex, print

    /// How long the effect plays before the logo is fully settled (the effect then holds the crisp logo).
    var duration: Double {
        switch self {
        case .beams: return 4.5
        case .rain: return 4.2
        case .matrix: return 4.5
        case .decrypt: return 4.0
        case .waves: return 4.0
        case .slide: return 3.5
        case .vortex: return 4.0
        case .print: return 4.0
        }
    }
}

/// Colour role of a cell. The view maps these onto the active theme (accent, foreground, muted, ANSI 1-6 and 9-14).
enum ScreensaverInk: UInt8, CaseIterable, Sendable {
    case accent, foreground, muted
    case red, green, yellow, blue, magenta, cyan
    case brightRed, brightGreen, brightYellow, brightBlue, brightMagenta, brightCyan

    /// The ANSI palette index for the hue roles, nil for the theme roles.
    var ansiIndex: Int? {
        switch self {
        case .accent, .foreground, .muted: return nil
        case .red, .green, .yellow, .blue, .magenta, .cyan: return Int(rawValue - ScreensaverInk.red.rawValue) + 1
        default: return Int(rawValue - ScreensaverInk.brightRed.rawValue) + 9
        }
    }
}

/// One drawn cell: a position in canvas cells (column, row; fractional while moving), a glyph index into the scene's
/// glyph table, a colour role and an intensity level (1...8, mixed from the background towards the ink).
struct ScreensaverSprite: Equatable, Sendable {
    var x: Float
    var y: Float
    var glyph: UInt16
    var ink: ScreensaverInk
    var level: UInt8
    static let levels: UInt8 = 8
}

/// Preallocated output for one frame: `sprites[0..<count]` are live.
struct ScreensaverFrame {
    private(set) var sprites: [ScreensaverSprite]
    private(set) var count = 0
    /// Sprites that did not fit (a sizing bug if ever non-zero).
    private(set) var dropped = 0

    init(capacity: Int) {
        sprites = Array(repeating: ScreensaverSprite(x: 0, y: 0, glyph: 0, ink: .accent, level: 0), count: max(capacity, 1))
    }

    mutating func reset() { count = 0; dropped = 0 }

    @inline(__always) mutating func append(_ sprite: ScreensaverSprite) {
        if count < sprites.count { sprites[count] = sprite; count += 1 } else { dropped += 1 }
    }

    var live: ArraySlice<ScreensaverSprite> { sprites[0..<count] }
}

/// Seeded SplitMix64: the effects never touch the system RNG.
struct ScreensaverRNG {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    /// Uniform in 0..<1.
    mutating func unit() -> Float { Float(next() >> 40) / Float(1 << 24) }
    mutating func range(_ lower: Float, _ upper: Float) -> Float { lower + (upper - lower) * unit() }
    mutating func below(_ n: Int) -> Int { n <= 1 ? 0 : Int(next() % UInt64(n)) }

    /// Stateless hash of a few integers to 0..<1, for per-frame flicker that must not depend on frame history.
    @inline(__always) static func hash(_ seed: UInt64, _ a: Int, _ b: Int, _ c: Int = 0) -> Float {
        var x = seed ^ (UInt64(truncatingIfNeeded: a) &* 0x9E37_79B9_7F4A_7C15)
        x ^= UInt64(truncatingIfNeeded: b) &* 0xC2B2_AE3D_27D4_EB4F
        x ^= UInt64(truncatingIfNeeded: c) &* 0x1656_67B1_9E37_79F9
        x ^= x >> 29; x = x &* 0xBF58_476D_1CE4_E5B9; x ^= x >> 32
        return Float(x >> 40) / Float(1 << 24)
    }
}

/// How a glyph is drawn: block elements become pixel-snapped rectangles (fractions of a cell, which is one unit wide
/// and two tall), anything else is text.
enum ScreensaverGlyphShape: Equatable {
    /// Up to four rects in cell fractions (x0, y0, x1, y1) and an intensity multiplier for the shade glyphs.
    case blocks([SIMD4<Float>], shade: Float)
    case text

    static func of(_ glyph: Character) -> ScreensaverGlyphShape {
        guard let scalar = glyph.unicodeScalars.first, glyph.unicodeScalars.count == 1 else { return .text }
        let v = scalar.value
        func r(_ x0: Float, _ y0: Float, _ x1: Float, _ y1: Float) -> SIMD4<Float> { SIMD4(x0, y0, x1, y1) }
        let ul = r(0, 0, 0.5, 0.5), ur = r(0.5, 0, 1, 0.5), ll = r(0, 0.5, 0.5, 1), lr = r(0.5, 0.5, 1, 1)
        switch v {
        case 0x2588: return .blocks([r(0, 0, 1, 1)], shade: 1)                     // █
        case 0x2580: return .blocks([r(0, 0, 1, 0.5)], shade: 1)                   // ▀
        case 0x2581...0x2587: return .blocks([r(0, 1 - Float(v - 0x2580) / 8, 1, 1)], shade: 1) // ▁..▇ lower eighths
        case 0x2589...0x258F: return .blocks([r(0, 0, Float(0x2590 - v) / 8, 1)], shade: 1)      // ▉..▏ left eighths
        case 0x2590: return .blocks([r(0.5, 0, 1, 1)], shade: 1)                   // ▐
        case 0x2591: return .blocks([r(0, 0, 1, 1)], shade: 0.35)                  // ░
        case 0x2592: return .blocks([r(0, 0, 1, 1)], shade: 0.6)                   // ▒
        case 0x2593: return .blocks([r(0, 0, 1, 1)], shade: 0.85)                  // ▓
        case 0x2594: return .blocks([r(0, 0, 1, 0.125)], shade: 1)                 // ▔
        case 0x2595: return .blocks([r(0.875, 0, 1, 1)], shade: 1)                 // ▕
        case 0x2596: return .blocks([ll], shade: 1)                                // ▖
        case 0x2597: return .blocks([lr], shade: 1)                                // ▗
        case 0x2598: return .blocks([ul], shade: 1)                                // ▘
        case 0x2599: return .blocks([ul, ll, lr], shade: 1)                        // ▙
        case 0x259A: return .blocks([ul, lr], shade: 1)                            // ▚
        case 0x259B: return .blocks([ul, ur, ll], shade: 1)                        // ▛
        case 0x259C: return .blocks([ul, ur, lr], shade: 1)                        // ▜
        case 0x259D: return .blocks([ur], shade: 1)                                // ▝
        case 0x259E: return .blocks([ur, ll], shade: 1)                            // ▞
        case 0x259F: return .blocks([ur, ll, lr], shade: 1)                        // ▟
        default: return .text
        }
    }
}

/// Branding text: `Documents/screensaver.txt` when present and not blank, else the stock Omarchy `logo.txt`.
enum ScreensaverBranding {
    static let fileName = "screensaver.txt"
    static let maxBytes = 64 * 1024
    static let maxLines = 120
    static let maxColumns = 400

    static func load(documents: URL = URL.documentsDirectory) -> [String] {
        let file = documents.appendingPathComponent(fileName)
        guard let handle = try? FileHandle(forReadingFrom: file) else { return ScreensaverState.asciiLogo }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: maxBytes), let text = String(data: data, encoding: .utf8),
              let lines = lines(from: text) else { return ScreensaverState.asciiLogo }
        return lines
    }

    /// Normalises a branding file: CRLF, tabs to four spaces, trailing whitespace trimmed, blank lines at the top and
    /// bottom dropped, clamped to a sane size. Nil when nothing visible is left.
    static func lines(from text: String) -> [String]? {
        var lines = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\t", with: "    ")
            .components(separatedBy: "\n")
            .map { line -> String in
                var s = Substring(line)
                while let last = s.last, last.isWhitespace { s.removeLast() }
                return String(s.prefix(maxColumns))
            }
        while let first = lines.first, first.isEmpty { lines.removeFirst() }
        while let last = lines.last, last.isEmpty { lines.removeLast() }
        guard !lines.isEmpty else { return nil }
        return Array(lines.prefix(maxLines))
    }
}

/// The loop: effect, hold the settled logo, dissolve, next effect. Effects come from a shuffled bag of all eight, so
/// none repeats until every one has played, and a bag never opens with the effect that closed the previous one.
struct ScreensaverTimeline {
    static let hold: Double = 3.0
    static let dissolve: Double = 0.6

    enum Phase: Equatable { case effect, hold, dissolve }

    struct Position: Equatable {
        var cycle: Int
        var effect: ScreensaverEffect
        var phase: Phase
        /// Seconds into the current phase.
        var local: Double
        /// Seed for this cycle's randomness.
        var seed: UInt64
    }

    let seed: UInt64
    private var cycle = 0
    private var cycleStart: Double = 0
    private var bagNumber = -1
    private var bag: [ScreensaverEffect] = []

    init(seed: UInt64) { self.seed = seed }

    static func cycleLength(_ effect: ScreensaverEffect) -> Double { effect.duration + hold + dissolve }

    /// The order of bag `k`. Each bag is a seeded shuffle; if it would open with the previous bag's last effect,
    /// that first slot swaps with one of the middle slots, so the last slot (what the next bag checks) never moves.
    static func bag(_ k: Int, seed: UInt64) -> [ScreensaverEffect] {
        let order = shuffled(k, seed: seed)
        guard k > 0 else { return order }
        let previousLast = shuffled(k - 1, seed: seed).last
        var result = order
        if result.first == previousLast {
            var rng = ScreensaverRNG(seed: seed ^ UInt64(truncatingIfNeeded: k) &* 0xD6E8_FEB8_6659_FD93)
            result.swapAt(0, 1 + rng.below(result.count - 2))
        }
        return result
    }

    private static func shuffled(_ k: Int, seed: UInt64) -> [ScreensaverEffect] {
        var rng = ScreensaverRNG(seed: seed &+ UInt64(truncatingIfNeeded: k) &* 0xA076_1D64_78BD_642F)
        var all = ScreensaverEffect.allCases
        for i in stride(from: all.count - 1, to: 0, by: -1) { all.swapAt(i, rng.below(i + 1)) }
        return all
    }

    static func effect(cycle: Int, seed: UInt64) -> ScreensaverEffect {
        let n = ScreensaverEffect.allCases.count
        return bag(cycle / n, seed: seed)[cycle % n]
    }

    static func cycleSeed(_ cycle: Int, seed: UInt64) -> UInt64 {
        var rng = ScreensaverRNG(seed: seed ^ (UInt64(truncatingIfNeeded: cycle) &* 0xE703_7ED1_A0B4_28DB))
        return rng.next()
    }

    private mutating func effectFor(_ cycle: Int) -> ScreensaverEffect {
        let n = ScreensaverEffect.allCases.count
        if cycle / n != bagNumber { bagNumber = cycle / n; bag = Self.bag(bagNumber, seed: seed) }
        return bag[cycle % n]
    }

    /// Where `elapsed` seconds since activation falls. Walks forward from the last call, so it is O(1) per frame.
    mutating func position(at elapsed: Double) -> Position {
        let t = elapsed.isFinite ? max(0, elapsed) : 0
        if t < cycleStart { cycle = 0; cycleStart = 0 }
        var effect = effectFor(cycle)
        while t >= cycleStart + Self.cycleLength(effect) {
            cycleStart += Self.cycleLength(effect)
            cycle += 1
            effect = effectFor(cycle)
        }
        let into = t - cycleStart
        let phase: Phase, local: Double
        if into < effect.duration { phase = .effect; local = into }
        else if into < effect.duration + Self.hold { phase = .hold; local = into - effect.duration }
        else { phase = .dissolve; local = into - effect.duration - Self.hold }
        return Position(cycle: cycle, effect: effect, phase: phase, local: local, seed: Self.cycleSeed(cycle, seed: seed))
    }
}

/// A logo laid out on a canvas of terminal cells, plus the per-cycle parameters of the current effect.
struct ScreensaverScene {
    struct Cell: Equatable {
        /// Canvas position.
        var x: Int, y: Int
        /// Position inside the logo.
        var column: Int, row: Int
        var glyph: UInt16
    }

    // Symbol pools (tte defaults where noted).
    static let blockPool = Array("█▓▒░")
    /// tte `decrypt` ciphertext classes: keyboard, block elements and box drawing.
    static let decryptPool = Array("!#$%&*+0123456789<=>?@ABCDEFGHJKLMNPQRSTUVWXYZ[]^{}~▀▄▌▐▖▗▘▙▚▛▜▝▞▟░▒▓─│┌┐└┘├┤┬┴┼═║╔╗╚╝")
    /// tte `matrix` symbols: common ASCII plus half-width katakana.
    static let matrixPool = Array("2589Z:.\"=*+-<>¦|ｱｲｳｴｵｶｷｸｹｺｻｼｽｾｿﾀﾁﾂﾃﾄﾅﾆﾇﾈﾊﾋﾌﾍﾎﾏﾐﾑﾒﾓﾔﾕﾗﾘﾜ")
    /// tte `rain` symbols.
    static let rainPool = Array("o.,*|")
    /// tte `waves` symbols (rising eighth blocks).
    static let wavePool = Array("▁▂▃▄▅▆▇█")
    static let hues: [ScreensaverInk] = [.brightRed, .brightYellow, .brightGreen, .brightCyan, .brightBlue, .brightMagenta]

    let canvasColumns: Int
    let canvasRows: Int
    let logoColumns: Int
    let logoRows: Int
    let originX: Int
    let originY: Int
    let glyphs: [Character]
    let shapes: [ScreensaverGlyphShape]
    let cells: [Cell]
    /// Canvas cell -> logo cell index, -1 where the logo is blank.
    private let occupancy: [Int32]
    private let blockStart: Int, decryptStart: Int, matrixStart: Int, rainStart: Int, waveStart: Int

    private(set) var effect: ScreensaverEffect = .beams
    private(set) var seed: UInt64 = 0
    private(set) var prepared = false

    // Per-cycle parameters, sized once.
    private var r0: [Float], r1: [Float], r2: [Float]
    private var trigger: [Float]           // per logo cell: lit / lock / land time
    private var colA: [Float], colB: [Float], colC: [Float]  // per canvas column
    private var rowA: [Float], rowB: [Float], rowC: [Float]  // per canvas row
    private var maxDiagonal: Float = 1

    var capacity: Int { cells.count * 5 + canvasColumns * canvasRows + 64 }

    init(lines: [String], canvasColumns: Int, canvasRows: Int) {
        let grid = lines.map { Array($0) }
        logoRows = max(grid.count, 1)
        logoColumns = max(grid.map(\.count).max() ?? 1, 1)
        self.canvasColumns = max(canvasColumns, logoColumns)
        self.canvasRows = max(canvasRows, logoRows)
        originX = (self.canvasColumns - logoColumns) / 2
        originY = (self.canvasRows - logoRows) / 2

        var table: [Character] = []
        blockStart = table.count; table += Self.blockPool
        decryptStart = table.count; table += Self.decryptPool
        matrixStart = table.count; table += Self.matrixPool
        rainStart = table.count; table += Self.rainPool
        waveStart = table.count; table += Self.wavePool
        var index: [Character: UInt16] = [:]
        var cells: [Cell] = []
        var occupancy = Array(repeating: Int32(-1), count: self.canvasColumns * self.canvasRows)
        for (row, line) in grid.enumerated() {
            for (column, glyph) in line.enumerated() where !glyph.isWhitespace {
                let id: UInt16
                if let known = index[glyph] { id = known } else {
                    id = UInt16(table.count); index[glyph] = id; table.append(glyph)
                }
                let x = originX + column, y = originY + row
                occupancy[y * self.canvasColumns + x] = Int32(cells.count)
                cells.append(Cell(x: x, y: y, column: column, row: row, glyph: id))
            }
        }
        self.glyphs = table
        self.shapes = table.map(ScreensaverGlyphShape.of)
        self.cells = cells
        self.occupancy = occupancy
        let n = cells.count
        r0 = Array(repeating: 0, count: n); r1 = r0; r2 = r0; trigger = r0
        colA = Array(repeating: 0, count: self.canvasColumns); colB = colA; colC = colA
        rowA = Array(repeating: 0, count: self.canvasRows); rowB = rowA; rowC = rowA
        maxDiagonal = Float(max(logoColumns + logoRows * 2, 1))
    }

    // MARK: Per-cycle setup

    /// Rolls the parameters for one play of `effect`. Overwrites the buffers in place.
    mutating func prepare(effect: ScreensaverEffect, seed: UInt64) {
        self.effect = effect
        self.seed = seed
        prepared = true
        var rng = ScreensaverRNG(seed: seed)
        for i in cells.indices { r0[i] = rng.unit(); r1[i] = rng.unit(); r2[i] = rng.unit() }
        for c in 0..<canvasColumns { colA[c] = rng.unit(); colB[c] = rng.unit(); colC[c] = rng.unit() }
        for r in 0..<canvasRows { rowA[r] = rng.unit(); rowB[r] = rng.unit(); rowC[r] = rng.unit() }
        switch effect {
        case .beams: prepareBeams()
        case .matrix: prepareMatrix()
        default: break
        }
    }

    // Beams (tte `beams`): one horizontal beam per logo row (and on about half the other rows), vertical beams on a
    // third of the columns. A beam lights the logo cells it crosses; a diagonal wipe then brings them to full colour.
    static let beamWipeStart: Float = 3.0
    static let beamWipeSpan: Float = 0.9
    static let beamRowTrail = 8
    static let beamColumnTrail = 5

    private func rowBeam(_ r: Int) -> (on: Bool, start: Float, speed: Float, forward: Bool) {
        let logoRow = r >= originY && r < originY + logoRows
        return (logoRow || rowA[r] < 0.5, rowB[r] * 1.6, 60 + rowC[r] * 50, (rowA[r] * 997).truncatingRemainder(dividingBy: 1) < 0.5)
    }

    private func columnBeam(_ c: Int) -> (on: Bool, start: Float, speed: Float, forward: Bool) {
        (colA[c] < 0.34, 0.3 + colB[c] * 1.5, 20 + colC[c] * 14, (colA[c] * 997).truncatingRemainder(dividingBy: 1) < 0.6)
    }

    private mutating func prepareBeams() {
        for i in cells.indices {
            let cell = cells[i]
            var lit = Float.infinity
            let rb = rowBeam(cell.y)
            if rb.on {
                let distance = rb.forward ? Float(cell.x + 1) : Float(canvasColumns - cell.x)
                lit = min(lit, rb.start + distance / rb.speed)
            }
            let cb = columnBeam(cell.x)
            if cb.on {
                let distance = cb.forward ? Float(cell.y + 1) : Float(canvasRows - cell.y)
                lit = min(lit, cb.start + distance / cb.speed)
            }
            trigger[i] = min(lit, wipeTime(i))
        }
    }

    private func wipeTime(_ i: Int) -> Float {
        let d = Float(cells[i].column + cells[i].row * 2) / maxDiagonal
        return Self.beamWipeStart + d * Self.beamWipeSpan
    }

    // Matrix (tte `matrix`): up to three streams per active column; a logo cell locks when a stream head reaches it.
    static let matrixSpawnCutoff: Float = 2.8
    static let matrixStreams = 3

    private func stream(_ c: Int, _ k: Int) -> (start: Float, speed: Float, length: Int) {
        let speed = 14 + colC[c] * 16
        let length = 6 + Int(ScreensaverRNG.hash(seed, c, k, 1) * 10)
        let gap = 0.2 + ScreensaverRNG.hash(seed, c, k, 2) * 0.6
        let period = (Float(canvasRows + 16)) / speed + gap
        return (colB[c] * 1.2 + Float(k) * period * 0.55, speed, length)
    }

    private mutating func prepareMatrix() {
        for i in cells.indices {
            let cell = cells[i]
            var lock = Float(3.3) + r0[i] * 0.5
            if colA[cell.x] < 0.8 {
                for k in 0..<Self.matrixStreams {
                    let s = stream(cell.x, k)
                    guard s.start < Self.matrixSpawnCutoff else { break }
                    let reach = s.start + Float(cell.y) / s.speed
                    if reach >= 0.4 { lock = min(lock, reach); break }
                }
            }
            trigger[i] = min(lock, 3.8)
        }
    }

    // MARK: Rendering

    /// Writes the frame for `t` seconds into the prepared effect. At or after the effect's duration this is exactly
    /// the settled logo.
    func render(_ t: Double, into frame: inout ScreensaverFrame) {
        frame.reset()
        let clamped = t.isFinite ? max(0, t) : 0
        guard prepared, clamped < effect.duration else { settled(into: &frame); return }
        let time = Float(clamped)
        switch effect {
        case .beams: beams(time, &frame)
        case .rain: rain(time, &frame)
        case .matrix: matrix(time, &frame)
        case .decrypt: decrypt(time, &frame)
        case .waves: waves(time, &frame)
        case .slide: slide(time, &frame)
        case .vortex: vortex(time, &frame)
        case .print: printing(time, &frame)
        }
    }

    /// The crisp logo: every cell in its place, accent, full intensity.
    func settled(into frame: inout ScreensaverFrame) {
        frame.reset()
        for cell in cells {
            frame.append(ScreensaverSprite(x: Float(cell.x), y: Float(cell.y), glyph: cell.glyph, ink: .accent, level: ScreensaverSprite.levels))
        }
    }

    /// The quick clear between effects: each cell fades through ▓ ▒ ░ at its own moment, all gone by the end.
    func dissolve(_ t: Double, into frame: inout ScreensaverFrame) {
        frame.reset()
        let time = Float(t.isFinite ? max(0, t) : 0)
        let span = Float(ScreensaverTimeline.dissolve)
        for i in cells.indices {
            let cell = cells[i]
            let start = ScreensaverRNG.hash(seed, i, 7) * span * 0.6
            let u = (time - start) / (span * 0.33)
            if u < 0 {
                emit(&frame, Float(cell.x), Float(cell.y), cell.glyph, .accent, 1)
            } else if u < 1 {
                let shade = blockStart + 1 + min(2, Int(u * 3))   // ▓ ▒ ░
                emit(&frame, Float(cell.x), Float(cell.y), UInt16(shade), .accent, 1 - 0.5 * u)
            }
        }
    }

    @inline(__always) private func emit(_ frame: inout ScreensaverFrame, _ x: Float, _ y: Float, _ glyph: UInt16, _ ink: ScreensaverInk, _ intensity: Float) {
        guard x.isFinite, y.isFinite, x > -1, y > -1, x < Float(canvasColumns), y < Float(canvasRows) else { return }
        let level = Int((min(max(intensity, 0), 1) * Float(ScreensaverSprite.levels)).rounded())
        guard level > 0 else { return }
        frame.append(ScreensaverSprite(x: x, y: y, glyph: glyph, ink: ink, level: UInt8(level)))
    }

    @inline(__always) private func occupant(_ x: Int, _ y: Int) -> Int {
        guard x >= 0, y >= 0, x < canvasColumns, y < canvasRows else { return -1 }
        return Int(occupancy[y * canvasColumns + x])
    }

    @inline(__always) private static func clamp01(_ v: Float) -> Float { min(max(v, 0), 1) }
    @inline(__always) private static func easeOutCubic(_ p: Float) -> Float { let q = 1 - clamp01(p); return 1 - q * q * q }
    @inline(__always) private static func easeInQuad(_ p: Float) -> Float { let q = clamp01(p); return q * q }
    @inline(__always) private static func easeInOutCubic(_ p: Float) -> Float {
        let q = clamp01(p)
        return q < 0.5 ? 4 * q * q * q : 1 - pow(-2 * q + 2, 3) / 2
    }

    /// A logo cell after its trigger moment: a white flash, then the accent rising from `from` to full.
    @inline(__always) private func arrive(_ frame: inout ScreensaverFrame, _ cell: Cell, since u: Float, flash: Float = 0.12, from: Float = 0.55, over: Float = 0.35) {
        if u < flash {
            emit(&frame, Float(cell.x), Float(cell.y), cell.glyph, .foreground, 1)
        } else {
            emit(&frame, Float(cell.x), Float(cell.y), cell.glyph, .accent, from + (1 - from) * Self.clamp01((u - flash) / over))
        }
    }

    // MARK: Effects

    private func beams(_ t: Float, _ frame: inout ScreensaverFrame) {
        let full = UInt16(blockStart)
        let step = Int(t * 30)
        for r in 0..<canvasRows {
            let b = rowBeam(r)
            guard b.on, t >= b.start else { continue }
            let head = Int((t - b.start) * b.speed)
            guard head - Self.beamRowTrail < canvasColumns else { continue }
            for k in 0..<Self.beamRowTrail {
                let along = head - k
                guard along >= 0, along < canvasColumns else { continue }
                let x = b.forward ? along : canvasColumns - 1 - along
                let o = occupant(x, r)
                if o >= 0, t >= trigger[o] { continue }
                let noise = ScreensaverRNG.hash(seed, r * 4099 + x, step)
                let fade = 1 - Float(k) / Float(Self.beamRowTrail)
                emit(&frame, Float(x), Float(r), full, k < 2 ? .foreground : .muted, k == 0 ? 1 : fade * (0.35 + 0.65 * noise))
            }
        }
        for c in 0..<canvasColumns {
            let b = columnBeam(c)
            guard b.on, t >= b.start else { continue }
            let head = Int((t - b.start) * b.speed)
            guard head - Self.beamColumnTrail < canvasRows else { continue }
            for k in 0..<Self.beamColumnTrail {
                let along = head - k
                guard along >= 0, along < canvasRows else { continue }
                let y = b.forward ? along : canvasRows - 1 - along
                let o = occupant(c, y)
                if o >= 0, t >= trigger[o] { continue }
                let noise = ScreensaverRNG.hash(seed, c * 4099 + y, step, 3)
                let fade = 1 - Float(k) / Float(Self.beamColumnTrail)
                emit(&frame, Float(c), Float(y), full, k < 2 ? .foreground : .muted, k == 0 ? 1 : fade * (0.35 + 0.65 * noise))
            }
        }
        for i in cells.indices {
            let cell = cells[i]
            let lit = trigger[i]
            guard t >= lit else { continue }
            let wipe = wipeTime(i)
            if t >= wipe {
                arrive(&frame, cell, since: t - wipe, flash: 0.08, from: 0.4, over: 0.25)
            } else {
                // Lit by a beam: a glow that decays to a dim accent until the wipe.
                let u = t - lit
                if u < 0.1 { emit(&frame, Float(cell.x), Float(cell.y), cell.glyph, .foreground, 1) }
                else { emit(&frame, Float(cell.x), Float(cell.y), cell.glyph, .accent, 0.9 - 0.5 * Self.easeOutCubic((u - 0.1) / 0.5)) }
            }
        }
    }

    private func rain(_ t: Float, _ frame: inout ScreensaverFrame) {
        // Ambient drops over the whole canvas, finishing before the logo settles.
        for c in 0..<canvasColumns where colA[c] < 0.45 {
            let start = colB[c] * 1.6, speed = 22 + colC[c] * 18
            let head = (t - start) * speed
            guard head >= 0, head - 3 < Float(canvasRows) else { continue }
            let glyph = UInt16(rainStart + Int(colC[c] * 4.99))
            for k in 0..<3 {
                let y = (head - Float(k)).rounded(.down)
                if occupant(c, Int(y)) >= 0 { continue }
                emit(&frame, Float(c), y, k == 0 ? glyph : UInt16(rainStart + 4), k == 0 ? .brightBlue : .blue, k == 0 ? 0.75 : 0.45 - 0.12 * Float(k))
            }
        }
        for i in cells.indices {
            let cell = cells[i]
            let start = r0[i] * 2.0
            let fall = 0.7 + r1[i] * 0.8
            guard t >= start else { continue }
            let land = start + fall
            if t >= land {
                arrive(&frame, cell, since: t - land, flash: 0.1, from: 0.6, over: 0.4)
                continue
            }
            let top = -1 - r2[i] * 4
            let y = (top + (Float(cell.y) - top) * Self.easeInQuad((t - start) / fall)).rounded(.down)
            let glyph = UInt16(rainStart + Int(r2[i] * 3.99))
            let ink: ScreensaverInk = r1[i] < 0.33 ? .brightCyan : (r1[i] < 0.66 ? .brightBlue : .blue)
            emit(&frame, Float(cell.x), y, glyph, ink, 1)
            for k in 1...3 {
                let ty = y - Float(k)
                guard ty > top else { break }
                let o = occupant(cell.x, Int(ty))
                if o >= 0, t >= r0[o] * 2.0 + 0.7 + r1[o] * 0.8 { continue }
                emit(&frame, Float(cell.x), ty, UInt16(rainStart + 4), .blue, 0.6 - 0.15 * Float(k))
            }
        }
    }

    private func matrix(_ t: Float, _ frame: inout ScreensaverFrame) {
        let fade = 1 - Self.clamp01((t - 3.6) / 0.7)
        if fade > 0 {
            for c in 0..<canvasColumns where colA[c] < 0.8 {
                for k in 0..<Self.matrixStreams {
                    let s = stream(c, k)
                    guard s.start < Self.matrixSpawnCutoff else { break }
                    guard t >= s.start else { continue }
                    let head = Int((t - s.start) * s.speed)
                    guard head - s.length < canvasRows else { continue }
                    for d in 0..<s.length {
                        let y = head - d
                        guard y >= 0, y < canvasRows else { continue }
                        let o = occupant(c, y)
                        if o >= 0, t >= trigger[o] { continue }
                        // tte symbol swap: each cell re-rolls its glyph a few times a second, out of phase.
                        let swap = Int(t * 8 + ScreensaverRNG.hash(seed, c, y, 5) * 8)
                        let glyph = UInt16(matrixStart + Int(ScreensaverRNG.hash(seed, c * 131 + y, swap) * Float(Self.matrixPool.count - 1)))
                        if d == 0 {
                            emit(&frame, Float(c), Float(y), glyph, .foreground, fade)
                        } else {
                            let along = Float(d) / Float(s.length)
                            emit(&frame, Float(c), Float(y), glyph, d < 3 ? .brightGreen : .green, fade * (1 - 0.75 * along))
                        }
                    }
                }
            }
        }
        for i in cells.indices where t >= trigger[i] {
            arrive(&frame, cells[i], since: t - trigger[i], flash: 0.12, from: 0.85, over: 0.2)
        }
    }

    private func decrypt(_ t: Float, _ frame: inout ScreensaverFrame) {
        let total = Float(max(logoRows * logoColumns, 1))
        let swap = Int(t * 18)
        for i in cells.indices {
            let cell = cells[i]
            let typed = Float(cell.row * logoColumns + cell.column) / total * 0.7
            guard t >= typed else { continue }
            let reveal = 1.2 + r0[i] * 2.3
            if t >= reveal {
                arrive(&frame, cell, since: t - reveal, flash: 0.15, from: 1, over: 0.01)
                continue
            }
            let roll = ScreensaverRNG.hash(seed, i, swap)
            let glyph = UInt16(decryptStart + Int(roll * Float(Self.decryptPool.count - 1)))
            let tone = ScreensaverRNG.hash(seed, i, swap, 9)
            emit(&frame, Float(cell.x), Float(cell.y), glyph, tone < 0.8 ? .muted : .foreground, tone < 0.8 ? 0.45 + 0.45 * tone : 0.5)
        }
    }

    private func waves(_ t: Float, _ frame: inout ScreensaverFrame) {
        for i in cells.indices {
            let cell = cells[i]
            let d = Float(cell.column + cell.row * 2)
            let front = d / maxDiagonal * 1.0
            guard t >= front else { continue }
            let settle = 2.4 + d / maxDiagonal * 0.9
            let band = Int((d / 6 - t * 3).rounded(.down))
            let hue = Self.hues[((band % 6) + 6) % 6]
            if t >= settle {
                let u = t - settle
                if u < 0.15 { emit(&frame, Float(cell.x), Float(cell.y), cell.glyph, hue, 1) }
                else { emit(&frame, Float(cell.x), Float(cell.y), cell.glyph, .accent, 0.75 + 0.25 * Self.clamp01((u - 0.15) / 0.2)) }
                continue
            }
            let v = sin(2 * Float.pi * (d / 14 - t * 0.9))
            let height = (v + 1) / 2
            let glyph = UInt16(waveStart + min(7, Int(height * 8)))
            emit(&frame, Float(cell.x), Float(cell.y), glyph, hue, 0.55 + 0.45 * height)
        }
    }

    private func slide(_ t: Float, _ frame: inout ScreensaverFrame) {
        let travel: Float = 1.6
        let distance = Float(canvasColumns)
        for i in cells.indices {
            let cell = cells[i]
            let fromLeft = cell.row % 2 == 0
            let lead = fromLeft ? logoColumns - 1 - cell.column : cell.column
            let start = Float(cell.row) * 0.12 + Float(lead) * 0.004
            let p = Self.clamp01((t - start) / travel)
            guard p > 0 else { continue }
            if p >= 1 {
                emit(&frame, Float(cell.x), Float(cell.y), cell.glyph, .accent, 1)
                continue
            }
            let offset = (1 - Self.easeOutCubic(p)) * distance
            let x = Float(cell.x) + (fromLeft ? -offset : offset)
            emit(&frame, x, Float(cell.y), cell.glyph, p < 0.6 ? .foreground : .accent, p < 0.6 ? 0.55 + 0.45 * p : 0.6 + p * 0.4)
        }
    }

    private func vortex(_ t: Float, _ frame: inout ScreensaverFrame) {
        // Screen space: a cell is twice as tall as it is wide, so rows count double for the spiral to be round.
        let cx = Float(originX) + Float(logoColumns) / 2, cy = (Float(originY) + Float(logoRows) / 2) * 2
        let travel: Float = 2.6
        for i in cells.indices {
            let cell = cells[i]
            let start = r2[i] * 0.6
            let p = (t - start) / travel
            if p >= 1 {
                arrive(&frame, cell, since: t - start - travel, flash: 0.1, from: 0.7, over: 0.3)
                continue
            }
            let sx = r0[i] * Float(canvasColumns) - cx, sy = r1[i] * Float(canvasRows) * 2 - cy
            let fx = Float(cell.x) - cx, fy = Float(cell.y) * 2 - cy
            let r0v = (sx * sx + sy * sy).squareRoot(), r1v = (fx * fx + fy * fy).squareRoot()
            let a0 = atan2(sy, sx), a1 = atan2(fy, fx)
            var delta = (a1 - a0).truncatingRemainder(dividingBy: 2 * .pi)
            if delta <= 0 { delta += 2 * .pi }
            delta += 2 * .pi   // one extra full turn
            let e = Self.easeInOutCubic(max(p, 0))
            let radius = r0v + (r1v - r0v) * e, angle = a0 + delta * e
            let x = cx + radius * cos(angle), y = (cy + radius * sin(angle)) / 2
            emit(&frame, x, y, cell.glyph, .foreground, 0.3 + 0.5 * e)
        }
    }

    private func printing(_ t: Float, _ frame: inout ScreensaverFrame) {
        let rowTime = min(Float(0.4), 3.0 / Float(logoRows))
        let span = Float(logoColumns + 1)
        for i in cells.indices {
            let cell = cells[i]
            let typed = (Float(cell.row) + Float(cell.column) / span) * rowTime
            guard t >= typed else { continue }
            let age = t - typed
            if age < 0.2 { emit(&frame, Float(cell.x), Float(cell.y), cell.glyph, .foreground, 1 - age) }
            else { emit(&frame, Float(cell.x), Float(cell.y), cell.glyph, .accent, 0.6 + 0.4 * Self.clamp01((age - 0.2) / 0.5)) }
        }
        // The print head: a bright block cursor running along the current row.
        let row = Int(t / rowTime)
        if row < logoRows {
            let column = Int((t - Float(row) * rowTime) / rowTime * span)
            if column < logoColumns {
                emit(&frame, Float(originX + column), Float(originY + row), UInt16(blockStart), .foreground, 1)
            }
        }
    }
}

/// Glue for the view: a timeline plus a scene plus a frame buffer. `frame(at:)` is the whole per-frame call.
struct ScreensaverPlayer {
    private(set) var timeline: ScreensaverTimeline
    private(set) var scene: ScreensaverScene
    private(set) var frame: ScreensaverFrame
    private(set) var position: ScreensaverTimeline.Position?

    init(lines: [String], canvasColumns: Int, canvasRows: Int, seed: UInt64) {
        timeline = ScreensaverTimeline(seed: seed)
        scene = ScreensaverScene(lines: lines, canvasColumns: canvasColumns, canvasRows: canvasRows)
        frame = ScreensaverFrame(capacity: scene.capacity)
    }

    /// Advances to `elapsed` seconds since activation and fills `frame`.
    @discardableResult
    mutating func advance(to elapsed: Double) -> ScreensaverTimeline.Position {
        let now = timeline.position(at: elapsed)
        if !scene.prepared || scene.effect != now.effect || scene.seed != now.seed {
            scene.prepare(effect: now.effect, seed: now.seed)
        }
        switch now.phase {
        case .effect: scene.render(now.local, into: &frame)
        case .hold: scene.settled(into: &frame)
        case .dissolve: scene.dissolve(now.local, into: &frame)
        }
        position = now
        return now
    }

    /// A single frozen frame of one effect (static fallback, previews, DEBUG captures).
    mutating func still(effect: ScreensaverEffect, at t: Double, seed: UInt64) {
        scene.prepare(effect: effect, seed: seed)
        scene.render(t, into: &frame)
    }

    mutating func settled() {
        scene.settled(into: &frame)
    }
}
