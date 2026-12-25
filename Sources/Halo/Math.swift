import Foundation

/// A number that stays an exact fraction for as long as it can (so 1/3 + 1/6 = 1/2),
/// and becomes a decimal once something irrational happens (sqrt, sin, 2^0.5, overflow…).
enum Num {
    case frac(Int, Int) // reduced, denominator > 0
    case real(Double)

    static func fraction(_ n: Int, _ d: Int) throws -> Num {
        guard d != 0 else { throw MathError.divideByZero }
        let g = Num.gcd(n.magnitude, d.magnitude)
        var n = n / Int(g), d = d / Int(g)
        if d < 0 { n = -n; d = -d }
        return .frac(n, d)
    }

    static func gcd(_ a: UInt, _ b: UInt) -> UInt {
        var a = a, b = b
        while b != 0 { (a, b) = (b, a % b) }
        return max(a, 1)
    }

    var double: Double {
        switch self {
        case .frac(let n, let d): return Double(n) / Double(d)
        case .real(let x): return x
        }
    }

    var isInteger: Bool {
        switch self {
        case .frac(_, let d): return d == 1
        case .real(let x): return x == x.rounded() && abs(x) < 1e15
        }
    }

    private static func exact(_ op: (Int, Int) -> (Int, Bool), _ a: Int, _ b: Int) -> Int? {
        let (v, overflow) = op(a, b)
        return overflow ? nil : v
    }

    static func + (l: Num, r: Num) throws -> Num {
        if case .frac(let a, let b) = l, case .frac(let c, let d) = r,
           let ad = exact({ $0.multipliedReportingOverflow(by: $1) }, a, d),
           let cb = exact({ $0.multipliedReportingOverflow(by: $1) }, c, b),
           let top = exact({ $0.addingReportingOverflow($1) }, ad, cb),
           let bottom = exact({ $0.multipliedReportingOverflow(by: $1) }, b, d) {
            return try fraction(top, bottom)
        }
        return .real(l.double + r.double)
    }

    static prefix func - (v: Num) -> Num {
        switch v {
        case .frac(let n, let d) where n != .min: return .frac(-n, d)
        default: return .real(-v.double)
        }
    }

    static func - (l: Num, r: Num) throws -> Num { try l + (-r) }

    static func * (l: Num, r: Num) throws -> Num {
        if case .frac(let a, let b) = l, case .frac(let c, let d) = r,
           let top = exact({ $0.multipliedReportingOverflow(by: $1) }, a, c),
           let bottom = exact({ $0.multipliedReportingOverflow(by: $1) }, b, d) {
            return try fraction(top, bottom)
        }
        return .real(l.double * r.double)
    }

    static func / (l: Num, r: Num) throws -> Num {
        if r.double == 0 { throw MathError.divideByZero }
        if case .frac(let c, let d) = r { return try l * fraction(d, c) }
        return .real(l.double / r.double)
    }

    func power(_ e: Num) throws -> Num {
        // Whole-number powers of fractions stay exact.
        if case .frac(let n, 1) = e, abs(n) <= 64, case .frac = self {
            var result: Num = .frac(1, 1)
            for _ in 0..<abs(n) { result = try result * self }
            return n < 0 ? try Num.frac(1, 1) / result : result
        }
        let v = pow(double, e.double)
        guard v.isFinite || v.isInfinite else { throw MathError.notANumber }
        return .real(v)
    }
}

enum MathError: Error {
    case invalid, divideByZero, notANumber
}

/// Calculator for what you type in the search bar: + − × ÷ ^ % !, parentheses, order of operations,
/// fractions, implicit multiplication like 2(3+4) or 2pi, "20% of 50", constants (pi, e, tau)
/// and functions (sqrt, cbrt, sin/cos/tan in degrees, asin…, ln, log, log2, abs, exp, round, floor, ceil).
enum MathEngine {
    struct Result {
        let expression: String
        let value: Num?        // nil when the expression has no answer (e.g. divide by zero)
        let problem: String?   // why there's no answer
    }

