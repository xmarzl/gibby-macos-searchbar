import Foundation
import GibbyCore

// Selbsttests Phase 5: exaktes open/find, Pfade in open/find, Lesezeichen, Gelerntes (Tabelle, forget,
// Speicherdauer, Größe), gibby-Ausschluss, SSH-Anmeldung und Schlüsselbund. Nur Beispieladressen.

/// Schreibt eine knowledge.json mit `n` Einträgen (Pfad-IDs), `age` Sekunden alt.
private func writeKnowledge(_ dir: URL, _ entries: [(id: String, age: Double)]) {
    let now = Date().timeIntervalSince1970
    var frecency: [String: [String: Double]] = [:]
    var latch: [String: [String: Any]] = [:]
    for (i, e) in entries.enumerated() {
        frecency[e.id] = ["value": 1, "updated": now - e.age]
        latch["q\(i)"] = ["id": e.id, "updated": now - e.age]
    }
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let data = try? JSONSerialization.data(withJSONObject: ["frecency": frecency, "latch": latch])
    try? data?.write(to: dir.appendingPathComponent("knowledge.json"))
}

/// Datei-Update von `searchAsync` (zweites Update), leer bei Timeout.
private func fileHits(_ e: SearchEngine, _ q: String, limit: Int = 9) -> [SearchResult] {
    let u = Updates()
    _ = e.searchAsync(q, limit: limit) { u.add($0) }
    return u.done.wait(timeout: .now() + 2) == .success ? u.list[1] : []
}

