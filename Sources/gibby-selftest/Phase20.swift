import Foundation
import GibbyCore

/// Phase 20 (P37): Tooltips sind Standard in den Einstellungen. Der Selbsttest hängt nur an GibbyCore und baut daher
/// keine Seiten, sondern prüft die Quellen: jede Einstellungszeile mit Control (`row(…)`, `FormRow(label:…)`) hat einen
/// nichtleeren Hinweis; Ausnahmen stehen unten mit Namen und Grund. Dazu: alle `*.hint`-Texte de == en, keiner leer.
@MainActor func runCorePhase20() {
    print("== core (Phase 20)")
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let dir = root.appendingPathComponent("Sources/Gibby/Settings")
    guard let strings = try? String(contentsOf: dir.appendingPathComponent("SettingsStrings.swift"), encoding: .utf8),
          let split = strings.range(of: "static let en") else {
        check(false, "Phase 20: SettingsStrings.swift lesbar")
        return
    }
    let de = textTable(String(strings[..<split.lowerBound]))
    let en = textTable(String(strings[split.upperBound...]))
    runHintTexts(de, en)
    runHintRows(dir, de, en)
    runHintMechanism(dir)
}

/// Zeilen ohne Tooltip, mit Grund (Regel: selbsterklärende Knöpfe und reine Anzeigen bleiben ohne).
private let hintExceptions: [String: String] = [
    "clip.clear": "Papierkorb-Knopf „Verlauf leeren“ mit Rückfrage, selbsterklärend",
    "contacts.access": "Anzeige (Anzahl oder „Kein Zugriff“), Knopf öffnet den Assistenten",
    "mail.access": "Anzeige (Zugriff ja/nein), Knopf öffnet den Assistenten",
    "pass.path": "Anzeige der gefundenen CLI, kein Control",
    "ua.shortcut": "Anzeige der Tasten ⌘→ und →, kein Control",
    "WorkflowsPage.swift:label": "Import-Vorschau: nur Anzeige der Werte",
]

/// (a) Schlüssel `*.hint` in de und en gleich, (b) kein Hinweis leer.
@MainActor private func runHintTexts(_ de: [String: String], _ en: [String: String]) {
    let deHints = Set(de.keys.filter { $0.hasSuffix(".hint") }), enHints = Set(en.keys.filter { $0.hasSuffix(".hint") })
    check(deHints.count >= 60 && deHints == enHints,
          "Hinweise: *.hint de == en (\(deHints.count) Schlüssel, Differenz \(deHints.symmetricDifference(enHints).sorted()))")
    let empty = deHints.union(enHints).filter {
        (de[$0] ?? "").trimmingCharacters(in: .whitespaces).isEmpty || (en[$0] ?? "").trimmingCharacters(in: .whitespaces).isEmpty
    }
    check(empty.isEmpty, "Hinweise: keiner leer (\(empty.sorted()))")
}

/// (c) Jede Zeile mit Control hat einen nichtleeren Hinweis mit Text in de und en; sonst benannte Ausnahme.
@MainActor private func runHintRows(_ dir: URL, _ de: [String: String], _ en: [String: String]) {
    let files = ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).filter { $0.hasSuffix(".swift") }.sorted()
    var rows = 0, hinted = 0
    var missing: [String] = [], unknown: [String] = [], used: Set<String> = []
    for file in files where file != "SettingsForm.swift" {
        guard let src = try? String(contentsOf: dir.appendingPathComponent(file), encoding: .utf8) else { continue }
        for call in calls(src, "row(") + calls(src, "FormRow(label:") {
            let args = topLevel(call)
            guard args.count >= 2 else { continue }   // z. B. `add(row(f))` der Übersicht (eigene Zeile mit Hinweis)
            rows += 1
            let label = args[0].replacingOccurrences(of: "label:", with: "").trimmingCharacters(in: .whitespaces)
            let key = sKey(label) ?? "\(file):\(label)"
            let hint = args.first { $0.hasPrefix("hint:") }.map { String($0.dropFirst(5)).trimmingCharacters(in: .whitespaces) }
            let off = args.contains("tooltip: false")
            guard let hint, !["nil", "\"\""].contains(hint), !off else {
                if hintExceptions[key] == nil { missing.append(key) } else { used.insert(key) }
                continue
            }
            hinted += 1
            if let k = sKey(hint), (de[k] ?? "").isEmpty || (en[k] ?? "").isEmpty { unknown.append(k) }
        }
    }
    check(rows >= 70, "Einstellungszeilen gefunden (\(rows), davon \(hinted) mit Hinweis)")
    check(missing.isEmpty, "Jede Zeile mit Control hat einen Hinweis (fehlt: \(missing.sorted()))")
    check(unknown.isEmpty, "Hinweise verweisen auf Texte in de und en (unbekannt: \(unknown.sorted()))")
    print("     Ausnahmen ohne Tooltip: " + hintExceptions.keys.sorted().map { "\($0) (\(hintExceptions[$0]!))" }.joined(separator: "; "))
}

