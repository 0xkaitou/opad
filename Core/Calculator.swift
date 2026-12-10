import Foundation

/// The Calculator tile's arithmetic: a small recursive-descent parser over Doubles, no `NSExpression` and no `eval`.
///
/// Grammar (loosest first):
///   sum     := product (('+' | '-') product)*
///   product := unary (('*' | '/' | '%') unary | implicit-unary)*      "2pi", "3(4)" multiply
///   unary   := ('-' | '+') unary | power
///   power   := postfix ('^' unary)?                                  right-assoc; -2^2 = -4
///   postfix := primary ('%')*                                         "50%" = 0.5 when no operand follows
///   primary := number | '(' sum ')' | constant | function primary
/// Functions: sqrt sin cos tan log (base 10) ln; trig is in radians. Constants: pi (π), e.
enum CalcEvaluator {
    enum Failure: Error, Equatable, Sendable {
        case empty
        case syntax(String)
        case divisionByZero
        case domain(String)
        case overflow

        var message: String {
            switch self {
            case .empty: return ""
            case .syntax(let what): return what
            case .divisionByZero: return "Division by zero"
            case .domain(let what): return what
            case .overflow: return "Result too large"
            }
        }
    }

    static let functions = ["sqrt", "sin", "cos", "tan", "log", "ln"]

    static func evaluate(_ text: String) -> Result<Double, Failure> {
        do { return .success(try value(text)) } catch let failure as Failure { return .failure(failure) } catch { return .failure(.syntax("Invalid")) }
    }

    static func value(_ text: String) throws -> Double {
        var parser = Parser(tokens: try tokenize(text))
        guard !parser.tokens.isEmpty else { throw Failure.empty }
        let result = try parser.sum()
        guard parser.index == parser.tokens.count else { throw Failure.syntax("Unexpected \(parser.tokens[parser.index].text)") }
        guard result.isFinite else { throw Failure.overflow }
        return result == 0 ? 0 : result     // never "-0"
    }

    // MARK: Tokens

    enum Token: Equatable, Sendable {
        case number(Double), op(Character), open, close, name(String)
        var text: String {
            switch self {
            case .number(let n): return CalcFormat.string(n)
            case .op(let c): return String(c)
            case .open: return "("
            case .close: return ")"
            case .name(let s): return s
            }
        }
        /// Whether this token can begin an operand (so a preceding '%' is modulo, and juxtaposition multiplies).
        var startsOperand: Bool {
            switch self { case .number, .open, .name: return true; default: return false }
        }
    }

