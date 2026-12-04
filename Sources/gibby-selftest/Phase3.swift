import Foundation
import GibbyCore

// Selbsttests Phase 3: Keywords als Treffer, open-Vorschläge, wiki, Fallback-Reihenfolge, kein Selbsttreffer, Favicon-Host.

@MainActor func runCorePhase3() {
    print("== core (Phase 3)")
    let cfg = tempConfig()
    let engine = SearchEngine(config: cfg)
    engine.setItems(fixtureItems())
    func ids(_ q: String, _ n: Int) -> [String] { engine.search(q, limit: 9).prefix(n).map(\.item.id) }

    // Keywords per Präfix/Tippfehler
    let tras = engine.search("tras", limit: 9).first?.item
    check(tras?.action == .system(.showTrash, target: nil) && tras?.subtitle == "trash", "tras -> trash Platz 1 (\(ids("tras", 3)))")
    check(engine.search("ope", limit: 9).prefix(3).contains { $0.item.action == .autocomplete("open ") },
          "ope -> open in Top 3 (\(ids("ope", 3)))")
    check(engine.search("trsh", limit: 9).first?.item.action == .system(.showTrash, target: nil), "trsh -> trash (Tippfehler)")
    check(firstAction(engine, "gib") == .openSettings(page: nil), "gib -> gibby-Einstellungen")
    check(firstAction(engine, "emptytrash") == .system(.emptyTrash, target: nil)
          && engine.search("emptytrash", limit: 9).first?.item.confirm == true, "emptytrash -> mit Bestätigung")
    check(top(engine, "saf") == "Safari" && top(engine, "sys") == "System Settings", "Apps bleiben vorn (saf, sys)")

    // wiki allein -> Wikipedia
    let wiki = engine.search("wiki", limit: 9).first?.item
    check(wiki?.title == "Wikipedia" && wiki?.action == .autocomplete("wiki "), "wiki -> Wikipedia Platz 1 (\(wiki?.title ?? "-"))")

    // Fallback-Reihenfolge und Favicon-Host
    let fb = engine.search("qqxzzv", limit: 9)
    // Phase 4: einziger Fallback ist die Standardsuchmaschine
    check(fb.map(\.item.id) == ["fallback:ddg"], "Fallback nur Standardsuchmaschine (\(fb.map(\.item.id)))")
    check(fb.map(\.item.icon) == [.web(host: "duckduckgo.com")], "Fallback-Icon web(host)")
    check(engine.search("wiki x", limit: 9).first?.item.icon == .web(host: "de.wikipedia.org"), "Websuche-Icon web(host)")
    check(wiki?.icon == .web(host: "de.wikipedia.org"), "wiki-Treffer-Icon web(host)")
    check(engine.search("example.org", limit: 9).first { $0.item.kind == .url }?.item.icon == .web(host: "example.org"), "URL-Icon web(host)")
    check(firstAction(engine, "duck x") == .openURL("https://duckduckgo.com/?q=x"), "duck x -> DuckDuckGo-URL (Phase 4: Keyword duck)")

    // open ohne Anfrage: Frecency-Dateien sofort, zuletzt benutzte Dateien asynchron
    let cwd = FileManager.default.currentDirectoryPath
    engine.recordSelection(query: "gibby", itemID: cwd)
    engine.flush()
    let open = engine.search("open", limit: 9)
    // Phase 5: exaktes open ohne Keyword-Treffer, direkt die Vorschläge
    check(!open.contains { $0.item.kind == .keyword } && open.contains { $0.item.action == .openFile(path: cwd) },
          "open -> kein Keyword-Treffer, genutzter Ordner (\(open.count))")
    check(engine.search("find", limit: 9).contains { $0.item.action == .revealFile(path: cwd) }, "find -> genutzter Ordner im Finder")
    let fresh = SearchEngine(config: tempConfig())
    let u = Updates()
    let clock = ContinuousClock()
    let start = clock.now
    _ = fresh.searchAsync("open", limit: 9) { u.add($0) }
    let ok = u.done.wait(timeout: .now() + 3) == .success
    let files = ok ? u.list[1].filter { $0.item.kind == .file } : []
    check(ok && !files.isEmpty && !u.list[1].contains { $0.item.kind == .keyword },
          "open ohne Query >= 1 Datei-Vorschlag (\(files.count) in \(clock.now - start))")
    let u2 = Updates()
    _ = fresh.searchAsync("open ", limit: 9) { u2.add($0) }
    check(u2.done.wait(timeout: .now() + 3) == .success && u2.list[1].contains { $0.item.kind == .file }, "open + Leerzeichen -> Vorschläge")
    let find = engine.search("find", limit: 9)
    let findMy = find.firstIndex { $0.item.title == "FindMy" }, firstFile = find.firstIndex { $0.item.kind == .file }
    check(!find.contains { $0.item.kind == .keyword } && findMy != nil && firstFile != nil && findMy! < firstFile!,
          "find -> kein Keyword-Treffer, App FindMy vor Dateien (\(find.map(\.item.title)))")
    try? FileManager.default.removeItem(at: cfg.dataDirectory)

    // Runde 2: Websuche exakt unter gleichnamiger App, Keyword-Präfix unter App-Präfix
    check(top(engine, "maps") == "Maps" && engine.search("maps", limit: 9).dropFirst().first?.item.action == .autocomplete("maps "),
          "maps -> App Maps Platz 1, Websuche danach")
    check(top(engine, "wiki") == "Wikipedia", "wiki bleibt Wikipedia Platz 1")
    check(top(engine, "sl") == "Slack", "sl -> Slack Platz 1 (\(ids("sl", 3)))")
    for q in ["s", "sl", "l", "lo"] {
        let r = engine.search(q, limit: 50)
        let lastAppPrefix = r.lastIndex { $0.item.kind == .application && $0.item.title.lowercased().hasPrefix(q) } ?? -1
        let firstKeyword = r.firstIndex { $0.item.kind == .system || $0.item.kind == .keyword } ?? Int.max
        check(firstKeyword > lastAppPrefix, "\(q): Systembefehle unter App-Präfixtreffern")
    }
    check(top(engine, "trash") == "Papierkorb öffnen" && firstAction(engine, "lock") == .system(.lock, target: nil),
          "exakt trash/lock bleibt oben")

    // Kein Selbsttreffer: Bundle local.gibby wird nicht indexiert
    let apps = tempDir()
    for (name, id) in [("gibby", "local.gibby"), ("Other", "test.other")] {
        let contents = apps.appendingPathComponent("\(name).app/Contents")
        try? FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        (["CFBundleIdentifier": id, "CFBundleName": name] as NSDictionary).write(to: contents.appendingPathComponent("Info.plist"), atomically: true)
    }
    let scanned = AppScanner.scan(scopes: [apps.path]).map(\.title)
    let self_ = SearchEngine(config: EngineConfig(appScopes: [apps.path], dataDirectory: tempDir()))
    self_.reindexApplications()
    check(scanned == ["Other"] && !self_.search("gibby", limit: 9).contains { $0.item.kind == .application },
          "kein Treffer mit Bundle local.gibby (\(scanned))")
    try? FileManager.default.removeItem(at: apps)
}
