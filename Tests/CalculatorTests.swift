import XCTest

final class CalculatorTests: XCTestCase {
    private func v(_ s: String, file: StaticString = #filePath, line: UInt = #line) -> Double? {
        guard case .success(let x) = CalcEvaluator.evaluate(s) else { XCTFail("\(s) failed", file: file, line: line); return nil }
        return x
    }
    private func fails(_ s: String) -> CalcEvaluator.Failure? {
        if case .failure(let f) = CalcEvaluator.evaluate(s) { return f }
        return nil
    }

    func testPrecedenceParenthesesAndDecimals() {
        XCTAssertEqual(v("1+2*3"), 7)
        XCTAssertEqual(v("(1+2)*3"), 9)
        XCTAssertEqual(v("10-4-3"), 3, "left-associative")
        XCTAssertEqual(v("100/10/5"), 2)
        XCTAssertEqual(v("1.5*4"), 6)
        XCTAssertEqual(v(".5+.25"), 0.75)
        XCTAssertEqual(v(" 2 * ( 3 + 4 ) "), 14)
        XCTAssertEqual(v("((2))"), 2)
    }

    func testUnaryMinusAndPowers() {
        XCTAssertEqual(v("-3+5"), 2)
        XCTAssertEqual(v("--3"), 3)
        XCTAssertEqual(v("2*-3"), -6)
        XCTAssertEqual(v("-(2+3)"), -5)
        XCTAssertEqual(v("-2^2"), -4, "power binds tighter than the sign")
        XCTAssertEqual(v("2^-1"), 0.5)
        XCTAssertEqual(v("2^3^2"), 512, "right-associative")
        XCTAssertEqual(fails("(-8)^0.5"), .domain("No real power"))
    }

    func testPercentAndRemainder() {
        XCTAssertEqual(v("50%"), 0.5)
        XCTAssertEqual(v("200*10%"), 20)
        XCTAssertEqual(v("10%3"), 1, "with an operand after it, % is the remainder")
        XCTAssertEqual(v("10%-3") ?? .nan, -2.9, accuracy: 1e-12)
        XCTAssertEqual(fails("5%0"), .divisionByZero)
    }

    func testFunctionsAndConstants() throws {
        XCTAssertEqual(v("sqrt(16)"), 4)
        XCTAssertEqual(v("sqrt 9"), 3)
        XCTAssertEqual(v("sin(0)"), 0)
        XCTAssertEqual(try XCTUnwrap(v("cos(pi)")), -1, accuracy: 1e-12)
        XCTAssertEqual(try XCTUnwrap(v("tan(pi/4)")), 1, accuracy: 1e-12)
        XCTAssertEqual(try XCTUnwrap(v("log(1000)")), 3, accuracy: 1e-12)
        XCTAssertEqual(try XCTUnwrap(v("ln(e)")), 1, accuracy: 1e-12)
        XCTAssertEqual(v("pi"), Double.pi)
        XCTAssertEqual(v("π"), Double.pi)
        XCTAssertEqual(try XCTUnwrap(v("2pi")), 2 * Double.pi, accuracy: 1e-12, "juxtaposition multiplies")
        XCTAssertEqual(v("3(4)"), 12)
        XCTAssertEqual(v("SQRT(4)"), 2, "names are case-insensitive")
        XCTAssertEqual(v("6÷2×3−1"), 8, "the keypad's symbols")
    }