    static func tokenize(_ text: String) throws -> [Token] {
        var out: [Token] = []
        let chars = Array(text)
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if c.isWhitespace { i += 1; continue }
            if c.isNumber || c == "." {
                var j = i, dot = false, digits = 0
                while j < chars.count, chars[j].isNumber || chars[j] == "." {
                    if chars[j] == "." { if dot { throw Failure.syntax("Two decimal points") }; dot = true } else { digits += 1 }
                    j += 1
                }
                // Scientific notation the formatter itself writes back: 1.5e+21.
                if j < chars.count, chars[j] == "e" || chars[j] == "E", j + 1 < chars.count,
                   chars[j + 1].isNumber || ((chars[j + 1] == "+" || chars[j + 1] == "-") && j + 2 < chars.count && chars[j + 2].isNumber) {
                    var k = j + 1
                    if chars[k] == "+" || chars[k] == "-" { k += 1 }
                    while k < chars.count, chars[k].isNumber { k += 1 }
                    j = k
                }
                guard digits > 0, let n = Double(String(chars[i..<j])) else { throw Failure.syntax("Invalid number") }
                out.append(.number(n)); i = j; continue
            }
            if c.isLetter || c == "π" {
                if c == "π" { out.append(.name("pi")); i += 1; continue }
                var j = i
                while j < chars.count, chars[j].isLetter { j += 1 }
                let word = String(chars[i..<j]).lowercased()
                guard word == "pi" || word == "e" || functions.contains(word) else { throw Failure.syntax("Unknown \(word)") }
                out.append(.name(word)); i = j; continue
            }
            switch c {
            case "+", "-", "*", "/", "^", "%": out.append(.op(c))
            case "×", "·": out.append(.op("*"))
            case "÷": out.append(.op("/"))
            case "−", "–": out.append(.op("-"))
            case "(", "[": out.append(.open)
            case ")", "]": out.append(.close)
            default: throw Failure.syntax("Unexpected \(c)")
            }
            i += 1
        }
        return out
    }

    // MARK: Parser

    struct Parser {
        let tokens: [Token]
        var index = 0
        var depth = 0

        var peek: Token? { index < tokens.count ? tokens[index] : nil }
        mutating func next() -> Token? { defer { index += 1 }; return peek }

        mutating func sum() throws -> Double {
            var left = try product()
            while case .op(let c)? = peek, c == "+" || c == "-" {
                index += 1
                let right = try product()
                left = c == "+" ? left + right : left - right
            }
            return left
        }

        mutating func product() throws -> Double {
            var left = try unary()
            while let token = peek {
                if case .op(let c) = token, c == "*" || c == "/" || c == "%" {
                    index += 1
                    let right = try unary()
                    switch c {
                    case "*": left *= right
                    case "/":
                        guard right != 0 else { throw Failure.divisionByZero }
                        left /= right
                    default:
                        guard right != 0 else { throw Failure.divisionByZero }
                        left = left.truncatingRemainder(dividingBy: right)
                    }
                } else if token.startsOperand {
                    left *= try unary()                         // 2pi, 3(4), (1+1)(2)
                } else { break }
            }
            return left
        }

        mutating func unary() throws -> Double {
            if case .op(let c)? = peek, c == "-" || c == "+" {
                index += 1
                // A pasted run of thousands of signs would otherwise recurse until the stack runs out.
                depth += 1
                guard depth < 200 else { throw Failure.syntax("Too deep") }
                defer { depth -= 1 }
                let v = try unary()
                return c == "-" ? -v : v
            }
            return try power()
        }

        mutating func power() throws -> Double {
            let base = try postfix()
            if case .op("^")? = peek {
                index += 1
                let exponent = try unary()
                let v = Foundation.pow(base, exponent)
                if v.isNaN { throw Failure.domain("No real power") }
                return v
            }
            return base
        }

        mutating func postfix() throws -> Double {
            var v = try primary()
            // '%' is a percent only when no operand follows it ("50%", "200*10%"); "10 % 3" is the remainder.
            while case .op("%")? = peek, !(index + 1 < tokens.count && tokens[index + 1].startsOperand) {
                index += 1
                v /= 100
            }
            return v
        }

        mutating func primary() throws -> Double {
            guard let token = next() else { throw Failure.syntax("Incomplete") }
            switch token {
            case .number(let n): return n
            case .open:
                depth += 1
                guard depth < 200 else { throw Failure.syntax("Too deep") }
                let v = try sum()
                depth -= 1
                // A missing close at the very end is forgiven while typing: "(1+2" previews 3.
                if case .close? = peek { index += 1 } else if peek != nil { throw Failure.syntax("Missing )") }
                return v
            case .name("pi"): return Double.pi
            case .name("e"): return M_E
            case .name(let f):
                depth += 1
                guard depth < 200 else { throw Failure.syntax("Too deep") }
                defer { depth -= 1 }
                let x = try unary()
                switch f {
                case "sqrt":
                    guard x >= 0 else { throw Failure.domain("No real square root") }
                    return x.squareRoot()
                case "sin": return Foundation.sin(x)
                case "cos": return Foundation.cos(x)
                case "tan":
                    guard Swift.abs(Foundation.cos(x)) > 1e-15 else { throw Failure.domain("tan is undefined there") }
                    return Foundation.tan(x)
                case "log":
                    guard x > 0 else { throw Failure.domain("log needs a positive number") }
                    return Foundation.log10(x)
                case "ln":
                    guard x > 0 else { throw Failure.domain("ln needs a positive number") }
                    return Foundation.log(x)
                default: throw Failure.syntax("Unknown \(f)")
                }
            case .close: throw Failure.syntax("Unexpected )")
            case .op(let c): throw Failure.syntax("Unexpected \(c)")
            }
        }
    }
}

/// How the calculator writes a number: whole numbers plainly, others to 12 significant digits with trailing zeros
/// trimmed, and very large or very small magnitudes in scientific notation.
enum CalcFormat {
    /// An expression as the calculator shows it: × ÷ π for * / pi (the display and the history tape alike).
    static func pretty(_ s: String) -> String {
        s.replacingOccurrences(of: "*", with: "×").replacingOccurrences(of: "/", with: "÷").replacingOccurrences(of: "pi", with: "π")
    }

    static func string(_ v: Double) -> String {
        guard v.isFinite else { return v.isNaN ? "NaN" : (v > 0 ? "∞" : "-∞") }
        if v == 0 { return "0" }
        let magnitude = Swift.abs(v)
        if magnitude >= 1e15 || magnitude < 1e-9 {
            var s = String(format: "%.10g", v)
            if s.contains("e") {
                // 1.5e+21 stays; trim zeros in the mantissa: 1.500000000e+21 -> 1.5e+21.
                let parts = s.split(separator: "e", maxSplits: 1)
                var mantissa = String(parts[0])
                if mantissa.contains(".") { while mantissa.hasSuffix("0") { mantissa.removeLast() }; if mantissa.hasSuffix(".") { mantissa.removeLast() } }
                s = mantissa + "e" + parts[1]
            }
            return s
        }
        if v == v.rounded(), magnitude < 1e15 { return String(Int64(v)) }
        var s = String(format: "%.12g", v)
        if s.contains("."), !s.contains("e") {
            while s.hasSuffix("0") { s.removeLast() }
            if s.hasSuffix(".") { s.removeLast() }
        }
        return s
    }
}