    static func evaluate(_ input: String) -> Result? {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        while text.hasSuffix("=") { text.removeLast() }
        guard !text.isEmpty, text.count < 400 else { return nil }
        guard let tokens = tokenize(text), looksLikeMath(tokens) else { return nil }
        var parser = Parser(tokens: tokens)
        do {
            let value = try parser.parse()
            if case .real(let x) = value, x.isNaN { throw MathError.notANumber }
            return Result(expression: text, value: value, problem: nil)
        } catch MathError.divideByZero {
            return Result(expression: text, value: nil, problem: "Can\u{2019}t divide by zero")
        } catch MathError.notANumber {
            return Result(expression: text, value: nil, problem: "No real answer")
        } catch {
            return nil // not valid math: leave it to app search
        }
    }

    // MARK: Formatting

    /// Main answer plus an optional second form (decimal for fractions).
    static func format(_ v: Num) -> (main: String, alt: String?) {
        switch v {
        case .frac(let n, 1):
            return (grouped(Double(n), exactInteger: n), nil)
        case .frac(let n, let d):
            return ("\(n)/\(d)", decimal(Double(n) / Double(d)))
        case .real(let x):
            return (decimal(x), nil)
        }
    }

    /// Plain value for the clipboard.
    static func plain(_ v: Num) -> String {
        switch v {
        case .frac(let n, 1): return String(n)
        case .frac(let n, let d): return "\(n)/\(d)"
        case .real(let x): return decimal(x, grouping: false)
        }
    }

    static func decimal(_ x: Double, grouping: Bool = true) -> String {
        if x.isInfinite { return x > 0 ? "∞" : "−∞" }
        let mag = abs(x)
        if mag != 0 && (mag >= 1e15 || mag < 1e-9) {
            let f = NumberFormatter()
            f.numberStyle = .scientific
            f.maximumSignificantDigits = 10
            f.exponentSymbol = "e"
            return f.string(from: NSNumber(value: x)) ?? String(x)
        }
        let f = NumberFormatter()
        f.numberStyle = .decimal
        f.usesGroupingSeparator = grouping
        f.maximumFractionDigits = 10
        f.maximumSignificantDigits = 15
        f.usesSignificantDigits = mag >= 1
        if mag < 1 { f.usesSignificantDigits = false; f.maximumFractionDigits = 12 }
        return f.string(from: NSNumber(value: x)) ?? String(x)
    }

    private static func grouped(_ x: Double, exactInteger n: Int) -> String {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        return f.string(from: NSNumber(value: n)) ?? String(n)
    }

    // MARK: Tokens

    enum Token: Equatable {
        case number(Num, String)
        case ident(String)
        case op(Character)
        case open, close

        static func == (a: Token, b: Token) -> Bool {
            switch (a, b) {
            case (.number(_, let x), .number(_, let y)): return x == y
            case (.ident(let x), .ident(let y)): return x == y
            case (.op(let x), .op(let y)): return x == y
            case (.open, .open), (.close, .close): return true
            default: return false
            }
        }
    }

    static let functions: Set<String> = ["sqrt", "cbrt", "sin", "cos", "tan", "asin", "acos", "atan",
                                         "ln", "log", "log2", "abs", "exp", "round", "floor", "ceil"]
    static let constants: [String: Double] = ["pi": .pi, "e": M_E, "tau": 2 * .pi]

