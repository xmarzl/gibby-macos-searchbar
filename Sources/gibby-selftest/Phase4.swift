import Foundation
import GibbyCore

// Selbsttests Phase 4: Standardsuchmaschine, duck, SSH (Terminal), Ausschlüsse, L10n mit Override-Datei.
// Nur Beispiel-Hosts unter example.com.

/// Engine mit eigener Config im temporären Ordner.
func engine(with change: (inout GibbyConfig) -> Void, scopes: [String] = []) -> (SearchEngine, URL) {
    let dir = tempDir()
    ConfigStore(directory: dir).update(change)
    let e = SearchEngine(config: EngineConfig(appScopes: scopes, dataDirectory: dir))
    e.setItems(fixtureItems())
    return (e, dir)
}

/// Legt `<dir>/<name>.app` mit Bundle-ID an.
func makeApp(_ dir: URL, _ name: String, _ id: String) {
    let contents = dir.appendingPathComponent("\(name).app/Contents")
    try? FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
    (["CFBundleIdentifier": id, "CFBundleName": name] as NSDictionary)
        .write(to: contents.appendingPathComponent("Info.plist"), atomically: true)
}

@MainActor func runCorePhase4() {
    print("== core (Phase 4)")
    let fm = FileManager.default

    // Standardsuchmaschine ist einziger Fallback
    let plain = SearchEngine(config: tempConfig())
    plain.setItems(fixtureItems())
    check(plain.search("qqxzzv", limit: 9).map(\.item.id) == ["fallback:ddg"], "Standard: einziger Fallback DuckDuckGo")
    let (g, gDir) = engine { $0.defaultSearch = "google" }
    let gfb = g.search("qqxzzv", limit: 9)
    check(gfb.map(\.item.id) == ["fallback:google"] && gfb.first?.item.action == .openURL("https://www.google.com/search?q=qqxzzv"),
          "defaultSearch google -> einziger Fallback Google (\(gfb.map(\.item.id)))")
    try? fm.removeItem(at: gDir)

    // Alte Config mit fallback-Flags: Flags ignoriert
    let old = tempDir()
    try? fm.createDirectory(at: old, withIntermediateDirectories: true)
    try? Data(#"{"webSearches":[{"id":"ddg","keyword":"ddg","title":"DuckDuckGo","url":"https://duckduckgo.com/?q={query}","fallback":true},{"id":"wiki","keyword":"wiki","title":"Wikipedia","url":"https://de.wikipedia.org/w/index.php?search={query}","fallback":true}]}"#.utf8)
        .write(to: old.appendingPathComponent("config.json"))
    let oldEngine = SearchEngine(config: EngineConfig(appScopes: [], dataDirectory: old))
    check(oldEngine.search("qqxzzv", limit: 9).map(\.item.id) == ["fallback:ddg"], "alte fallback-Flags ignoriert, nur defaultSearch")
    try? fm.removeItem(at: old)

    // duck-Keyword
    let ddg = WebSearch.defaults.first { $0.id == "ddg" }!
    check(ddg.keyword == "duck" && GibbyConfig().defaultSearch == "ddg", "DuckDuckGo: id ddg, Keyword duck, Standard")
    check(plain.route("duck leipzig") == .web(ddg, "leipzig")
          && firstAction(plain, "duck leipzig") == .openURL("https://duckduckgo.com/?q=leipzig"), "duck leipzig -> DuckDuckGo-URL")
    check(plain.search("duck", limit: 9).first?.item.action == .autocomplete("duck "), "duck allein -> Vervollständigung")

    // SSH: ssh <q> findet Host, Standard-Modus unter Apps
    let build = SSHHost(id: "h1", name: "Buildserver", host: "build.example.com", user: "deploy", port: 2222)
    let term = SSHHost(id: "h2", name: "Terminalbox", host: "box.example.com")
    let off = SSHHost(id: "h3", name: "Altserver", host: "old.example.com", enabled: false)
    check(build.url == "ssh://deploy@build.example.com:2222" && term.url == "ssh://box.example.com", "SSHHost.url")
    let (s, sDir) = engine { $0.sshHosts = [build, term, off] }
    check(s.route("ssh build") == .ssh("build"), "Route ssh build -> .ssh")
    let hit = s.search("ssh build", limit: 9).first?.item
    check(hit?.action == .ssh(build) && hit?.icon == .terminal && hit?.kind == .ssh, "ssh build -> Buildserver (\(hit?.title ?? "-"))")
    check(firstAction(s, "ssh box.example") == .ssh(term), "ssh box.example -> Treffer über Adresse")
    check(s.search("ssh ", limit: 9).map(\.item.id) == ["ssh:h1", "ssh:h2"], "ssh + Leerzeichen -> alle aktiven Hosts")
    check(!s.search("ssh alt", limit: 9).contains { $0.item.kind == .ssh && !$0.item.id.hasPrefix("ssh:adhoc:") }, "deaktivierter Host fehlt")
    check(firstAction(s, "ssh") == .autocomplete("ssh "), "ssh allein -> Vervollständigung")
    check(s.search("buildserv", limit: 9).first?.item.action == .ssh(build), "Standard-Modus: Host per Name")
    let termi = s.search("termi", limit: 9)
    let appIdx = termi.firstIndex { $0.item.title == "Terminal" }, sshIdx = termi.firstIndex { $0.item.kind == .ssh }
    check(appIdx != nil && sshIdx != nil && appIdx! < sshIdx!, "Standard-Modus: Host unter App-Treffer (\(termi.map(\.item.title)))")
    check(!s.search("wiki box", limit: 9).contains { $0.item.kind == .ssh }, "SSH-Hosts nicht in der Websuche")
    let features = FeatureInfo.features(GibbyConfig())
    check(features.contains { $0.id == "terminal" && $0.settingsPage == "terminal" && $0.keywords == ["ssh"] },
          "FeatureInfo terminal")
    try? fm.removeItem(at: sDir)
    let (sOff, sOffDir) = engine { $0.sshHosts = [build]; $0.setEnabled(feature: "terminal", false) }
    check(sOff.route("ssh build") == .standard("ssh build") && !sOff.search("buildserv", limit: 9).contains { $0.item.kind == .ssh },
          "Terminal aus -> keine SSH-Treffer")
    try? fm.removeItem(at: sOffDir)

    // Ausschlüsse: Apps per Bundle-ID, Pfade, zusätzliche App-Ordner
    let apps = tempDir(), extra = tempDir()
    makeApp(apps, "Keep", "test.keep")
    makeApp(apps, "Other", "test.other")
    makeApp(apps.appendingPathComponent("Hidden"), "Secret", "test.secret")
    makeApp(extra, "Extra", "test.extra")
    let ex = Exclusions(apps: ["test.other"], paths: [apps.appendingPathComponent("Hidden").path], extraAppFolders: [extra.path])
    let scanned = Set(AppScanner.scan(scopes: [apps.path] + ex.extraAppFolders, exclusions: ex).map(\.title))
    check(scanned == ["Keep", "Extra"], "AppScanner ohne ausgeschlossene App/Pfad, mit Extra-Ordner (\(scanned.sorted()))")
    let (exEngine, exDir) = engine(with: { $0.exclusions = ex }, scopes: [apps.path])
    exEngine.reindexApplications()
    let titles = Set(["keep", "extra", "other", "secret"].flatMap { q in
        exEngine.search(q, limit: 9).filter { $0.item.kind == .application }.map(\.item.title) })
    check(titles.contains("Keep") && titles.contains("Extra") && !titles.contains("Other") && !titles.contains("Secret"),
          "Engine: ausgeschlossene App/Pfad fehlen, Extra-Ordner gescannt (\(titles.sorted()))")
    try? fm.removeItem(at: exDir)
    try? fm.removeItem(at: apps)
    try? fm.removeItem(at: extra)

    // Datei-Treffer unter ausgeschlossenem Pfad fallen weg (Tilde erlaubt)
    let home = fm.homeDirectoryForCurrentUser.path
    let tilde = Exclusions(paths: ["~/gibby-test-x/"])
    check(tilde.excludes(path: home + "/gibby-test-x/a.txt") && tilde.excludes(path: home + "/gibby-test-x")
          && !tilde.excludes(path: home + "/gibby-test-xy/a.txt"), "Pfad-Ausschluss: Tilde, Präfix nur ganze Ordner")
    let cwd = fm.currentDirectoryPath
    let parent = (cwd as NSString).deletingLastPathComponent
    let shown = parent.hasPrefix(home) ? "~" + parent.dropFirst(home.count) : parent
    let (fEngine, fDir) = engine { $0.exclusions.paths = [shown] }
    fEngine.recordSelection(query: "gibby", itemID: cwd)
    fEngine.flush()
    check(!fEngine.search("open", limit: 9).contains { $0.item.path == cwd }, "open: Datei unter ausgeschlossenem Pfad fehlt (\(shown))")
    try? fm.removeItem(at: fDir)
}

@MainActor func runConfigPhase4() {
    print("== config (Phase 4)")
    let fm = FileManager.default

    // Neue Felder: Defaults, Roundtrip, fallback wird nicht geschrieben
    let d = GibbyConfig()
    check(d.defaultSearch == "ddg" && d.terminal == "com.apple.Terminal" && d.sshHosts.isEmpty && d.sshKeyword == "ssh"
          && d.exclusions == Exclusions() && d.language == "system" && d.theme == "system", "neue Felder mit Defaults")
    let dir = tempDir()
    let store = ConfigStore(directory: dir)
    store.update {
        $0.defaultSearch = "wiki"
        $0.terminal = "com.example.term"
        $0.sshHosts = [SSHHost(id: "a", name: "A", host: "a.example.com", user: "u", port: 22)]
        $0.exclusions = Exclusions(apps: ["test.x"], paths: ["~/Privat"], extraAppFolders: ["~/Tools"])
        $0.language = "en"
        $0.theme = "dunkel"
    }
    check(ConfigStore(directory: dir).config == store.config, "Roundtrip neue Felder")
    let text = (try? String(contentsOf: dir.appendingPathComponent("config.json"), encoding: .utf8)) ?? ""
    check(!text.contains("fallback") && text.contains("\"defaultSearch\" : \"wiki\""), "config.json ohne fallback, mit defaultSearch")
    try? fm.removeItem(at: dir)
    let partial = tempDir()
    try? fm.createDirectory(at: partial, withIntermediateDirectories: true)
    try? Data(#"{"sshHosts":[{"host":"b.example.com"}],"exclusions":{"apps":["test.y"]}}"#.utf8)
        .write(to: partial.appendingPathComponent("config.json"))
    let p = ConfigStore(directory: partial).config
    check(p.sshHosts.first?.name == "b.example.com" && p.sshHosts.first?.enabled == true && p.exclusions.apps == ["test.y"]
          && p.exclusions.paths.isEmpty && !fm.fileExists(atPath: partial.appendingPathComponent("config.json.bak").path),
          "Teil-Config: SSH-Host und Ausschlüsse mit Defaults")
    try? fm.removeItem(at: partial)

    // L10n de/en
    L10n.set(language: "de")
    check(L10n.language == "de" && SystemCommand.lock.title == "Bildschirm sperren"
          && SettingsPage.all.first { $0.id == "exclusions" }?.title == "Ausschlüsse", "L10n de")
    var posted = 0
    let obs = NotificationCenter.default.addObserver(forName: L10n.didChange, object: nil, queue: nil) { _ in
        MainActor.assumeIsolated { posted += 1 }
    }
    L10n.set(language: "en")
    NotificationCenter.default.removeObserver(obs)
    let e = SearchEngine(config: tempConfig())
    check(L10n.language == "en" && SystemCommand.lock.title == "Lock Screen" && posted == 1
          && e.search("qqx", limit: 9).first?.item.title == "Search DuckDuckGo for qqx", "L10n en + GibbyLanguageDidChange")
    check(L10n.t("gibt.es.nicht") == "gibt.es.nicht", "unbekannter Key -> Key")
    check(Set(L10n.available.map(\.code)) == ["system", "de", "en"], "available: system, de, en")

    // register: App/Einstellungen pflegen eigene Keys
    L10n.register(["de": ["selftest.hallo": "Hallo"], "en": ["selftest.hallo": "Hello"]])
    check(L10n.t("selftest.hallo") == "Hello", "register: eigene Tabelle")

    // Override-Datei überschreibt einzelne Keys
    let lang = L10n.directory
    try? fm.createDirectory(at: lang, withIntermediateDirectories: true)
    try? Data(#"{"system.lock":"Lock it"}"#.utf8).write(to: lang.appendingPathComponent("en.json"))
    L10n.set(language: "en")
    check(SystemCommand.lock.title == "Lock it" && SystemCommand.quit.title == "Quit", "Override-Datei en.json überschreibt einzelne Keys")

    // exportFile: volle Tabelle, nur falls fehlt
    let url = try? L10n.exportFile(code: "de")
    let table = url.flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSONDecoder().decode([String: String].self, from: $0) } ?? [:]
    check(url == lang.appendingPathComponent("de.json") && table["system.lock"] == "Bildschirm sperren"
          && table["selftest.hallo"] == "Hallo" && table.count >= 60, "exportFile de schreibt volle Tabelle (\(table.count) Keys)")
    let kept = try? L10n.exportFile(code: "en")
    let enText = kept.flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
    check(enText.contains("Lock it") && !enText.contains("Quit"), "exportFile überschreibt vorhandene Datei nicht")
    try? fm.removeItem(at: lang)
    L10n.set(language: "de")

    runConfigRound2()
}

/// Wartet bis zu 3 s auf `cond`, der Main-Runloop läuft weiter (Notifications von außen kommen auf Main).
@MainActor func waitFor(timeout: TimeInterval = 3, _ cond: () -> Bool) -> Bool {
    let end = Date().addingTimeInterval(timeout)
    while !cond(), Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
    return cond()
}

/// Lässt den Main-Runloop 0,5 s laufen (Watcher bündelt 100 ms).
@MainActor func settle() { RunLoop.main.run(until: Date().addingTimeInterval(0.5)) }

@MainActor func runConfigRound2() {
    print("== config (Phase 4, Runde 2)")
    let fm = FileManager.default

    // effectiveDefaultSearch: fehlend, deaktiviert oder ohne {query} -> erste aktive Suche mit {query}
    var c = GibbyConfig()
    check(c.effectiveDefaultSearch?.id == "ddg", "effectiveDefaultSearch Standard ddg")
    c.defaultSearch = "gibtsnicht"
    check(c.effectiveDefaultSearch?.id == "ddg", "fehlende Standardsuche -> erste aktive (ddg)")
    c.webSearches.append(WebSearch(id: "home", keyword: "home", title: "Home", url: "https://example.com"))
    c.defaultSearch = "home"
    check(c.effectiveDefaultSearch?.id == "ddg", "Standardsuche ohne {query} -> erste aktive mit {query}")
    c.defaultSearch = "ddg"
    c.webSearches[0].enabled = false
    check(c.effectiveDefaultSearch?.id == "google", "deaktivierte Standardsuche -> google")
    let (e, eDir) = engine { $0.webSearches[0].enabled = false }
    check(e.search("qqxzzv", limit: 9).map(\.item.id) == ["fallback:google"], "Fallback weicht auf erste aktive Suche aus")
    try? fm.removeItem(at: eDir)

    // ConfigStore beobachtet config.json
    let dir = tempDir()
    let store = ConfigStore(directory: dir)
    var notified = 0
    let obs = NotificationCenter.default.addObserver(forName: ConfigStore.didChange, object: store, queue: nil) { _ in
        MainActor.assumeIsolated { notified += 1 }
    }
    store.update { $0.hotkey = "ctrl+space" }
    settle()  // Zeit für einen falschen externen Reload
    check(notified == 1 && store.config.hotkey == "ctrl+space", "eigenes Speichern zählt nicht als extern (\(notified))")
    let cfgURL = dir.appendingPathComponent("config.json")
    try? Data(#"[{"id":"loc","keyword":"loc","title":"Lokal","url":"https://example.com/?q={query}"}]"#.utf8)
        .write(to: dir.appendingPathComponent("websearches.json"))
    try? Data(#"{"hotkey":"ctrl+k"}"#.utf8).write(to: cfgURL, options: .atomic)
    // Benachrichtigung kommt asynchron auf dem Main-Thread nach dem Neuladen: auf beides warten
    check(waitFor { store.config.hotkey == "ctrl+k" && notified >= 2 } && notified == 2
          && store.config.webSearches.contains { $0.id == "loc" }, "atomar ersetzte config.json neu geladen, websearches.json gemergt (\(notified), \(store.config.hotkey))")
    if let h = try? FileHandle(forWritingTo: cfgURL) {
        try? h.truncate(atOffset: 0)
        try? h.write(contentsOf: Data(#"{"hotkey":"ctrl+j"}"#.utf8))
        try? h.close()
    }
    check(waitFor { store.config.hotkey == "ctrl+j" && notified >= 3 } && notified == 3, "direkt beschriebene config.json neu geladen")
    try? Data("{kaputt".utf8).write(to: cfgURL, options: .atomic)
    settle()
    check(store.config.hotkey == "ctrl+j" && notified == 3, "kaputte Handänderung lässt Config stehen")
    store.update { $0.theme = "dunkel" }
    check(ConfigStore(directory: dir).config.hotkey == "ctrl+j", "update nach Handänderung behält sie")
    NotificationCenter.default.removeObserver(obs)
    try? fm.removeItem(at: dir)

    // Sprach-Override-Datei wird beobachtet
    let lang = L10n.directory
    L10n.set(language: "en")
    var langPosted = 0
    let lobs = NotificationCenter.default.addObserver(forName: L10n.didChange, object: nil, queue: nil) { _ in
        MainActor.assumeIsolated { langPosted += 1 }
    }
    try? Data(#"{"system.quit":"Bye"}"#.utf8).write(to: lang.appendingPathComponent("en.json"), options: .atomic)
    check(waitFor { SystemCommand.quit.title == "Bye" } && waitFor { langPosted == 1 }, "geänderte en.json neu geladen, didChange gepostet")
    NotificationCenter.default.removeObserver(lobs)
    try? fm.removeItem(at: lang)
    L10n.set(language: "de")
}