/// One key the calculator understands, from the keyboard or its keypad.
enum CalcKey: Equatable, Sendable {
    case insert(String)     // digits, operators, parens, "sqrt(", "pi"
    case equals
    case backspace
    case clear
    case copy
}

/// The Calculator tile's state: the expression being typed, its live preview and the history tape.
struct CalculatorState: Equatable, Sendable {
    struct Entry: Equatable, Sendable, Identifiable {
        var id = UUID()
        var expression: String
        var result: String
    }

    var expression = ""
    /// The tape, oldest first; tapping an entry puts its result back into the expression.
    private(set) var history: [Entry] = []
    /// What the last Return/= reported when it could not evaluate.
    private(set) var error: String?
    /// The expression shows a result just computed: a digit starts fresh, an operator continues from it.
    private(set) var showsResult = false
    static let historyLimit = 100

    /// The live result while typing: nil for an empty or unfinished expression, or one that is just a number.
    var preview: String? {
        guard !showsResult, case .success(let v) = CalcEvaluator.evaluate(expression) else { return nil }
        let shown = CalcFormat.string(v)
        return shown == expression.trimmingCharacters(in: .whitespaces) ? nil : shown
    }

    /// The text ⌘C copies: the live result, else the expression.
    var copyText: String? {
        if let preview { return preview }
        let trimmed = expression.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? history.last?.result : trimmed
    }

    /// Text that continues an expression rather than starting one: it begins with a binary operator.
    private static func isOperator(_ s: String) -> Bool { s.first.map { "+-*/^%×÷−".contains($0) } ?? false }

    /// Applies `key`; returns the text to copy for `.copy`.
    @discardableResult mutating func apply(_ key: CalcKey) -> String? {
        switch key {
        case .insert(let s):
            error = nil
            if showsResult, !Self.isOperator(s) { expression = "" }
            showsResult = false
            expression += s
        case .backspace:
            error = nil
            showsResult = false
            if expression.hasSuffix("sqrt(") { expression.removeLast(5) }
            else if let fn = CalcEvaluator.functions.first(where: { expression.hasSuffix($0 + "(") }) { expression.removeLast(fn.count + 1) }
            else if !expression.isEmpty { expression.removeLast() }
        case .clear:
            if expression.isEmpty && error == nil { history.removeAll() }   // a second clear empties the tape
            expression = ""; error = nil; showsResult = false
        case .equals:
            switch CalcEvaluator.evaluate(expression) {
            case .success(let v):
                let result = CalcFormat.string(v)
                history.append(Entry(expression: expression.trimmingCharacters(in: .whitespaces), result: result))
                if history.count > Self.historyLimit { history.removeFirst(history.count - Self.historyLimit) }
                expression = result; error = nil; showsResult = true
            case .failure(.empty): break
            case .failure(let failure): error = failure.message
            }
        case .copy:
            return copyText
        }
        return nil
    }

    /// Tapping a tape entry: its result goes in (replacing a shown result, else appended at the caret).
    mutating func recall(_ entry: Entry) {
        if showsResult || expression.isEmpty { expression = entry.result } else { expression += entry.result }
        showsResult = false
        error = nil
    }

    /// A hardware key: characters, Return / =, Backspace, C / Esc, ⌘C. Nil when the calculator does not use it.
    static func key(characters: String, return isReturn: Bool = false, backspace: Bool = false, escape: Bool = false,
                    command: Bool = false) -> CalcKey? {
        if command { return characters.lowercased() == "c" ? .copy : nil }
        if isReturn { return .equals }
        if backspace { return .backspace }
        if escape { return .clear }
        guard characters.count == 1, let c = characters.first else { return nil }
        switch c {
        case "=": return .equals
        case "c", "C": return .clear
        case "0"..."9", ".", "+", "-", "*", "/", "^", "%", "(", ")": return .insert(String(c))
        case "x", "X": return .insert("*")
        case ",": return .insert(".")
        case "s": return .insert("sqrt(")
        case "p": return .insert("pi")
        case "e": return .insert("e")
        default: return nil
        }
    }
}

/// Where a new Calculator opens: a compact float, like Omarchy's floating calculator window, centred and stepped past
/// any window already sitting at that spot.
enum CalculatorLayout {
    static let size = CGSize(width: 340, height: 500)

    static func frame(in area: CGRect, avoiding others: [CGRect]) -> CGRect {
        let w = min(size.width, area.width), h = min(size.height, area.height)
        var frame = CGRect(x: area.midX - w / 2, y: area.midY - h / 2, width: w, height: h).integral
        var step = 0
        while others.contains(where: { abs($0.minX - frame.minX) < 1 && abs($0.minY - frame.minY) < 1 }), step < 8 {
            frame = frame.offsetBy(dx: 30, dy: 30); step += 1
        }
        return FloatingLayout.clamped(frame, in: area)
    }
}