    private static func tokenize(_ raw: String) -> [Token]? {
        var s = raw.lowercased()
        let swaps: [(String, String)] = [("×", "*"), ("÷", "/"), ("−", "-"), ("–", "-"), ("π", "pi"),
                                         ("√", "sqrt"), ("∛", "cbrt"), ("**", "^"), ("τ", "tau")]
        for (a, b) in swaps { s = s.replacingOccurrences(of: a, with: b) }
        // 1,000,000 → 1000000 (commas only as thousands separators)
        s = s.replacingOccurrences(of: #"(?<=\d),(?=\d{3}(\D|$))"#, with: "", options: .regularExpression)

        var tokens: [Token] = []
        var i = s.startIndex
        while i < s.endIndex {
            let c = s[i]
            if c == " " { i = s.index(after: i); continue }
            if c.isNumber || c == "." {
                var j = i
                var dots = 0
                while j < s.endIndex, s[j].isNumber || s[j] == "." {
                    if s[j] == "." { dots += 1 }
                    j = s.index(after: j)
                }
                guard dots <= 1 else { return nil }
                let text = String(s[i..<j])
                guard text != "." else { return nil }
                tokens.append(.number(parseNumber(text), text))
                i = j
                continue
            }
            if c.isLetter {
                var j = i
                while j < s.endIndex, s[j].isLetter || s[j].isNumber { j = s.index(after: j) }
                var word = String(s[i..<j])
                // "2x3" style multiply
                if word == "x" { tokens.append(.op("*")); i = j; continue }
                // "log2" is a function; otherwise split trailing digits ("pi2" isn't a thing)
                if !functions.contains(word), let firstDigit = word.firstIndex(where: \.isNumber) {
                    word = String(word[..<firstDigit])
                    j = s.index(i, offsetBy: word.count)
                }
                guard functions.contains(word) || constants[word] != nil || word == "of" || word == "mod" else { return nil }
                tokens.append(word == "of" ? .op("*") : word == "mod" ? .op("m") : .ident(word))
                i = j
                continue
            }
            switch c {
            case "+", "-", "*", "/", "^", "%", "!": tokens.append(.op(c))
            case "(", "[": tokens.append(.open)
            case ")", "]": tokens.append(.close)
            default: return nil
            }
            i = s.index(after: i)
        }
        return tokens
    }

    private static func parseNumber(_ text: String) -> Num {
        if let dot = text.firstIndex(of: ".") {
            let whole = String(text[..<dot]), frac = String(text[text.index(after: dot)...])
            if frac.count <= 15, let w = Int(whole.isEmpty ? "0" : whole), let f = Int(frac.isEmpty ? "0" : frac) {
                let scale = Int(pow(10.0, Double(frac.count)))
                if let top = Int(exactly: Double(w) * Double(scale) + Double(f)), let v = try? Num.fraction(top, scale) {
                    return v
                }
            }
            return .real(Double(text) ?? 0)
        }
        if let n = Int(text) { return .frac(n, 1) }
        return .real(Double(text) ?? 0)
    }

    /// Only treat it as math if there's an actual operation, not just a number or a word.
    private static func looksLikeMath(_ tokens: [Token]) -> Bool {
        let hasNumberOrConstant = tokens.contains {
            if case .number = $0 { return true }
            if case .ident(let w) = $0 { return constants[w] != nil }
            return false
        }
        let hasOperation = tokens.contains {
            if case .op = $0 { return true }
            if case .ident(let w) = $0 { return functions.contains(w) }
            return false
        }
        // Implicit multiplication counts too: 2pi, 3(4+1)
        let implicit = tokens.count >= 2 && tokens.contains {
            if case .open = $0 { return true }
            if case .ident(let w) = $0 { return constants[w] != nil }
            return false
        }
        guard hasNumberOrConstant, hasOperation || implicit else { return false }
        // "-5" alone isn't a question
        if tokens.count == 2, tokens.first == .op("-") { return false }
        return true
    }

    // MARK: Parser

    /// expr    := term (('+' | '-') term)*
    /// term    := unary (('*' | '/' | mod | implicit) unary)*
    /// unary   := ('-' | '+') unary | power
    /// power   := postfix ('^' unary)?         (right-associative: 2^3^2 = 2^9)
    /// postfix := primary ('%' | '!')*
    /// primary := number | constant | function primary | '(' expr ')'
    struct Parser {
        let tokens: [Token]
        var pos = 0

        init(tokens: [Token]) { self.tokens = tokens }

        mutating func parse() throws -> Num {
            let v = try expr()
            guard pos == tokens.count else { throw MathError.invalid }
            return v
        }

        private var peek: Token? { pos < tokens.count ? tokens[pos] : nil }

        private mutating func expr() throws -> Num {
            var v = try term()
            while let t = peek, t == .op("+") || t == .op("-") {
                pos += 1
                let r = try term()
                v = t == .op("+") ? try v + r : try v - r
            }
            return v
        }

        private func startsPrimary(_ t: Token?) -> Bool {
            switch t {
            case .number, .ident, .open: return true
            default: return false
            }
        }

        private mutating func term() throws -> Num {
            var v = try unary()
            while true {
                if let t = peek, t == .op("*") || t == .op("/") || t == .op("m") {
                    pos += 1
                    let r = try unary()
                    switch t {
                    case .op("*"): v = try v * r
                    case .op("/"): v = try v / r
                    default:
                        guard r.double != 0 else { throw MathError.divideByZero }
                        v = .real(v.double.truncatingRemainder(dividingBy: r.double))
                        if v.isInteger { v = .frac(Int(v.double), 1) }
                    }
                } else if startsPrimary(peek) {
                    v = try v * unary() // 2(3+4), 2pi, (1+2)(3+4)
                } else {
                    return v
                }
            }
        }

        private mutating func unary() throws -> Num {
            if peek == .op("-") { pos += 1; return -(try unary()) }
            if peek == .op("+") { pos += 1; return try unary() }
            return try power()
        }

        private mutating func power() throws -> Num {
            let base = try postfix()
            if peek == .op("^") {
                pos += 1
                return try base.power(unary())
            }
            return base
        }

        private mutating func postfix() throws -> Num {
            var v = try primary()
            while let t = peek {
                if t == .op("%") {
                    pos += 1
                    v = try v / .frac(100, 1)
                } else if t == .op("!") {
                    pos += 1
                    guard case .frac(let n, 1) = v, n >= 0, n <= 170 else { throw MathError.notANumber }
                    var r: Num = .frac(1, 1)
                    if n > 1 { for k in 2...n { r = try r * .frac(k, 1) } }
                    v = r
                } else {
                    break
                }
            }
            return v
        }

        private mutating func primary() throws -> Num {
            guard let t = peek else { throw MathError.invalid }
            pos += 1
            switch t {
            case .number(let n, _):
                return n
            case .open:
                let v = try expr()
                if peek == .close { pos += 1 } // a missing closing bracket at the end is forgiven
                else if peek != nil { throw MathError.invalid }
                return v
            case .ident(let name):
                if let c = MathEngine.constants[name] { return .real(c) }
                let arg = try power()
                return try apply(name, arg)
            default:
                throw MathError.invalid
            }
        }

        private func apply(_ name: String, _ a: Num) throws -> Num {
            let x = a.double
            let deg = Double.pi / 180
            func real(_ v: Double) throws -> Num {
                guard !v.isNaN else { throw MathError.notANumber }
                // Tidy up float noise like sin(180°) = 1.2e-16
                if abs(v) < 1e-12 { return .frac(0, 1) }
                let r = v.rounded()
                if abs(v - r) < 1e-12, abs(r) < 1e15 { return .frac(Int(r), 1) }
                return .real(v)
            }
            switch name {
            case "sqrt":
                guard x >= 0 else { throw MathError.notANumber }
                if case .frac(let n, let d) = a {
                    let rn = Int(Double(n).squareRoot().rounded()), rd = Int(Double(d).squareRoot().rounded())
                    if rn * rn == n, rd * rd == d { return try Num.fraction(rn, rd) }
                }
                return try real(x.squareRoot())
            case "cbrt": return try real(cbrt(x))
            case "sin": return try real(sin(x * deg))
            case "cos": return try real(cos(x * deg))
            case "tan":
                guard abs(cos(x * deg)) > 1e-12 else { throw MathError.notANumber }
                return try real(tan(x * deg))
            case "asin": return try real(asin(x) / deg)
            case "acos": return try real(acos(x) / deg)
            case "atan": return try real(atan(x) / deg)
            case "ln":
                guard x > 0 else { throw MathError.notANumber }
                return try real(log(x))
            case "log":
                guard x > 0 else { throw MathError.notANumber }
                return try real(log10(x))
            case "log2":
                guard x > 0 else { throw MathError.notANumber }
                return try real(log2(x))
            case "abs": return x < 0 ? -a : a
            case "exp": return try real(Foundation.exp(x))
            case "round": return try real(x.rounded())
            case "floor": return try real(x.rounded(.down))
            case "ceil": return try real(x.rounded(.up))
            default: throw MathError.invalid
            }
        }
    }
}
