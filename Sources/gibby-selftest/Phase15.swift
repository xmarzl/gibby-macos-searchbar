import Foundation
import GibbyCore
import os

// Selbsttests Phase 15: große Schrift, Wörterbuch (`define`), Suchverlauf.
// Wörterbuch über eine Fake-Abfrage, Daten erfunden; nur der Smoke-Test fragt die echten lokalen Wörterbücher.

@MainActor func runCorePhase15() {
    print("== core (Phase 15)")
    runLargeType()
    runDictionary()
    runHistory()
}

/// Große Schrift: Text je Treffer, nie für Passwörter, Universal Action „Groß anzeigen“.
@MainActor private func runLargeType() {
    let d = GibbyConfig()
    check(d.isEnabled(feature: "largetype"), "Große Schrift: Standard an")
    let tile = FeatureInfo.overview(d, workflows: []).first { $0.id == "largetype" }
    check(tile?.enabled == true && tile?.canDisable == true && tile?.keywords == ["⌘L"]
          && SettingsPage.all.map(\.id).contains(tile?.settingsPage ?? "-"), "Übersicht: Kachel Große Schrift (an) mit Seite")

    let (e, dir) = engine {
        $0.snippets.items = [Snippet(id: "s1", name: "Gruß", keyword: "mfg", text: "Viele Grüße\nAnna")]
        $0.clipboard.enabled = true
        $0.contacts.enabled = true
    }
    let calc = e.search("15*3", limit: 9).first!.item
    check(e.largeText(for: calc) == "45", "Rechner: Ergebnis groß (\(e.largeText(for: calc) ?? "-"))")
    check(e.largeText(for: e.search("mfg", limit: 9).first!.item) == "Viele Grüße\nAnna", "Snippet: voller Text mit Umbruch")
    e.clipboard.record(.text("  Kopierter Text\nzweite Zeile "), app: nil, config: ConfigStore(directory: dir).config.clipboard)
    let clip = e.search("clip ", limit: 9).first { $0.item.kind == .clipboard }?.item
    check(clip.flatMap(e.largeText(for:)) == "Kopierter Text\nzweite Zeile", "Verlauf: Text, außen ohne Leerraum")
    e.contacts.reload(from: FakeContacts())
    _ = waitFor { e.contacts.count == 3 }
    let anna = e.search("anna", limit: 9).first { $0.item.kind == .contact }?.item
    check(anna.flatMap(e.largeText(for:)) == "Anna Beispiel\n+49 (0)170 1234567", "Kontakt: Name und Telefonnummer")
    check(e.largeText(for: e.search("safari", limit: 9).first!.item) == "Safari", "App: Titel")

    // Nie für Passwörter: Treffer, Entsperrzeile, Statuszeile, Objekt Passwort
    let pass = SearchItem(id: "pass:bitwarden:u1", kind: .password, title: "Bank", subtitle: "", path: nil, argument: "u1",
                          action: .password(.bitwarden, id: "u1"), icon: .password(.bitwarden))
    let unlock = SearchItem(id: "pass:unlock:bitwarden", kind: .password, title: "Bitwarden entsperren", subtitle: "", path: nil,
                            argument: "", action: .passwordUnlock(.bitwarden), icon: .password(.bitwarden))
    let loading = SearchItem(id: "pass:loading:bitwarden", kind: .password, title: "Lade …", subtitle: "", path: nil,
                             argument: "pass ", action: .autocomplete("pass "), icon: .password(.bitwarden))
    let secret = PasswordItem(provider: .bitwarden, id: "u1", title: "Bank", username: "anna")
    check([pass, unlock, loading].allSatisfy { e.largeText(for: $0) == nil && LargeType.text(for: $0, subject: nil) == nil }
          && LargeType.text(for: calc, subject: .password(secret)) == nil, "Passwort-Treffer: nie große Schrift")
    check(e.actionList(for: pass) == nil, "Passwort ohne Liste: keine Aktionsliste")

    // Kürzen, Leerer Text
    let long = String(repeating: "x", count: LargeType.maxLength + 50)
    let snip = e.search("mfg", limit: 9).first!.item
    let big = LargeType.text(for: snip, subject: .text(long))
    check(big?.count == LargeType.maxLength + 1 && big?.hasSuffix("…") == true, "Langer Text gekürzt mit …")
    let blank = SearchItem(id: "x", kind: .snippet, title: "  ", subtitle: "", path: nil, argument: "x")
    check(LargeType.text(for: blank, subject: .text(" \n ")) == nil && LargeType.text(for: blank, subject: nil) == nil,
          "Leerer Text oder Titel: kein Overlay")

    // Universal Action „Groß anzeigen“: vor den Workflows, bestehende Liste unverändert
    let wf = Workflow(id: "arg", name: "Mit Argument", keyword: "mitarg", argument: .required, script: "echo $1\n")
    e.workflows.save(wf)
    let kinds = e.actionList(for: calc)?.actions.map(\.kind) ?? []
    check(kinds.suffix(2) == [.largeType("45"), .workflow("arg")], "Aktionsliste: Groß anzeigen vor den Workflows (\(kinds))")
    check(e.actions(for: calc)?.actions.contains { $0.kind == .largeType("45") } == false, "actions(for:) bleibt ohne große Schrift")
    check(e.actionList(for: calc)?.actions.first { $0.kind == .largeType("45") }?.title == "Groß anzeigen", "Aktionstitel de")
    let contactKinds = anna.flatMap { e.actionList(for: $0) }?.actions.map(\.kind) ?? []
    check(contactKinds.contains(.largeType("Anna Beispiel\n+49 (0)170 1234567")), "Kontakt: Groß anzeigen mit Nummer")

    // Funktion aus: kein Text, keine Aktion
    ConfigStore(directory: dir).update { $0.setEnabled(feature: "largetype", false) }
    check(waitFor { e.largeText(for: calc) == nil }, "Große Schrift aus -> kein Text")
    check(e.actionList(for: calc)?.actions.contains { if case .largeType = $0.kind { true } else { false } } == false,
          "Große Schrift aus -> keine Aktion")
    try? FileManager.default.removeItem(at: dir)
}

