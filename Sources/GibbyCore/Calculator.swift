import Foundation

/// Rechner. Standard: Grundrechenarten, Potenz, Klammern ohne Keyword.
/// Erweitert mit "=": zusätzlich Funktionen und Konstanten (pi, e).
/// Punkt und Komma gelten beide als Dezimaltrenner.
public enum Calculator {
    /// Grenzen gegen Stacküberlauf: Eingabelänge und Verschachtelungstiefe (Klammern, Vorzeichen, Potenzen).
    static let maxLength = 1000
    static let maxDepth = 200

    public static func evaluate(_ input: String, locale: Locale = .current) -> CalcResult? {
        guard input.count <= maxLength else { return nil }
        var s = input.trimmingCharacters(in: .whitespaces)
        let advanced = s.hasPrefix("=")
        if advanced { s.removeFirst() }
        guard !s.isEmpty, s.contains(where: \.isNumber) || advanced else { return nil }
        if !advanced {
            let allowed = Set("0123456789.,+-*/^() ")
            guard s.allSatisfy({ allowed.contains($0) }) else { return nil }
            // Mindestens ein binärer Operator, sonst ist es nur eine Zahl
            let ops = Set("+-*/^")
            guard s.dropFirst().contains(where: { ops.contains($0) }) else { return nil }
        }
        var p = Parser(Array(s.lowercased()), advanced: advanced)
        guard let v = p.parse(), v.isFinite else { return nil }
        let value = v == 0 ? 0 : v
        return CalcResult(value: value, display: format(value, locale, grouping: true),
                          copyValue: format(value, locale, grouping: false))
    }

    static func format(_ v: Double, _ locale: Locale, grouping: Bool) -> String {
        let f = NumberFormatter()
        f.locale = locale
        f.numberStyle = .decimal
        f.usesGroupingSeparator = grouping
        f.minimumFractionDigits = 0
        f.maximumFractionDigits = 10
        return f.string(from: NSNumber(value: v)) ?? String(v)
    }

    static let functions: [String: @Sendable (Double) -> Double] = [
        "sin": sin, "cos": cos, "tan": tan, "asin": asin, "acos": acos, "atan": atan,
        "sinh": sinh, "cosh": cosh, "tanh": tanh, "asinh": asinh, "acosh": acosh, "atanh": atanh,
        "log": log10, "log2": log2, "ln": log, "exp": exp, "abs": { Swift.abs($0) }, "sqrt": { $0.squareRoot() },
        "ceil": { $0.rounded(.up) }, "floor": { $0.rounded(.down) }, "round": { $0.rounded() },
        "trunc": { $0.rounded(.towardZero) }, "rint": { $0.rounded(.toNearestOrEven) },
        "near": { $0.rounded(.toNearestOrEven) },
        "dtor": { $0 * .pi / 180 }, "rtod": { $0 * 180 / .pi },
    ]

    static let constants: [String: Double] = ["pi": .pi, "e": M_E]

    /// Rekursiver Abstieg: expr = term (+|- term)*, term = unary (*|/ unary)*,
    /// unary = (+|-) unary | power, power = primary (^ unary)?
    struct Parser {
        let c: [Character]
        let advanced: Bool
        var i = 0
        var depth = 0

        init(_ c: [Character], advanced: Bool) { self.c = c; self.advanced = advanced }

        mutating func parse() -> Double? {
            guard let v = expr() else { return nil }
            skip()
            return i == c.count ? v : nil
        }

        mutating func skip() { while i < c.count, c[i] == " " { i += 1 } }

        mutating func eat(_ ch: Character) -> Bool {
            skip()
            if i < c.count, c[i] == ch { i += 1; return true }
            return false
        }

        mutating func expr() -> Double? {
            guard var v = term() else { return nil }
            while true {
                if eat("+") { guard let r = term() else { return nil }; v += r }
                else if eat("-") { guard let r = term() else { return nil }; v -= r }
                else { return v }
            }
        }

        mutating func term() -> Double? {
            guard var v = unary() else { return nil }
            while true {
                if eat("*") { guard let r = unary() else { return nil }; v *= r }
                else if eat("/") { guard let r = unary() else { return nil }; v /= r }
                else { return v }
            }
        }

        mutating func unary() -> Double? {
            depth += 1
            defer { depth -= 1 }
            guard depth <= Calculator.maxDepth else { return nil }
            if eat("-") { return unary().map { -$0 } }
            if eat("+") { return unary() }
            return power()
        }

        mutating func power() -> Double? {
            guard let b = primary() else { return nil }
            if eat("^") { guard let e = unary() else { return nil }; return pow(b, e) }
            return b
        }

        mutating func primary() -> Double? {
            skip()
            guard i < c.count else { return nil }
            if eat("(") {
                guard let v = expr(), eat(")") else { return nil }
                return v
            }
            if c[i].isNumber || c[i] == "." || c[i] == "," { return number() }
            guard advanced, c[i].isLetter else { return nil }
            var name = ""
            while i < c.count, c[i].isLetter || c[i].isNumber { name.append(c[i]); i += 1 }
            if let f = Calculator.functions[name] {
                guard eat("("), let v = expr(), eat(")") else { return nil }
                return f(v)
            }
            return Calculator.constants[name]
        }

        mutating func number() -> Double? {
            var s = ""
            var sep = false
            while i < c.count {
                let ch = c[i]
                if let a = ch.asciiValue, a >= 48, a <= 57 { s.append(ch) }
                else if ch == "." || ch == "," {
                    if sep { return nil }
                    sep = true
                    s.append(".")
                } else { break }
                i += 1
            }
            return s == "." ? nil : Double(s)
        }
    }
}