    func testErrors() {
        XCTAssertEqual(fails("1/0"), .divisionByZero)
        XCTAssertEqual(fails("1/(2-2)"), .divisionByZero)
        XCTAssertEqual(fails(""), .empty)
        XCTAssertEqual(fails("   "), .empty)
        XCTAssertNotNil(fails("1+"))
        XCTAssertNotNil(fails("*2"))
        XCTAssertNotNil(fails(")"))
        XCTAssertNotNil(fails("1..2"))
        XCTAssertNotNil(fails("foo(2)"))
        XCTAssertNotNil(fails("2 $ 3"))
        XCTAssertEqual(fails("sqrt(-1)"), .domain("No real square root"))
        XCTAssertEqual(fails("log(0)"), .domain("log needs a positive number"))
        XCTAssertEqual(fails("ln(-1)"), .domain("ln needs a positive number"))
        XCTAssertEqual(fails("tan(pi/2)"), .domain("tan is undefined there"))
        XCTAssertEqual(fails("10^400"), .overflow)
        XCTAssertNotNil(fails(String(repeating: "(", count: 300) + "1"), "deep nesting is refused, not a crash")
        XCTAssertNotNil(fails(String(repeating: "-", count: 100_000) + "1"), "a pasted run of signs is refused, not a stack overflow")
        XCTAssertEqual(v("--1"), 1)
        XCTAssertEqual(fails("1e308*10"), .overflow)
        XCTAssertEqual(fails("1e308*10-1e308*10"), .overflow, "inf - inf is NaN, shown as too large, never NaN")
        XCTAssertEqual(fails("0^-1"), .overflow)
        XCTAssertEqual(v("(1+2"), 3, "an unclosed parenthesis at the end previews while typing")
    }

    func testFormatting() {
        XCTAssertEqual(CalcFormat.string(42), "42")
        XCTAssertEqual(CalcFormat.string(-0.0), "0")
        XCTAssertEqual(CalcFormat.string(0.1 + 0.2), "0.3")
        XCTAssertEqual(CalcFormat.string(1.0 / 3), "0.333333333333")
        XCTAssertEqual(CalcFormat.string(2.5), "2.5")
        XCTAssertEqual(CalcFormat.string(1e21), "1e+21")
        XCTAssertEqual(CalcFormat.string(1.5e-12), "1.5e-12")
        // What the formatter writes reads back in.
        if case .success(let back) = CalcEvaluator.evaluate(CalcFormat.string(1.5e21)) { XCTAssertEqual(back, 1.5e21) } else { XCTFail() }
        if case .success(let back) = CalcEvaluator.evaluate(CalcFormat.string(-2.5e-12) + "*2") { XCTAssertEqual(back, -5e-12, accuracy: 1e-24) } else { XCTFail() }
    }

    func testStateTypingPreviewAndHistory() {
        var s = CalculatorState()
        for ch in "12+3" { s.apply(CalculatorState.key(characters: String(ch))!) }
        XCTAssertEqual(s.expression, "12+3")
        XCTAssertEqual(s.preview, "15")
        s.apply(.equals)
        XCTAssertEqual(s.expression, "15")
        XCTAssertNil(s.preview, "a shown result has no preview")
        XCTAssertEqual(s.history.map(\.expression), ["12+3"])
        XCTAssertEqual(s.history.map(\.result), ["15"])
        // An operator continues from the result; a digit starts fresh.
        s.apply(.insert("*")); s.apply(.insert("2"))
        XCTAssertEqual(s.expression, "15*2")
        s.apply(.equals)
        s.apply(.insert("7"))
        XCTAssertEqual(s.expression, "7")
        // Tapping the tape reuses a result.
        s.apply(.insert("+"))
        s.recall(s.history[0])
        XCTAssertEqual(s.expression, "7+15")
        XCTAssertEqual(s.preview, "22")
        XCTAssertEqual(s.apply(.copy), "22", "⌘C copies the live result")
    }

    func testStateErrorsBackspaceAndClear() {
        var s = CalculatorState()
        s.apply(.insert("1/0"))
        XCTAssertNil(s.preview)
        s.apply(.equals)
        XCTAssertEqual(s.error, "Division by zero")
        XCTAssertEqual(s.expression, "1/0", "a failed = keeps the expression to fix")
        XCTAssertTrue(s.history.isEmpty)
        s.apply(.backspace)
        XCTAssertNil(s.error)
        XCTAssertEqual(s.expression, "1/")
        s.apply(.insert("sqrt("))
        s.apply(.backspace)
        XCTAssertEqual(s.expression, "1/", "Backspace takes a function name whole")
        s.apply(.insert("4")); s.apply(.equals)
        XCTAssertEqual(s.history.count, 1)
        s.apply(.clear)
        XCTAssertEqual(s.expression, "")
        XCTAssertEqual(s.history.count, 1, "the first clear keeps the tape")
        s.apply(.clear)
        XCTAssertTrue(s.history.isEmpty, "a second clear empties it")
        s.apply(.equals)
        XCTAssertNil(s.error, "= on nothing does nothing")
    }

