import Foundation
import GibbyCore

// Selbsttests Phase 2: Router, System, Websuche, URL, Einstellungen, ?, Config, Dateisuche.

func tempDir() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("gibby-selftest-\(UUID().uuidString)")
}

func firstAction(_ e: SearchEngine, _ q: String) -> ItemAction? { e.search(q, limit: 50).first?.item.action }

/// Sammelt Updates aus `searchAsync` threadsicher.
final class Updates: @unchecked Sendable {
    private let lock = NSLock()
    private var all: [[SearchResult]] = []
    let done = DispatchSemaphore(value: 0)
    func add(_ r: [SearchResult]) {
        lock.lock(); all.append(r); let n = all.count; lock.unlock()
        if n == 2 { done.signal() }
    }
    var list: [[SearchResult]] { lock.lock(); defer { lock.unlock() }; return all }
}

@MainActor func runCorePhase2() {
    print("== core (Phase 2)")
    let engine = SearchEngine(config: tempConfig())
    engine.setItems(fixtureItems())
    engine.runningApps = { [RunningApp(name: "Safari", bundleID: "com.apple.Safari", path: "/Applications/Safari.app"),
                            RunningApp(name: "Mail", bundleID: "com.apple.mail", path: "/System/Applications/Mail.app")] }

    // Router: open/find/in/tags, Leertaste und '
    let routes: [(String, SearchRoute)] = [
        ("open bericht", .files(.open, "bericht")), ("find bericht", .files(.find, "bericht")),
        ("in rechnung", .files(.content, "rechnung")), ("tags rot", .files(.tags, "rot")),
        (" bericht", .files(.open, "bericht")), ("'bericht", .files(.open, "bericht")),
        ("OPEN Bericht 2", .files(.open, "Bericht 2")), ("open", .standard("open")),
        ("lock", .standard("lock")), ("kill saf", .system(.quit, "saf")), ("eject x", .standard("eject x")),
        ("=sqrt(16)", .calculator("=sqrt(16)")), ("? wi", .help("wi")), ("gibby websuche", .settings("websuche")),
    ]
    for (q, want) in routes {
        let got = engine.route(q)
        check(got == want, "Route \"\(q)\" -> \(want) (\(got))")
    }
    check(engine.search("open bericht", limit: 9).isEmpty, "open: synchron keine lokalen Treffer")

    // System-Keywords
    check(firstAction(engine, "lock") == .system(.lock, target: nil), "lock -> System sperren")
    check(firstAction(engine, "sleepdisplays") == .system(.sleepDisplays, target: nil), "sleepdisplays -> Bildschirme aus")
    let restart = engine.search("restart", limit: 9).first?.item
    check(restart?.action == .system(.restart, target: nil) && restart?.confirm == true, "restart -> mit Bestätigung")
    check(firstAction(engine, "kill saf") == .system(.quit, target: "com.apple.Safari"), "kill saf -> Safari beenden")
    check(engine.search("hide ", limit: 9).count == 2, "hide + Leerzeichen -> alle laufenden Apps")
    check(firstAction(engine, "kill") == .autocomplete("kill "), "kill ohne Leerzeichen -> Vervollständigung")
    let killHits = engine.search("kill", limit: 9).map(\.item)
    check(killHits.contains { $0.autocomplete == "kill-with-force " || $0.action == .autocomplete("kill-with-force ") },
          "kill zeigt kill-with-force mit Vervollständigung")
    check(firstAction(engine, "kill-with-force saf") == .system(.forceQuit, target: "com.apple.Safari"),
          "kill-with-force saf -> Safari sofort beenden")
    check(!engine.search("eject", limit: 9).contains { $0.item.kind == .system }, "eject ist per Default aus")

    // SSH ohne gespeicherten Zugang
    let r1 = SSHHost.adHoc("root@example.com")
    check(r1?.user == "root" && r1?.host == "example.com" && r1?.port == nil, "ssh root@example.com -> user + host")
    let r2 = SSHHost.adHoc("example.com:2222")
    check(r2?.user == nil && r2?.host == "example.com" && r2?.port == 2222, "ssh example.com:2222 -> host + port")
    check(SSHHost.adHoc("deploy@10.0.0.5")?.host == "10.0.0.5", "ssh deploy@10.0.0.5 -> IP")
    for bad in ["-oProxyCommand=x", "a b", "root@", "@host", "host:99999", "ho%st.de", "root;rm@x.de", "x.de:", ".x.de"] {
        check(SSHHost.adHoc(bad) == nil, "ssh \"\(bad)\" -> abgelehnt")
    }
    let adhocHit = engine.search("ssh root@example.com", limit: 9).first { $0.item.id.hasPrefix("ssh:adhoc:") }?.item
    if case .ssh(let h)? = adhocHit?.action { check(h.address == "root@example.com", "ssh root@example.com -> Verbinden-Treffer") }
    else { check(false, "ssh root@example.com -> Verbinden-Treffer") }
    check(!engine.search("root@example.com", limit: 9).contains { $0.item.id.hasPrefix("ssh:adhoc:") }, "freie SSH-Adresse nur nach Keyword")

    // Websuche, URL, Einstellungen
    check(firstAction(engine, "wiki x") == .openURL("https://de.wikipedia.org/w/index.php?search=x"), "wiki x -> Wikipedia-URL")
    check(firstAction(engine, "google a&b") == .openURL("https://www.google.com/search?q=a%26b"), "google a&b -> kodiert")
    check(firstAction(engine, "wiki") == .autocomplete("wiki "), "wiki ohne Anfrage -> Vervollständigung")
    check(firstAction(engine, "example.org") == .openURL("https://example.org"), "example.org -> https-URL")
    check(firstAction(engine, "https://example.org/a?b=1") == .openURL("https://example.org/a?b=1"), "volle URL bleibt")
    check(firstAction(engine, "localhost.dev:8080/x") == .openURL("https://localhost.dev:8080/x"), "Host mit Port -> URL")
    check(!engine.search("1.5", limit: 9).contains { $0.item.kind == .url }, "1.5 ist keine URL")
    check(top(engine, "zoom.us") == "zoom.us", "zoom.us -> App bleibt Platz 1")
    check(firstAction(engine, "gibby") == .openSettings(page: nil), "gibby -> openSettings")
    check(firstAction(engine, "gibby websuche") == .openSettings(page: "websearch"), "gibby websuche -> Seite websearch")

    // ?
    let help = engine.search("?", limit: 100).map(\.item.action)
    let want: [ItemAction] = ["open ", "find ", "in ", "tags ", "=", "gibby ", "lock ", "wiki ", "google "]
        .map { .autocomplete($0 == "=" ? "= " : $0) }
    check(want.allSatisfy(help.contains), "? listet aktive Keywords (\(help.count))")
    check(!help.contains(.autocomplete("eject ")), "? ohne abgeschaltete Keywords")
    check(engine.search("? wi", limit: 100).first?.item.action == .autocomplete("wiki "), "? wi -> wiki")

    // Fallbacks und Rechner bleiben
    check(top(engine, "saf") == "Safari", "saf -> Safari bleibt")
    check(engine.search("15*3", limit: 9).first?.item.action == .copyText("45"), "15*3 -> copyText 45")

    // searchAsync: lokale Treffer sofort, Token
    let u = Updates()
    let token = engine.searchAsync("saf", limit: 9) { u.add($0) }
    check(u.list.count == 1 && u.list[0].first?.item.title == "Safari", "searchAsync liefert lokale Treffer sofort")
    token.cancel()
    check(token.isCancelled, "SearchToken.cancel")

    // Feature-Registry
    let features = FeatureInfo.features(GibbyConfig())
    check(features.count == 12 && features.allSatisfy(\.enabled), "Feature-Registry: 12 Funktionen inkl. terminal und bookmarks, alle an")
    check(features.filter { !$0.canDisable }.map(\.id) == ["settings"], "nur Einstellungen nicht abschaltbar")
    let pages = Set(SettingsPage.all.map(\.id))
    check(features.allSatisfy { pages.contains($0.settingsPage) }, "Feature-Seiten existieren")
}