@MainActor func runCorePhase5() {
    print("== core (Phase 5)")
    let fm = FileManager.default

    // Exaktes open/find: kein Keyword-Treffer, kein Fallback; Präfix bleibt Keyword-Treffer
    let (e, eDir) = engine { _ in }
    for kw in ["open", "find"] {
        let r = e.search(kw, limit: 9)
        check(!r.contains { $0.item.kind == .keyword || $0.item.kind == .fallbackWebSearch },
              "\(kw) exakt -> kein Keyword-Treffer, kein Fallback (\(r.map(\.item.title)))")
    }
    let u = Updates()
    _ = e.searchAsync("open", limit: 9) { u.add($0) }
    let ok = u.done.wait(timeout: .now() + 3) == .success
    check(ok && !u.list[1].isEmpty && u.list[1].allSatisfy { $0.item.kind == .file },
          "open exakt asynchron -> nur Datei-Vorschläge (\(ok ? u.list[1].count : -1))")
    check(e.search("ope", limit: 9).contains { $0.item.action == .autocomplete("open ") }, "ope -> Keyword-Treffer bleibt")
    check(e.search("in", limit: 9).contains { $0.item.action == .autocomplete("in ") }, "in exakt -> Keyword-Treffer bleibt (keine Vorschläge)")

    // Pfade: Ordnerinhalt mit Präfixfilter, Ordner vervollständigen per Tab, Enter öffnet/zeigt
    let tmp = tempDir()
    for d in ["Alpha", "Beta", ".hidden"] { try? fm.createDirectory(at: tmp.appendingPathComponent(d), withIntermediateDirectories: true) }
    try? Data("x".utf8).write(to: tmp.appendingPathComponent("alpha.txt"))
    makeApp(tmp, "Alpha Tool", "test.alpha")
    let root = tmp.path
    check(e.route("open \(root)/al") == .files(.open, "\(root)/al") && e.route(" ~/") == .files(.open, "~/"), "Route Pfad-Eingabe")
    let al = fileHits(e, "open \(root)/al")
    let alpha = al.first { $0.item.title == "Alpha" }?.item
    check(al.map(\.item.title) == ["Alpha", "Alpha Tool.app", "alpha.txt"], "open <tmp>/al -> Präfixfilter (\(al.map(\.item.title)))")
    check(alpha?.autocomplete == "open \(root)/Alpha/" && alpha?.action == .openFile(path: root + "/Alpha"),
          "Ordner: Tab -> \"open <tmp>/Alpha/\", Enter öffnet")
    check(al.filter { $0.item.title != "Alpha" }.allSatisfy { $0.item.autocomplete == nil }, "Datei und .app ohne Vervollständigung")
    let all = fileHits(e, "find \(root)/")
    check(all.count == 4 && !all.contains { $0.item.title == ".hidden" }
          && all.first { $0.item.title == "Beta" }?.item.action == .revealFile(path: root + "/Beta")
          && all.first { $0.item.title == "Beta" }?.item.autocomplete == "find \(root)/Beta/",
          "find <tmp>/ -> Inhalt ohne versteckte, Enter zeigt im Finder (\(all.map(\.item.title)))")
    check(fileHits(e, "open \(root)/.h").map(\.item.title) == [".hidden"], "Punkt-Präfix zeigt versteckte")
    let home = fileHits(e, "open ~/", limit: 50)
    check(!home.isEmpty && home.contains { $0.item.autocomplete?.hasPrefix("open ~/") == true && $0.item.autocomplete?.hasSuffix("/") == true },
          "open ~/ listet Ordner mit Tilde (\(home.count))")
    check(fileHits(e, "open ~/gibby-gibt-es-nicht/").isEmpty, "unbekannter Ordner -> keine Treffer")
    check(e.search("open \(root)/", limit: 9).isEmpty, "Pfad-Eingabe nie synchron (Ordner nur auf der Datei-Queue)")
    // Symlink auf Ordner gilt als Ordner, /var und /tmp sind selbst Symlinks
    try? fm.createSymbolicLink(atPath: root + "/Link", withDestinationPath: root + "/Alpha")
    let link = fileHits(e, "open \(root)/li").first?.item
    check(link?.title == "Link" && link?.autocomplete == "open \(root)/Link/", "Symlink auf Ordner -> Vervollständigung")
    check(fileHits(e, "open /tm").contains { $0.item.title == "tmp" && $0.item.autocomplete == "open /tmp/" }, "/tmp gilt als Ordner")
    // Großer Ordner: höchstens 500 Namen gelesen, Ergebnis <= limit, schnell
    let big = tmp.appendingPathComponent("Big")
    try? fm.createDirectory(at: big, withIntermediateDirectories: true)
    for i in 0..<700 { fm.createFile(atPath: big.path + "/f\(i)", contents: nil) }
    let clock = ContinuousClock(), t0 = clock.now
    let many = fileHits(e, "open \(big.path)/f")
    check(many.count == 9 && clock.now - t0 < .milliseconds(300), "Ordner mit 700 Dateien -> 9 Treffer in \(clock.now - t0)")
    let (ex, exDir) = engine { $0.exclusions.paths = [root + "/Beta"] }
    check(!fileHits(ex, "open \(root)/").contains { $0.item.title == "Beta" }, "Pfad-Eingabe beachtet Ausschlüsse")
    try? fm.removeItem(at: exDir)
    try? fm.removeItem(at: tmp)
    try? fm.removeItem(at: eDir)

    // Lesezeichen: Einträge ohne {query} eigene Funktion, Websuche nur mit {query}
    let bm = WebSearch(id: "bm", keyword: "bm", title: "Beispiel", url: "https://example.org/")
    check(bm.isBookmark && !WebSearch.defaults.contains(where: \.isBookmark), "isBookmark nur ohne {query}")
    var c = GibbyConfig()
    c.webSearches.append(bm)
    let f = FeatureInfo.features(c)
    let web = f.first { $0.id == "websearch" }, marks = f.first { $0.id == "bookmarks" }
    check(web.map { !$0.keywords.contains("bm") && $0.keywords.contains("wiki") } == true
          && marks?.keywords == ["bm"] && marks?.settingsPage == "bookmarks" && marks?.title == "Lesezeichen",
          "FeatureInfo: bookmarks eigene Karte, websearch ohne Lesezeichen")
    let (b1, b1Dir) = engine { $0.webSearches.append(bm); $0.setEnabled(feature: "websearch", false) }
    check(firstAction(b1, "bm") == .openURL("https://example.org/") && b1.route("wiki x") == .standard("wiki x"),
          "Websuche aus -> Lesezeichen wirkt weiter")
    try? fm.removeItem(at: b1Dir)
    let (b2, b2Dir) = engine { $0.webSearches.append(bm); $0.setEnabled(feature: "bookmarks", false) }
    check(!b2.search("bm", limit: 9).contains { $0.item.id == "web:bm" } && b2.route("wiki x") != .standard("wiki x")
          && !b2.search("?", limit: 100).contains { $0.item.action == .autocomplete("bm ") },
          "Lesezeichen aus -> bm fehlt, Websuche wirkt")
    try? fm.removeItem(at: b2Dir)

    // Gelerntes: Tabelle, Zähler, Eingaben, forget, Persistenz
    let safari = "/Applications/Safari.app", chrome = "/Applications/Google Chrome.app"
    let (l, lDir) = engine { _ in }
    l.recordSelection(query: "saf", itemID: safari)
    l.recordSelection(query: "sa", itemID: safari)
    l.recordSelection(query: "c", itemID: chrome)
    let entries = l.learnedEntries()
    let s = entries.first { $0.id == safari }
    check(entries.count == 2 && s?.title == "Safari" && s?.count == 2 && s?.queries == ["sa", "saf"],
          "learnedEntries: Titel, Anzahl, Eingaben (\(entries.map { "\($0.title) \($0.count) \($0.queries)" }))")
    check(entries.first?.id == chrome && abs((entries.first?.lastUsed.timeIntervalSinceNow ?? -99)) < 5, "zuletzt benutzt zuerst")
    l.forget(itemID: chrome)
    check(!l.learnedEntries().contains { $0.id == chrome } && l.knowledgeCounts == (1, 2), "forget entfernt Eintrag und Latch (\(l.knowledgeCounts))")
    l.flush()
    let l2 = SearchEngine(config: EngineConfig(appScopes: [], dataDirectory: lDir))
    check(l2.learnedEntries().map(\.id) == [safari] && l2.learnedEntries().first?.title == "Safari",
          "forget persistiert, Titel ohne Index aus dem Pfad")
    l2.resetKnowledge()
    check(l2.learnedEntries().isEmpty, "resetKnowledge leert die Tabelle")
    try? fm.removeItem(at: lDir)
    let (off, offDir) = engine { $0.learning.enabled = false }
    off.recordSelection(query: "saf", itemID: safari)
    check(off.knowledgeCounts == (0, 0), "Lernen aus -> nichts aufgezeichnet")
    try? fm.removeItem(at: offDir)

    // Speicherdauer: alte Einträge fallen beim Laden weg, alte Dateien ohne count zählen 1
    let rDir = tempDir()
    ConfigStore(directory: rDir).update { $0.learning.retentionDays = 30 }
    writeKnowledge(rDir, [("/alt", 40 * 86400), ("/neu", 86400)])
    let r = SearchEngine(config: EngineConfig(appScopes: [], dataDirectory: rDir))
    check(r.learnedEntries().map(\.id) == ["/neu"] && r.learnedEntries().first?.count == 1 && r.knowledgeCounts == (1, 1),
          "Speicherdauer 30 Tage: 40 Tage alter Eintrag entfernt (\(r.learnedEntries().map(\.id)))")
    try? fm.removeItem(at: rDir)

    // Geänderte Speicherdauer wirkt sofort: kürzen und speichern
    let cDir = tempDir()
    ConfigStore(directory: cDir).update { $0.learning.retentionDays = 180 }
    writeKnowledge(cDir, [("/alt", 40 * 86400), ("/neu", 86400)])
    let ce = SearchEngine(config: EngineConfig(appScopes: [], dataDirectory: cDir))
    let had = ce.knowledgeCounts.frecency
    ConfigStore(directory: cDir).update { $0.learning.retentionDays = 30 }
    let pruned = waitFor { ce.knowledgeCounts.frecency == 1 }
    ce.flush()
    let saved = (try? Data(contentsOf: cDir.appendingPathComponent("knowledge.json")))
        .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }?["frecency"] as? [String: Any]
    check(had == 2 && pruned && saved.map { Set($0.keys) } == ["/neu"], "learning geändert -> sofort gekürzt und gespeichert")
    try? fm.removeItem(at: cDir)

    // Größenlimit: 1 MB, ältere Einträge zuerst entfernt, gespeicherte Datei <= 1 MB
    let gDir = tempDir()
    ConfigStore(directory: gDir).update { $0.learning.maxSizeMB = 1 }
    let pad = String(repeating: "x", count: 200)
    writeKnowledge(gDir, (0..<6000).map { ("/g/\(pad)/\($0)", Double($0)) })
    let before = (try? fm.attributesOfItem(atPath: gDir.appendingPathComponent("knowledge.json").path)[.size] as? Int) ?? 0
    let g = SearchEngine(config: EngineConfig(appScopes: [], dataDirectory: gDir))
    g.setItems(fixtureItems())
    let kept = g.learnedEntries()
    g.recordSelection(query: "saf", itemID: safari)
    g.flush()
    let after = (try? fm.attributesOfItem(atPath: gDir.appendingPathComponent("knowledge.json").path)[.size] as? Int) ?? 0
    check(before > 1_000_000 && after <= 1_000_000 && after > 0 && !kept.isEmpty && kept.count < 6000
          && kept.contains { $0.id == "/g/\(pad)/0" } && !kept.contains { $0.id == "/g/\(pad)/5999" },
          "Größenlimit 1 MB: \(before) -> \(after) Bytes, neueste behalten (\(kept.count) von 6000)")
    try? fm.removeItem(at: gDir)
}