    func testHistoryLimit() {
        var s = CalculatorState()
        for i in 0..<(CalculatorState.historyLimit + 5) { s.apply(.insert("\(i)+0")); s.apply(.equals) }
        XCTAssertEqual(s.history.count, CalculatorState.historyLimit)
        XCTAssertEqual(s.history.first?.result, "5")
    }

    func testKeyMapping() {
        XCTAssertEqual(CalculatorState.key(characters: "7"), .insert("7"))
        XCTAssertEqual(CalculatorState.key(characters: "+"), .insert("+"))
        XCTAssertEqual(CalculatorState.key(characters: "("), .insert("("))
        XCTAssertEqual(CalculatorState.key(characters: "x"), .insert("*"))
        XCTAssertEqual(CalculatorState.key(characters: "="), .equals)
        XCTAssertEqual(CalculatorState.key(characters: "", return: true), .equals)
        XCTAssertEqual(CalculatorState.key(characters: "", backspace: true), .backspace)
        XCTAssertEqual(CalculatorState.key(characters: "", escape: true), .clear)
        XCTAssertEqual(CalculatorState.key(characters: "c"), .clear)
        XCTAssertEqual(CalculatorState.key(characters: "c", command: true), .copy)
        XCTAssertNil(CalculatorState.key(characters: "v", command: true))
        XCTAssertNil(CalculatorState.key(characters: "z"))
    }

    func testCompactFloatFrame() {
        let area = CGRect(x: 0, y: 0, width: 1200, height: 800)
        let first = CalculatorLayout.frame(in: area, avoiding: [])
        XCTAssertEqual(first.size, CalculatorLayout.size)
        XCTAssertEqual(first.midX, area.midX, accuracy: 1)
        let second = CalculatorLayout.frame(in: area, avoiding: [first])
        XCTAssertNotEqual(second.origin, first.origin, "a second calculator steps past the first")
        XCTAssertTrue(area.contains(second))
        let small = CalculatorLayout.frame(in: CGRect(x: 0, y: 0, width: 300, height: 400), avoiding: [])
        XCTAssertLessThanOrEqual(small.width, 300)
    }
}

final class PrivateBrowsingTests: XCTestCase {
    func testPrivateTileUsesAThrowawayStoreAndRecordsNothing() {
        let tile = PrivateBrowsing.tile()
        XCTAssertEqual(tile.kind, .web)
        XCTAssertTrue(tile.isIncognito)
        XCTAssertFalse(tile.isPrivate, "incognito is not the agent-hidden flag")
        XCTAssertEqual(WebDataStorePolicy.store(for: tile), .ephemeral)
        XCTAssertFalse(PrivateBrowsing.recordsAddress(tile))
        XCTAssertTrue(PrivateBrowsing.showsBadge(tile))
        let normal = Tile(kind: .web)
        XCTAssertEqual(WebDataStorePolicy.store(for: normal), .shared)
        XCTAssertTrue(PrivateBrowsing.recordsAddress(normal))
        XCTAssertFalse(PrivateBrowsing.showsBadge(normal))
        var hidden = Tile(kind: .web); hidden.private = true
        XCTAssertEqual(WebDataStorePolicy.store(for: hidden), .shared, "an agent-hidden tile stays on the shared store")
    }

    func testIncognitoFlagRoundTripsAndOldDesksDecode() throws {
        let data = try JSONEncoder().encode(PrivateBrowsing.tile(address: "https://example.com"))
        let back = try JSONDecoder().decode(Tile.self, from: data)
        XCTAssertTrue(back.isIncognito)
        let old = try JSONDecoder().decode(Tile.self, from: Data(#"{"id":"\#(UUID().uuidString)","kind":"web"}"#.utf8))
        XCTAssertFalse(old.isIncognito)
    }

    func testCatalogAndMenu() {
        XCTAssertEqual(KeybindingsCatalog.category(for: "browser-private"), .launchersApps)
        XCTAssertEqual(KeybindingsCatalog.category(for: "calculator"), .launchersApps)
        XCTAssertEqual(TileKind(rawValue: "calculator"), .calculator)
    }
}