/// Wörterbuch: Routing, Debounce auf eigener Queue, Treffer, URL-Escaping, Aktionen.
@MainActor private func runDictionary() {
    let d = GibbyConfig()
    check(d.dictionary.enabled && d.dictionary.keyword == "define" && d.isEnabled(feature: "dictionary"), "Wörterbuch: Standard an, Keyword define")
    let old = try? JSONDecoder().decode(GibbyConfig.self, from: Data(#"{"hotkey":"option+space"}"#.utf8))
    check(old?.dictionary.enabled == true && old?.dictionary.keyword == "define", "Wörterbuch: Config ohne Feld -> Standard")
    let tile = FeatureInfo.overview(d, workflows: []).first { $0.id == "dictionary" }
    check(tile?.keywords == ["define"] && tile?.settingsPage == "dictionary" && SettingsPage.all.map(\.id).contains("dictionary"),
          "Übersicht: Kachel Wörterbuch mit eigener Seite")
    check(FeatureInfo.overview(d, workflows: []).suffix(2).map(\.id) == ["contacts", "music"], "Übersicht: Reihenfolge am Ende unverändert")

    // URL und Kurzfassung
    check(Definitions.url("haus") == "dict://haus" && Definitions.url("ice cream") == "dict://ice%20cream"
          && Definitions.url("Größe") == "dict://Gr%C3%B6%C3%9Fe" && Definitions.url("a/b?c#d&e:f") == "dict://a%2Fb%3Fc%23d%26e%3Af",
          "dict://-URL: Leerzeichen, Umlaute, / ? # & : kodiert")
    check(Definitions.summary("Haus | haus |\n\n das   Gebäude") == "Haus | haus | das Gebäude", "Kurzfassung: eine Zeile")
    let s = Definitions.summary(String(repeating: "Wort ", count: 100), max: 20)
    check(s.count == 21 && s.hasSuffix("…"), "Kurzfassung: gekürzt mit …")
    check(Definitions.lookup("") == nil && Definitions.lookup("   ") == nil && Definitions.lookup(String(repeating: "a", count: 101)) == nil,
          "Echte Abfrage: leer und überlang -> nil ohne Abfrage")
    check(Definitions.lookup("qqxzzvqqk") == nil, "Echte Abfrage: Unsinnswort -> nil")

    // Ohne Abfrage (App setzt sie) kein Keyword
    let (plain, plainDir) = engine { _ in }
    check(plain.route("define haus") == .standard("define haus") && !plain.search("?", limit: 100).contains { $0.item.title == "define" },
          "ohne Wörterbuch-Abfrage: kein Keyword")

    let calls = OSAllocatedUnfairLock<[String]>(initialState: [])
    let onMain = OSAllocatedUnfairLock(initialState: false)
    let fake: @Sendable (String) -> String? = { w in
        calls.withLock { $0.append(w) }
        if Thread.isMainThread { onMain.withLock { $0 = true } }
        return w == "haus" ? "Haus | haus |\nGebäude, das Menschen zum Wohnen dient" : nil
    }
    let (e, dir) = engine { _ in }
    e.dictionary = fake
    check(e.route("define haus") == .dictionary("haus") && e.route("DEFINE Haus") == .dictionary("Haus") && e.route("define ") == .dictionary("")
          && e.route("define") == .standard("define"), "Router: define <wort> -> Wörterbuch")
    check(e.search("define", limit: 9).first?.item.action == .autocomplete("define "), "define allein: vervollständigt")
    check(e.search("? def", limit: 50).contains { $0.item.title == "define" } && e.keywordConflict("define", ignoring: nil) == "Wörterbuch",
          "Hilfe listet define, Workflow-Keyword belegt")
    check(e.search("define ", limit: 9).isEmpty && calls.withLock { $0 }.isEmpty, "ohne Wort: keine Zeile, keine Abfrage")

    func run(_ query: String) -> [[SearchResult]] {
        let u = Updates()
        _ = e.searchAsync(query, limit: 9) { u.add($0) }
        _ = waitFor { u.list.count >= 2 }
        return u.list
    }
    let updates = run("define haus")
    check(updates.first?.map(\.item.id) == ["define:loading"], "erst „Suche …“ (\(updates.first?.map(\.item.id) ?? []))")
    let hit = updates.last?.first?.item
    check(hit?.kind == .dictionary && hit?.title == "haus" && hit?.subtitle == "Haus | haus | Gebäude, das Menschen zum Wohnen dient"
          && hit?.argument == "Haus | haus |\nGebäude, das Menschen zum Wohnen dient" && hit?.action == .openURL("dict://haus")
          && hit?.icon == .app(bundleID: "com.apple.Dictionary"), "Treffer: Wort, gekürzte Definition, Enter öffnet dict://")
    check(!onMain.withLock { $0 } && calls.withLock { $0 } == ["haus"], "Abfrage nie auf dem Hauptthread, einmal")
    _ = e.searchAsync("define haus", limit: 9) { _ in }
    Thread.sleep(forTimeInterval: 0.3)
    check(e.search("define haus", limit: 9).first?.item.id == "define:haus" && calls.withLock { $0.count } == 1,
          "gleiche Eingabe: aus dem Speicher, keine neue Abfrage")
    check(run("define xyz").last?.map(\.item.id) == ["define:none"], "kein Eintrag: eine Zeile")

    // Debounce: schnelle Eingaben -> nur die letzte fragt
    calls.withLock { $0 = [] }
    for q in ["define h", "define ha", "define hau"] { _ = e.searchAsync(q, limit: 9) { _ in } }
    _ = waitFor { calls.withLock { !$0.isEmpty } }
    Thread.sleep(forTimeInterval: 0.3)
    check(calls.withLock { $0 } == ["hau"], "Debounce: nur die letzte Eingabe fragt (\(calls.withLock { $0 }))")

    // Kopieren, Universal Actions, große Schrift: die volle Definition
    if let hit {
        check(e.actions(for: hit)?.subject == .text(hit.argument) && e.actions(for: hit)?.actions.first?.kind == .copy,
              "Aktionen: Objekt ist die Definition, Kopieren zuerst")
        check(e.largeText(for: hit) == hit.argument, "Cmd+L: Definition groß")
    }
    let none = run("define xyz").last?.first?.item
    check(none.map { e.actions(for: $0) == nil } == true, "Zeile ohne Eintrag: keine Aktionen")

    // Nie im Standardmodus, Keyword konfigurierbar, abschaltbar
    calls.withLock { $0 = [] }
    _ = e.search("haus", limit: 9)
    check(calls.withLock { $0 }.isEmpty && !e.search("haus", limit: 9).contains { $0.item.kind == .dictionary }, "Standardmodus fragt nie")
    ConfigStore(directory: dir).update { $0.dictionary.keyword = "wb" }
    check(waitFor { e.route("wb haus") == .dictionary("haus") } && e.route("define haus") != .dictionary("haus"), "Keyword konfigurierbar")
    ConfigStore(directory: dir).update { $0.setEnabled(feature: "dictionary", false) }
    check(waitFor { e.route("wb haus") == .standard("wb haus") }, "Wörterbuch aus -> kein Routing")
    for dir in [plainDir, dir] { try? FileManager.default.removeItem(at: dir) }
}

/// Suchverlauf: Reihenfolge, Grenze, Dubletten, Ausnahmen, Schalter, Persistenz, Löschen.
@MainActor private func runHistory() {
    let d = GibbyConfig()
    check(d.learning.searchHistory && d.isEnabled(feature: "history"), "Suchverlauf: Standard an")
    let old = try? JSONDecoder().decode(GibbyConfig.self, from: Data(#"{"learning":{"enabled":true}}"#.utf8))
    check(old?.learning.searchHistory == true, "Suchverlauf: Config ohne Feld -> an")
    var t = d
    t.setEnabled(feature: "history", false)
    check(!t.learning.searchHistory && !t.isEnabled(feature: "history"), "Schalter history = learning.searchHistory")
    let tile = FeatureInfo.overview(d, workflows: []).first { $0.id == "history" }
    check(tile?.enabled == true && tile?.settingsPage == "advanced", "Übersicht: Kachel Suchverlauf unter Erweitert (Lernen)")

    let (e, dir) = engine { $0.clipboard.enabled = true; $0.passwords.keyword = "pw" }
    let app = e.search("safari", limit: 9).first!.item
    for q in ["saf", "saf", "15*3", "saf"] { e.recordHistory(q, item: app) }
    check(e.historyEntries() == ["saf", "15*3", "saf"], "neueste zuerst, Dubletten nur in Folge zusammengefasst (\(e.historyEntries()))")
    check(!e.recordHistory("", item: app) && !e.recordHistory("   ", item: app), "leere Eingabe nie")

    // Nie: Passwort-Keyword (eigenes und Standard, auch aus), Zwischenablage, Passwort-Treffer, eingefügter Inhalt
    let pass = SearchItem(id: "pass:bitwarden:u1", kind: .password, title: "Bank", subtitle: "", path: nil, argument: "u1",
                          action: .password(.bitwarden, id: "u1"), icon: .password(.bitwarden))
    let unlock = SearchItem(id: "pass:unlock:bitwarden", kind: .password, title: "Bitwarden entsperren", subtitle: "", path: nil,
                            argument: "", action: .passwordUnlock(.bitwarden), icon: .password(.bitwarden))
    let clipItem = SearchItem(id: "clip:1", kind: .clipboard, title: "geheim", subtitle: "", path: nil, argument: "1")
    let blocked = [
        e.recordHistory("pw bank", item: app), e.recordHistory("PW", item: app), e.recordHistory("bank", item: pass),
        e.recordHistory("", item: unlock), e.recordHistory("geheimes passwort", item: unlock),
        e.recordHistory("clip rechnung", item: app), e.recordHistory("clip", item: app), e.recordHistory("rechnung", item: clipItem),
        e.recordHistory("s3cr3t-Token", item: app, pasteboard: "s3cr3t-Token\n"),
    ]
    check(blocked.allSatisfy { !$0 } && e.historyEntries() == ["saf", "15*3", "saf"],
          "nie gespeichert: Passwort-Keyword, Passwort-Treffer, Entsperrfeld, Zwischenablage, eingefügter Inhalt")
    check(e.recordHistory("wiki berlin", item: nil, pasteboard: "anderes") && e.historyEntries().first == "wiki berlin",
          "andere Zwischenablage hindert nicht")

    // Grenze 100
    for i in 0..<130 { e.recordHistory("q\(i)", item: app) }
    let all = e.historyEntries()
    check(all.count == SearchHistory.limit && all.first == "q129" && all.last == "q30", "höchstens 100, älteste fallen weg")

    // Persistenz lokal im Datenordner, Datei 0600
    e.history.flush()
    let url = dir.appendingPathComponent("history.json")
    let perms = (try? FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)?.intValue
    check(perms == 0o600, "history.json mit 0600 (\(String(perms ?? -1, radix: 8)))")
    let e2 = SearchEngine(config: EngineConfig(appScopes: [], dataDirectory: dir))
    check(e2.historyEntries() == all, "Verlauf übersteht Neustart")
    let text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
    check(!text.contains("pw bank") && !text.contains("s3cr3t") && !text.contains("clip rechnung"), "Datei ohne gesperrte Eingaben")

    // Schalter: Suchverlauf aus bzw. Lernen aus -> nicht aufnehmen, nicht blättern
    let store = ConfigStore(directory: dir)
    store.update { $0.learning.searchHistory = false }
    check(waitFor { e.historyEntries().isEmpty } && !e.recordHistory("neu", item: app), "Suchverlauf aus -> kein Verlauf")
    store.update { $0.learning.searchHistory = true; $0.learning.enabled = false }
    check(waitFor { e.historyEntries().isEmpty } && !e.recordHistory("neu", item: app), "Lernen aus -> kein Verlauf")
    store.update { $0.learning.enabled = true }
    check(waitFor { e.historyEntries() == all }, "wieder an: alter Verlauf da, nichts Neues dazu")

    // Löschen
    e.history.clear()
    e.history.flush()
    check(e.historyEntries().isEmpty && !FileManager.default.fileExists(atPath: url.path), "Verlauf löschen: leer, Datei weg")
    e.recordHistory("nach dem löschen", item: app)
    e.history.flush()
    check(SearchEngine(config: EngineConfig(appScopes: [], dataDirectory: dir)).historyEntries() == ["nach dem löschen"],
          "nach dem Löschen: neu beginnen")
    try? FileManager.default.removeItem(at: dir)
}