/// Mechanik: Hinweis wird VoiceOver-Hilfe, erscheint bei Tastaturfokus; Chips und Systembefehle haben Tooltips.
@MainActor private func runHintMechanism(_ dir: URL) {
    func src(_ f: String) -> String { (try? String(contentsOf: dir.appendingPathComponent(f), encoding: .utf8)) ?? "" }
    let form = src("SettingsForm.swift"), controls = src("Controls.swift"), recorder = src("HotKeyRecorder.swift")
    check(form.contains("setAccessibilityHelp(hint)") && form.contains("Self.help(hint"),
          "FormRow: Hinweis ist zugleich accessibilityHelp der Controls")
    check(controls.contains("Tooltip.focus(self, true)") && controls.contains("Tooltip.focus(self, false)")
          && recorder.contains("Tooltip.focus(self, true)") && form.contains("static func focus("),
          "Tooltip erscheint bei Tastaturfokus (GControl, Textfeld, Kürzel-Recorder)")
    check(src("OverviewPage.swift").contains("ChipsView(f.keywords, hints:"), "Übersicht: Keyword-Chips mit Tooltip")
    check(src("FeaturePages.swift").contains("block(line, hint: S(\"system.row.hint\"))"), "Systembefehle: Zeilen mit Tooltip")
}

/// `"key": "text",` je Zeile einer Tabelle (bis zur schließenden Klammer).
private func textTable(_ s: String) -> [String: String] {
    var table: [String: String] = [:]
    for line in s.split(separator: "\n") {
        let t = line.trimmingCharacters(in: .whitespaces)
        if t == "]" || t == "]," { break }
        guard t.hasPrefix("\""), let mid = t.range(of: "\": \""), t.hasSuffix("\",") else { continue }
        let key = String(t[t.index(after: t.startIndex)..<mid.lowerBound])
        table[key] = String(t[mid.upperBound..<t.index(t.endIndex, offsetBy: -2)])
    }
    return table
}

/// Argumenttexte aller Aufrufe `name…)`; `row(` nur als freier Aufruf (nicht `func row(`, nicht `table.row(`).
private func calls(_ src: String, _ name: String) -> [String] {
    var out: [String] = []
    var search = src.startIndex..<src.endIndex
    while let r = src.range(of: name, range: search) {
        search = r.upperBound..<src.endIndex
        let before = src[src.startIndex..<r.lowerBound]
        if let c = before.last, c.isLetter || c.isNumber || c == "." || c == "_" { continue }
        if before.hasSuffix("func ") { continue }
        var depth = 1, i = r.upperBound
        while i < src.endIndex, depth > 0 {
            if src[i] == "(" { depth += 1 } else if src[i] == ")" { depth -= 1 }
            i = src.index(after: i)
        }
        let start = name.hasSuffix("(") ? r.upperBound : src.index(r.upperBound, offsetBy: -"label:".count)
        out.append(String(src[start..<src.index(before: i)]))
    }
    return out
}

/// Argumente auf oberster Ebene (Komma außerhalb von Klammern und Texten).
private func topLevel(_ s: String) -> [String] {
    var parts: [String] = [], cur = "", depth = 0, quoted = false
    for c in s {
        if c == "\"" { quoted.toggle() }
        if !quoted {
            if "([{".contains(c) { depth += 1 } else if ")]}".contains(c) { depth -= 1 }
            if c == ",", depth == 0 {
                parts.append(cur.trimmingCharacters(in: .whitespacesAndNewlines))
                cur = ""
                continue
            }
        }
        cur.append(c)
    }
    parts.append(cur.trimmingCharacters(in: .whitespacesAndNewlines))
    return parts
}

/// Schlüssel aus `S("key")` oder `S("key", [...])`.
private func sKey(_ expr: String) -> String? {
    guard expr.hasPrefix("S(\""), let end = expr.dropFirst(3).firstIndex(of: "\"") else { return nil }
    return String(expr[expr.index(expr.startIndex, offsetBy: 3)..<end])
}