@MainActor func runConfig() {
    print("== config")
    let fm = FileManager.default

    // Roundtrip
    let dir = tempDir()
    let store = ConfigStore(directory: dir)
    check(store.config == GibbyConfig(), "ohne Datei -> Defaults")
    var notified = 0
    let obs = NotificationCenter.default.addObserver(forName: ConfigStore.didChange, object: store, queue: nil) { _ in
        MainActor.assumeIsolated { notified += 1 }
    }
    store.update {
        $0.hotkey = "ctrl+space"
        $0.fileSearch.open.keyword = "o"
        $0.webSearches.append(WebSearch(id: "gh", keyword: "gh", title: "GitHub", url: "https://github.com/search?q={query}"))
        $0.system[.lock]?.keyword = "lk"
        $0.setEnabled(feature: "url", false)
    }
    NotificationCenter.default.removeObserver(obs)
    check(notified == 1, "update postet GibbyConfigDidChange")
    let reloaded = ConfigStore(directory: dir).config
    check(reloaded == store.config && reloaded.hotkey == "ctrl+space" && reloaded.system[.lock]?.keyword == "lk",
          "Config-Roundtrip")
    let text = (try? String(contentsOf: dir.appendingPathComponent("config.json"), encoding: .utf8)) ?? ""
    check(text.contains("\"hotkey\" : \"ctrl+space\"") && text.contains("\"lock\""), "config.json lesbar mit hotkey und Befehlsnamen")

    // Engine liest die Config aus dataDirectory
    let e = SearchEngine(config: EngineConfig(appScopes: [], dataDirectory: dir))
    check(e.route("gh x") == .web(reloaded.webSearches.last!, "x"), "Engine nutzt Websuche aus Config")
    check(e.route("o x") == .files(.open, "x") && e.route("open x") == .standard("open x"), "Engine nutzt geändertes open-Keyword")
    check(!e.search("example.org", limit: 9).contains { $0.item.kind == .url }, "URL-Erkennung abschaltbar")
    try? fm.removeItem(at: dir)

    // Teil-Config und unbekannte Felder
    let partial = tempDir()
    try? fm.createDirectory(at: partial, withIntermediateDirectories: true)
    try? Data(#"{"hotkey":"ctrl+space","system":{"lock":{"keyword":"zu"},"gibtsnicht":{"keyword":"x"}},"neu":1}"#.utf8)
        .write(to: partial.appendingPathComponent("config.json"))
    let p = ConfigStore(directory: partial).config
    check(p.hotkey == "ctrl+space" && p.system[.lock] == SystemCommandSetting(keyword: "zu")
          && p.system[.sleep]?.keyword == "sleep" && p.webSearches == WebSearch.defaults
          && !fm.fileExists(atPath: partial.appendingPathComponent("config.json.bak").path),
          "Teil-Config -> fehlende Felder Default, kein .bak")
    try? fm.removeItem(at: partial)

    // Kaputte Config -> .bak
    let broken = tempDir()
    try? fm.createDirectory(at: broken, withIntermediateDirectories: true)
    try? Data("{kaputt".utf8).write(to: broken.appendingPathComponent("config.json"))
    let b = ConfigStore(directory: broken)
    check(fm.fileExists(atPath: broken.appendingPathComponent("config.json.bak").path) && b.config == GibbyConfig(),
          "kaputte Config -> .bak, Defaults")
    try? fm.removeItem(at: broken)

    // Falscher Typ -> .bak
    let typed = tempDir()
    try? fm.createDirectory(at: typed, withIntermediateDirectories: true)
    try? Data(#"{"checkUpdates":"ja"}"#.utf8).write(to: typed.appendingPathComponent("config.json"))
    _ = ConfigStore(directory: typed)
    check(fm.fileExists(atPath: typed.appendingPathComponent("config.json.bak").path), "falscher Typ -> .bak")
    try? fm.removeItem(at: typed)

    // websearches.json wird gemergt, Duplikate nach Keyword nicht
    let local = tempDir()
    try? fm.createDirectory(at: local, withIntermediateDirectories: true)
    try? Data(#"[{"id":"x1","keyword":"xs","title":"X","url":"https://x.example/{query}","enabled":true,"fallback":false},{"id":"w2","keyword":"WIKI","title":"Doppelt","url":"https://y.example"}]"#.utf8)
        .write(to: local.appendingPathComponent("websearches.json"))
    let merged = ConfigStore(directory: local).config.webSearches
    check(merged.count == WebSearch.defaults.count + 1 && merged.last?.keyword == "xs", "websearches.json gemergt ohne Duplikate")
    try? fm.removeItem(at: local)

    // Schalter der Übersicht: alles außer Einstellungen abschaltbar, gibby und ? wirken immer
    var c = GibbyConfig()
    for f in FeatureInfo.features(c) { c.setEnabled(feature: f.id, false) }
    check(FeatureInfo.features(c).allSatisfy { $0.enabled != $0.canDisable }, "alle Funktionen außer Einstellungen abschaltbar")
    let off = tempDir()
    ConfigStore(directory: off).update { $0 = c }
    let offEngine = SearchEngine(config: EngineConfig(appScopes: [], dataDirectory: off))
    check(firstAction(offEngine, "gibby") == .openSettings(page: nil)
          && offEngine.search("?", limit: 50).map(\.item.action) == [.autocomplete("gibby ")],
          "alles aus -> gibby und ? wirken weiter")
    try? fm.removeItem(at: off)
    c.setEnabled(feature: "calculator", true)
    check(c.calculator.enabled && !c.isEnabled(feature: "websearch"), "Rechner-Schalter = calculator.enabled")
}

@MainActor func runFiles() {
    print("== files")
    let cwd = FileManager.default.currentDirectoryPath
    let name = (cwd as NSString).lastPathComponent
    let engine = SearchEngine(config: tempConfig())

    for (kw, action) in [("open", ItemAction.openFile(path: cwd)), ("find", .revealFile(path: cwd))] {
        let u = Updates()
        let clock = ContinuousClock()
        let start = clock.now
        let token = engine.searchAsync("\(kw) \(name)", limit: 9) { u.add($0) }
        let ok = u.done.wait(timeout: .now() + 2) == .success
        let ms = Double((clock.now - start).components.attoseconds) / 1e15 + Double((clock.now - start).components.seconds) * 1000
        let files = ok ? u.list[1] : []
        let pos = files.firstIndex { $0.item.path == cwd }
        check(ok && pos != nil && ms < 300 && files[pos!].item.action == action,
              String(format: "%@ %@ -> Ordner %@ in %.0f ms (Platz %@ von %d)", kw, name, cwd, ms,
                     pos.map { String($0 + 1) } ?? "-", files.count))
        token.cancel()
    }

    // Datei-Treffer höchstens limit
    let lim = Updates()
    _ = engine.searchAsync("open \(name)", limit: 2) { lim.add($0) }
    check(lim.done.wait(timeout: .now() + 2) == .success && lim.list[1].count <= 2, "searchAsync: Datei-Treffer <= limit (\(lim.list.last?.count ?? -1))")

    // 20 schnelle Anfragen ohne cancel: nur die letzte liefert, Queue staut nicht
    let clock = ContinuousClock()
    let start = clock.now
    var burst: [Updates] = []
    for i in 0..<20 {
        let u = Updates()
        burst.append(u)
        _ = engine.searchAsync(i == 19 ? "in \(name)" : "in x\(i)", limit: 9) { u.add($0) }
    }
    let lastOK = burst[19].done.wait(timeout: .now() + 2) == .success
    let burstMs = Double((clock.now - start).components.attoseconds) / 1e15 + Double((clock.now - start).components.seconds) * 1000
    Thread.sleep(forTimeInterval: 0.5)
    let stale = burst.dropLast().filter { $0.list.count != 1 }.count
    check(lastOK && stale == 0, String(format: "20 Anfragen: nur die letzte liefert (%.0f ms, veraltete Updates: %d)", burstMs, stale))
    let after = Updates()
    let s2 = clock.now
    _ = engine.searchAsync("open \(name)", limit: 9) { after.add($0) }
    let afterOK = after.done.wait(timeout: .now() + 1) == .success
    check(afterOK && clock.now - s2 < .milliseconds(300), "danach Queue frei: nächste Anfrage < 300 ms")

    // Abbruch: kein Datei-Update nach cancel
    let u = Updates()
    let token = engine.searchAsync("open \(name)", limit: 9) { u.add($0) }
    token.cancel()
    check(u.done.wait(timeout: .now() + 1) == .timedOut && u.list.count == 1, "cancel verwirft Datei-Treffer")
}
