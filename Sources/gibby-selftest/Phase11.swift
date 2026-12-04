import Foundation
import GibbyCore

// Selbsttests Phase 11: Vorschläge bei leerer Eingabe (meistgenutzte Treffer nach Frecency).

/// knowledge.json mit Frecency-Werten (`value`, `age` Sekunden alt).
private func writeFrecency(_ dir: URL, _ entries: [(id: String, value: Double, age: Double)]) {
    let now = Date().timeIntervalSince1970
    var frecency: [String: [String: Double]] = [:]
    for e in entries { frecency[e.id] = ["value": e.value, "updated": now - e.age] }
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let data = try? JSONSerialization.data(withJSONObject: ["frecency": frecency, "latch": [String: Any]()])
    try? data?.write(to: dir.appendingPathComponent("knowledge.json"))
}

@MainActor func runCorePhase11() {
    print("== core (Phase 11)")
    let fm = FileManager.default
    let day = 86400.0

    // Standard aus
    let d = LearningConfig()
    check(!d.suggestWhenEmpty && d.suggestionCount == 5, "Vorschläge: Standard aus, Anzahl 5")
    let decoded = try? JSONDecoder().decode(LearningConfig.self, from: Data(#"{"enabled":true}"#.utf8))
    check(decoded?.suggestWhenEmpty == false && decoded?.suggestionCount == 5, "Vorschläge: tolerantes Decoding ohne Felder")

    // Testdaten: Dateien, Apps, gelöschte Datei, Passwort- und Verlaufs-IDs
    let dir = tempDir()
    let files = dir.appendingPathComponent("files", isDirectory: true)
    try? fm.createDirectory(at: files, withIntermediateDirectories: true)
    let a = files.appendingPathComponent("a.txt").path, b = files.appendingPathComponent("b.txt").path
    let gone = files.appendingPathComponent("weg.txt").path
    for p in [a, b, gone] { fm.createFile(atPath: p, contents: Data("x".utf8)) }
    let safari = "/Applications/Safari.app", mail = "/Applications/Mail.app"
    writeFrecency(dir, [
        ("pass:bitwarden:b1", 50, 0), ("clip:1", 40, 0),
        (gone, 30, 0),
        (safari, 20, 0),
        (a, 40, 30 * day),      // Zerfall: 40 nach 30 Tagen ~ 9.0
        (mail, 8, 0),
        (b, 5, 0),
        ("/nicht/vorhanden.txt", 4, 0),
    ])
    try? fm.removeItem(atPath: gone)

    let offEngine = SearchEngine(config: EngineConfig(appScopes: [], dataDirectory: dir))
    offEngine.setItems(fixtureItems())
    check(offEngine.search("", limit: 9).isEmpty, "Vorschläge aus -> leere Eingabe ohne Treffer")

    ConfigStore(directory: dir).update { $0.learning.suggestWhenEmpty = true }
    let e = SearchEngine(config: EngineConfig(appScopes: [], dataDirectory: dir))
    e.setItems(fixtureItems())
    let ids = e.search("", limit: 20).map(\.item.id)
    check(ids == [safari, a, mail, b], "Reihenfolge nach Frecency mit Zerfall (\(ids.map { ($0 as NSString).lastPathComponent }))")
    check(!ids.contains(gone) && !ids.contains("/nicht/vorhanden.txt"), "gelöschte Datei fehlt")
    check(!ids.contains { $0.hasPrefix("pass:") || $0.hasPrefix("clip") }, "Passwort und Verlauf nie in Vorschlägen")
    let kinds = e.search("", limit: 20).map(\.item.kind)
    check(kinds == [.application, .file, .application, .file], "Vorschläge sind normale App- und Datei-Treffer")

    // Asynchron (Tippen und wieder leeren) liefert dieselbe Liste
    let u = Updates()
    _ = e.searchAsync("", limit: 9) { u.add($0) }
    check(u.list.first?.map(\.item.id) == ids, "searchAsync mit leerer Eingabe liefert die Vorschläge")
    check(e.search("saf", limit: 9).first?.item.id == safari, "Tippen ersetzt die Vorschläge durch normale Suche")

    // Anzahl begrenzt
    ConfigStore(directory: dir).update { $0.learning.suggestionCount = 2 }
    check(waitFor { e.search("", limit: 9).map(\.item.id) == [safari, a] }, "Anzahl begrenzt (2)")
    ConfigStore(directory: dir).update { $0.learning.suggestionCount = 5 }

    // Lernen ändert die Reihenfolge sofort (Cache)
    for _ in 0..<30 { e.recordSelection(query: "", itemID: b) }
    check(e.search("", limit: 9).first?.item.id == b, "Lernen aktualisiert den Cache")

    // Ausschluss und App nicht mehr im Index
    ConfigStore(directory: dir).update { $0.exclusions.paths = [files.path] }
    check(waitFor { !e.search("", limit: 9).contains { $0.item.kind == .file } }, "ausgeschlossener Ordner fehlt")
    ConfigStore(directory: dir).update { $0.exclusions.paths = [] }
    e.setItems(fixtureItems().filter { $0.id != safari })
    check(!e.search("", limit: 9).contains { $0.item.id == safari }, "App nicht im Index fehlt")

    // Lernen aus -> leer
    ConfigStore(directory: dir).update { $0.learning.enabled = false }
    check(waitFor { e.search("", limit: 9).isEmpty }, "Lernen aus -> keine Vorschläge")
    e.flush()
    try? fm.removeItem(at: dir)
}
