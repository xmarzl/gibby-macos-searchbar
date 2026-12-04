import Foundation
import GibbyCore

// Selbsttests Phase 17: Kontrast aller Design-Vorlagen und Akzentfarben, Reiterleiste kürzt nie,
// Kürzel-Recorder lehnt Cmd+Einzeltaste ab, Textschlüssel de == en.

@MainActor func runCorePhase17() {
    print("== core (Phase 17)")
    runContrast()
    runTabLayout()
    runHotKeyRules()
    runTextKeys()
}

/// Text min 4,5:1, Nicht-Text min 3:1, in allen Vorlagen, hell und dunkel, für jede wählbare Akzentfarbe.
@MainActor private func runContrast() {
    check(abs(Contrast.ratio(.black, .white) - 21) < 0.01, "Kontrast Schwarz/Weiß = 21:1")
    check(abs(Contrast.ratio(.white, .white) - 1) < 0.001, "Kontrast Weiß/Weiß = 1:1")
    check(Contrast.textOn(Contrast.parse("#FCB827")!) == .black && Contrast.textOn(Contrast.parse("#0040A0")!) == .white,
          "Textfarbe zur Akzentfarbe: Gelb -> Schwarz, Dunkelblau -> Weiß")
    var bad: [String] = []
    for id in ThemePalette.presetIDs {
        let p = ThemePalette.preset(id)
        var hc = p
        hc.useHighContrast()
        for (name, pal) in [(id, p), (id + "+kontrast", hc)] {
            for dark in [false, true] {
                let mode = name + (dark ? " dunkel" : " hell")
                for bg in pal.backgrounds(dark: dark) {
                    let texts: [(String, ThemePalette.Pair, Double)] = [
                        ("text.primary", pal.textPrimary, Contrast.text), ("text.secondary", pal.textSecondary, Contrast.text),
                        ("text.hint", pal.textHint, Contrast.text), ("status.text", pal.statusText, Contrast.text),
                        ("on", pal.on, Contrast.text), ("off", pal.off, Contrast.text),
                        ("control", pal.control, Contrast.nonText),
                    ]
                    for (token, pair, min) in texts {
                        guard let c = Contrast.parse(pair.value(dark: dark)) else { bad.append("\(mode) \(token) ungültig"); continue }
                        let r = Contrast.ratio(c, bg)
                        if r < min { bad.append(String(format: "%@ %@ %.2f", mode, token, r)) }
                    }
                }
                let sels = pal.selectionBackgrounds(dark: dark)
                if sels.isEmpty { bad.append("\(mode) selection.bg ungültig") }
                for sel in sels {
                    let r = Contrast.ratio(pal.selectionForeground(on: sel, dark: dark), sel)
                    if r < Contrast.text { bad.append(String(format: "%@ selection.text %.2f", mode, r)) }
                }
                // Destruktiver Button: Text nach Luminanz auf der Aus-Farbe
                if let off = Contrast.parse(pal.off.value(dark: dark)), Contrast.ratio(Contrast.textOn(off), off) < Contrast.text {
                    bad.append("\(mode) destruktiver Button")
                }
            }
        }
    }
    check(bad.isEmpty, "Alle Theme-Tokens und Akzentfarben erfüllen Text 4,5:1 / Nicht-Text 3:1 (\(bad))")
    check(Contrast.systemAccents.count == 8, "8 wählbare Akzentfarben geprüft")
}

/// Reiter nie schmaler als ihr Text, auch bei zu wenig Platz.
@MainActor private func runTabLayout() {
    let text: [Double] = [92, 70, 118, 64, 101, 88, 120]
    var ok = true
    for available in stride(from: 100.0, through: 1200, by: 37) {
        let (w, icons) = TabLayout.widths(text: text, icon: 19, available: available)
        if w.count != text.count || zip(w, text).contains(where: { $0 < $1 - 0.0001 }) { ok = false }
        if icons, w.reduce(0, +) > available + 0.0001 { ok = false }
    }
    check(ok, "Reiterleiste kürzt nie (Breite >= Text bei jeder Fensterbreite)")
    let narrow = TabLayout.widths(text: text, icon: 19, available: 300)
    check(!narrow.icons && narrow.widths == text, "Zu schmal: erst Symbole weg, dann natürliche Breite")
    check(TabLayout.minimumWidth(text: text) == text.reduce(0, +), "Mindestbreite = Summe der Texte")
    let wide = TabLayout.widths(text: text, icon: 19, available: 2000)
    check(wide.icons && abs(wide.widths.reduce(0, +) - 2000) < 0.001, "Breit: Symbole, Platz gleich verteilt")
}

@MainActor private func runHotKeyRules() {
    for key in ["c", "v", "q", "w", "1", "tab"] {
        check(!HotKeyRules.isAllowed(modifiers: ["cmd"], key: key), "Recorder lehnt Cmd+\(key) ab")
    }
    check(!HotKeyRules.isAllowed(modifiers: [], key: "a") && !HotKeyRules.isAllowed(modifiers: ["shift"], key: "a"),
          "Recorder lehnt Kürzel ohne Ctrl/Option/Cmd ab")
    check(HotKeyRules.isAllowed(modifiers: ["option"], key: "space") && HotKeyRules.isAllowed(modifiers: ["cmd"], key: "space")
          && HotKeyRules.isAllowed(modifiers: ["cmd", "option"], key: "v") && HotKeyRules.isAllowed(modifiers: ["ctrl"], key: "c"),
          "Recorder nimmt Option+Space, Cmd+Space, Cmd+Option+V, Ctrl+C an")
}

/// Schlüssel je Tabelle (Kern, App, Einstellungen): de und en vollständig gleich.
@MainActor private func runTextKeys() {
    let core = L10n.builtinKeys
    check(core.de == core.en, "L10n Kern: de == en (\(core.de.symmetricDifference(core.en).sorted()))")
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    for (file, deStart, enStart) in [("Sources/Gibby/AppText.swift", "\"de\": [", "\"en\": ["),
                                     ("Sources/Gibby/Settings/SettingsStrings.swift", "static let de", "static let en")] {
        guard let src = try? String(contentsOf: root.appendingPathComponent(file), encoding: .utf8),
              let a = src.range(of: deStart), let b = src.range(of: enStart, range: a.upperBound..<src.endIndex) else {
            check(false, "\(file) lesbar")
            continue
        }
        let de = textKeys(String(src[a.upperBound..<b.lowerBound]))
        let en = textKeys(String(src[b.upperBound...]))
        check(!de.isEmpty && de == en, "\(file): de == en (\(de.count) Schlüssel, Differenz \(de.symmetricDifference(en).sorted()))")
    }
}

/// Schlüssel aus Zeilen `"key": "text",` einer Tabelle (bis zur schließenden Klammer der Tabelle).
private func textKeys(_ s: String) -> Set<String> {
    var keys: Set<String> = []
    for line in s.split(separator: "\n") {
        let t = line.trimmingCharacters(in: .whitespaces)
        if t == "]" || t == "]," { break }
        guard t.hasPrefix("\""), let end = t.range(of: "\": ") else { continue }
        keys.insert(String(t[t.index(after: t.startIndex)..<end.lowerBound]))
    }
    return keys
}
