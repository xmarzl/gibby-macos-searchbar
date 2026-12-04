import Foundation
import GibbyCore

// Selbsttests Phase 27 (P46): Beispiele des erweiterten Rechners auf der Rechner-Seite.
// Die Seite rechnet die Ergebnisse mit der echten Engine; hier dieselben Eingaben gegen die erwartete Anzeige (de und en).

@MainActor func runCalcPhase27() {
    print("== calc (Phase 27)")
    let cases: [(input: String, de: String, en: String)] = [
        ("sqrt(144)", "12", "12"),
        ("2^10", "1.024", "1,024"),
        ("sin(pi/2)", "1", "1"),
        ("cos(dtor(60))", "0,5", "0.5"),
        ("log(1000)", "3", "3"),
        ("log2(1024)", "10", "10"),
        ("ln(e^2)", "2", "2"),
        ("exp(1)", "2,7182818285", "2.7182818285"),
        ("abs(-42)", "42", "42"),
        ("floor(7/2)", "3", "3"),
        ("ceil(4.2)", "5", "5"),
        ("round(pi*100)/100", "3,14", "3.14"),
        ("rtod(pi)", "180", "180"),
        ("(12*7)/3 + 2^4", "44", "44"),
    ]
    let de = Locale(identifier: "de_DE"), en = Locale(identifier: "en_US")
    for c in cases {
        // Anzeige auf der Seite: Keyword, Leerzeichen, Ausdruck (Standard-Keyword „=“)
        let shown = "= " + c.input
        let d = Calculator.evaluate(shown, locale: de)?.display, e = Calculator.evaluate(shown, locale: en)?.display
        check(d == c.de && e == c.en, "\(shown) -> de \(d ?? "-") / en \(e ?? "-") (erwartet \(c.de) / \(c.en))")
        check(Calculator.evaluate("=" + c.input, locale: en)?.display == c.en, "=\(c.input) ohne Leerzeichen gleich")
    }

    // Die Seite zeigt genau diese Liste, in dieser Reihenfolge
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let page = (try? String(contentsOf: root.appendingPathComponent("Sources/Gibby/Settings/FeaturePages.swift"), encoding: .utf8)) ?? ""
    var listed: [String] = []
    if let start = page.range(of: "static let advancedExamples = ["),
       let end = page.range(of: "]\n", range: start.upperBound..<page.endIndex) {
        listed = page[start.upperBound..<end.lowerBound].components(separatedBy: "\"").enumerated()
            .filter { $0.offset % 2 == 1 }.map(\.element)
    }
    check(listed == cases.map(\.input), "Rechner-Seite listet die 14 Beispiele (\(listed.count))")
    check(page.contains("Calculator.evaluate(\"=\" + $0)?.display") && page.contains("title: S(\"calc.ex.advanced.title\")"),
          "Ergebnisse von der Engine, Gruppe mit Titel")
    let strings = (try? String(contentsOf: root.appendingPathComponent("Sources/Gibby/Settings/SettingsStrings.swift"), encoding: .utf8)) ?? ""
    check(strings.components(separatedBy: "\"calc.ex.advanced.title\"").count == 3, "Gruppentitel de und en")
}