@MainActor func runConfigPhase5() {
    print("== config (Phase 5)")
    let fm = FileManager.default

    // gibby steht standardmäßig in den App-Ausschlüssen, entfernbar
    check(GibbyConfig().exclusions.apps == ["local.gibby"], "Default-Ausschluss local.gibby")
    let p = tempDir()
    try? fm.createDirectory(at: p, withIntermediateDirectories: true)
    try? Data(#"{"exclusions":{"paths":["~/x"]},"learning":{"maxSizeMB":5},"sshHosts":[{"host":"a.example.com"}]}"#.utf8)
        .write(to: p.appendingPathComponent("config.json"))
    let pc = ConfigStore(directory: p).config
    check(pc.exclusions.apps == ["local.gibby"] && pc.exclusions.paths == ["~/x"], "Teil-Config ohne apps -> local.gibby")
    check(pc.learning == LearningConfig(enabled: true, retentionDays: 180, maxSizeMB: 5), "Teil-Config learning mit Defaults")
    check(pc.sshHosts.first?.auth == .key, "SSH-Host ohne auth -> .key")
    try? fm.removeItem(at: p)
    // Migration 0.3.0: leere App-Ausschlüsse bekommen einmalig gibby, danach bleibt das Entfernen
    let m = tempDir()
    try? fm.createDirectory(at: m, withIntermediateDirectories: true)
    try? Data(#"{"exclusions":{"apps":[],"paths":[]}}"#.utf8).write(to: m.appendingPathComponent("config.json"))
    let ms = ConfigStore(directory: m)
    check(ms.config.exclusions.apps == ["local.gibby"] && ms.config.migrations.contains("gibbyExcluded"),
          "Migration 0.3.0: apps [] -> local.gibby")
    ms.update { $0.exclusions.apps = [] }
    check(ConfigStore(directory: m).config.exclusions.apps.isEmpty, "nach Migration entfernt -> bleibt entfernt")
    try? fm.removeItem(at: m)
    check(GibbyConfig().migrations == GibbyConfig.allMigrations, "neue Config: Migrationen erledigt")
    // Migration quit -> kill: nur wenn noch "quit", einmalig; eigene Keywords bleiben
    func decoded(_ json: String) -> GibbyConfig? { try? JSONDecoder().decode(GibbyConfig.self, from: Data(json.utf8)) }
    let q1 = decoded(#"{"system":{"quit":{"keyword":"quit","enabled":true,"confirm":false}}}"#)
    check(q1?.system[.quit]?.keyword == "kill" && q1?.migrations.contains("quitKill") == true, "Migration quit -> kill")
    let q2 = decoded(#"{"system":{"quit":{"keyword":"weg","enabled":true,"confirm":false}}}"#)
    check(q2?.system[.quit]?.keyword == "weg", "Migration quit -> kill: eigenes Keyword bleibt")
    let q3 = decoded(#"{"migrations":["gibbyExcluded","quitKill"],"system":{"quit":{"keyword":"quit","enabled":true,"confirm":false}}}"#)
    check(q3?.system[.quit]?.keyword == "quit", "nach Migration zurück auf quit -> bleibt quit")
    check(decoded("{}")?.system[.quit]?.keyword == "kill", "alte Config ohne system -> kill")

    let d = tempDir()
    let store = ConfigStore(directory: d)
    store.update {
        $0.exclusions.apps = []
        $0.learning = LearningConfig(enabled: false, retentionDays: 7, maxSizeMB: 2)
        $0.sshHosts = [SSHHost(id: "pw", name: "PW", host: "pw.example.com", auth: .password)]
    }
    let back = ConfigStore(directory: d).config
    check(back.exclusions.apps.isEmpty && back.learning.retentionDays == 7 && !back.learning.enabled
          && back.sshHosts.first?.auth == .password && back == store.config, "Roundtrip: gibby entfernt, learning, auth")
    try? fm.removeItem(at: d)
    let dl = LearningConfig()
    check(dl.enabled && dl.retentionDays == 180 && dl.maxSizeMB == 50, "LearningConfig-Defaults")
}
