import Foundation
import GibbyCore

/// Phase 23 (P40): feste Fußleiste des Einstellungsfensters. Der Selbsttest hängt nur an GibbyCore und prüft daher
/// Texte und Quellen: Schlüssel de/en, Zeile 1 mit Version, Link-URL, Kontrast der Textfarbe, Zeile 2 in de == en.
@MainActor func runCorePhase23() {
    print("== core (Phase 23)")
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let dir = root.appendingPathComponent("Sources/Gibby/Settings")
    func src(_ f: String) -> String { (try? String(contentsOf: dir.appendingPathComponent(f), encoding: .utf8)) ?? "" }
    let strings = src("SettingsStrings.swift"), footer = src("SettingsFooter.swift"), window = src("SettingsWindowController.swift")
    guard let split = strings.range(of: "static let en"), !footer.isEmpty else {
        check(false, "Phase 23: SettingsStrings.swift und SettingsFooter.swift lesbar")
        return
    }
    let de = footerTable(String(strings[..<split.lowerBound])), en = footerTable(String(strings[split.upperBound...]))

    let keys = ["footer.line1", "footer.line2", "footer.link.hint"]
    let missing = keys.filter { (de[$0] ?? "").isEmpty || (en[$0] ?? "").isEmpty }
    check(missing.isEmpty, "Fußleiste: Texte in de und en (fehlt: \(missing))")

    // Zeile 1: Platzhalter wie L10n.t, Version eingesetzt, Gedankenstriche wie gewünscht
    for (lang, table) in [("de", de), ("en", en)] {
        let line = footerFill(table["footer.line1"] ?? "", ["version": "0.13.1", "link": "marcelldirbach.de"])
        check(line == "gibby – Version 0.13.1 – marcelldirbach.de", "Zeile 1 (\(lang)) mit Version: \(line)")
    }
    check(footer.contains(#"S("footer.line1", ["version": version, "link": site.host ?? ""])"#)
          && footer.contains(#"S("footer.line2")"#), "Fußleiste setzt Version und Link über S(…) ein")
    check(footer.contains("CFBundleShortVersionString"), "Version live aus dem Bundle")

    // Link: exakte URL, Rolle Link, Tooltip, Standardbrowser
    check(footer.contains(#"static let site = URL(string: "https://marcelldirbach.de")!"#)
          && URL(string: "https://marcelldirbach.de")?.host == "marcelldirbach.de", "Link-URL exakt https://marcelldirbach.de")
    check(footer.contains("setAccessibilityRole(.link)") && footer.contains(#"Tooltip.attach(S("footer.link.hint"), to: link)"#)
          && footer.contains("NSWorkspace.shared.open(SettingsFooter.site)") && footer.contains("final class FooterLink: GControl"), "Link: Rolle Link, Tooltip, Standardbrowser, Hand-Cursor und Fokus über GControl")
    check(de["footer.link.hint"] == "marcelldirbach.de im Browser öffnen" && en["footer.link.hint"] == "Open marcelldirbach.de in your browser",
          "Link-Tooltip de/en")

    // Zeile 2: identisch in de und en, ohne Link
    check(de["footer.line2"] == "Free software but happy for donations!" && de["footer.line2"] == en["footer.line2"],
          "Zeile 2 identisch in de/en")

    // Farbe: GStyle.secondary (nie tertiary), Kontrast in allen Vorlagen (auch mit Kontrast erhöhen) ≥ 4,5:1
    check(footer.contains("GStyle.secondary") && !footer.contains("GStyle.tertiary"), "Fußleiste: Textfarbe GStyle.secondary")
    var bad: [String] = []
    for id in ThemePalette.presetIDs {
        var hc = ThemePalette.preset(id)
        hc.useHighContrast()
        for (name, pal) in [(id, ThemePalette.preset(id)), (id + "+kontrast", hc)] {
            for dark in [false, true] {
                guard let fg = Contrast.parse(pal.textSecondary.value(dark: dark)) else { bad.append("\(name) ungültig"); continue }
                for bg in pal.backgrounds(dark: dark) where Contrast.ratio(fg, bg) < Contrast.text {
                    bad.append(String(format: "%@ %@ %.2f", name, dark ? "dunkel" : "hell", Contrast.ratio(fg, bg)))
                }
            }
        }
    }
    check(bad.isEmpty, "Fußleiste: Kontrast ≥ 4,5:1 in allen Vorlagen hell/dunkel (\(bad))")

    // Fenster: Fußleiste unter Seitenleiste und Inhalt, Mindesthöhe um die Leiste erhöht
    check(window.contains("window.contentViewController = frame") && window.contains("root.view.bottomAnchor.constraint(equalTo: footer.topAnchor)")
          && window.contains("480 + SettingsFooter.height"), "Fenster: feste Fußleiste über die volle Breite, Mindesthöhe angepasst")
}

/// Einträge `"footer.…": "…",` einer Texttabelle.
private func footerTable(_ s: String) -> [String: String] {
    var table: [String: String] = [:]
    for line in s.split(separator: "\n") {
        let t = line.trimmingCharacters(in: .whitespaces)
        if t == "]" { break }
        guard t.hasPrefix("\"footer."), let mid = t.range(of: "\": \""), t.hasSuffix("\",") else { continue }
        table[String(t[t.index(after: t.startIndex)..<mid.lowerBound])] = String(t[mid.upperBound..<t.index(t.endIndex, offsetBy: -2)])
    }
    return table
}

/// Platzhalter wie `L10n.t(_:_:)`.
private func footerFill(_ text: String, _ args: [String: String]) -> String {
    args.reduce(text) { $0.replacingOccurrences(of: "{" + $1.key + "}", with: $1.value) }
}
