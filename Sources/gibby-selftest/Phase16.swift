import Foundation
import GibbyCore
import os

// Selbsttests Phase 16 (Audit-Fehler): Rechner-Tiefe, tolerante Config mit Sicherung, Schreibfehler, Reload-Race,
// Update-Entscheidung, gleichnamige App vor Keyword, pass ohne Leerzeichen lädt nichts, Mail-Zeitlimit
// nicht gemerkt, LRU, Home-Präfix, Hotkey-Schreibweisen, Prozessgruppe. Nur Temp-Ordner.

@MainActor func runCorePhase16() {
    print("== core (Phase 16)")
    let fm = FileManager.default

    // C03: tiefe Verschachtelung und lange Eingaben ohne Absturz
    let en = Locale(identifier: "en_US_POSIX")
    check(Calculator.evaluate(String(repeating: "(", count: 30_000) + "1", locale: en) == nil, "30000 ( -> kein Treffer, kein Absturz")
    check(Calculator.evaluate(String(repeating: "-", count: 30_000) + "1+1", locale: en) == nil, "30000 - -> kein Treffer")
    let deep = String(repeating: "(", count: 100) + "1+1" + String(repeating: ")", count: 100)
    check(Calculator.evaluate(deep, locale: en)?.value == 2, "100 Klammern rechnen weiter")
    check(Calculator.evaluate("1+" + String(repeating: "1", count: 1000), locale: en) == nil, "über 1000 Zeichen -> kein Treffer")

    // C01/C06: Update-Entscheidung
    let leaf = [UInt8](repeating: 0xab, count: 20)
    check(UpdatePolicy.requirement(identifier: "local.gibby", leafSHA1: leaf, adhoc: false)
          == "identifier \"local.gibby\" and certificate leaf = H\"" + String(repeating: "ab", count: 20) + "\"",
          "Update: Requirement aus Identifier und Leaf-Hash der laufenden App")
    check(UpdatePolicy.requirement(identifier: "local.gibby", leafSHA1: nil, adhoc: true) == "identifier \"local.gibby\""
          && UpdatePolicy.requirement(identifier: "other", leafSHA1: nil, adhoc: true) == nil
          && UpdatePolicy.requirement(identifier: "local.gibby", leafSHA1: nil, adhoc: false) == nil
          && !UpdatePolicy.autoInstallAllowed(switchOn: true, adhoc: true) && UpdatePolicy.autoInstallAllowed(switchOn: true, adhoc: false),
          "Update: ad-hoc signiert -> nur Identifier, Einspielen nur nach Klick, nie automatisch")
    check(UpdatePolicy.requirement(identifier: "com.example.other", leafSHA1: leaf, adhoc: false) == nil
          && UpdatePolicy.requirement(identifier: "local.gibby", leafSHA1: [1, 2], adhoc: false) == nil,
          "Update: fremder Identifier oder kaputter Hash -> kein Update")
    check(UpdatePolicy.mayInstall(panelOpen: false, busy: false) && !UpdatePolicy.mayInstall(panelOpen: true, busy: false)
          && !UpdatePolicy.mayInstall(panelOpen: false, busy: true) && UpdatePolicy.installDelay == 3,
          "Update: nur bei geschlossener Leiste, ohne laufende Aktion, 3 s verzögert")

    // C07: ohne Leerzeichen gewinnt die exakt gleichnamige App, die Liste kommt nach dem Leerzeichen
    let (m, mDir) = engine { $0.mail.enabled = true; $0.clipboard.enabled = true }
    m.music = FakeMusic(running: true)
    let music = m.search("music", limit: 9).map(\.item)
    check(music.first?.kind == .application && music.first?.title == "Music"
          && music.dropFirst().first?.action == .autocomplete("music "), "music: App Music zuerst, Keyword danach")
    check(m.search("mail", limit: 9).first?.item.title == "Mail" && m.route("mail ") == .mail(""), "mail: App Mail zuerst, mail + Leerzeichen sucht")
    check(m.route("music ") == .music("") && m.search("clip", limit: 9).first?.item.action == .autocomplete("clip "),
          "Keyword ohne gleichnamige App bleibt oben (clip vervollständigt)")

    // C08: "pass" ohne Leerzeichen startet keinen Anbieter, "pass " schon
    let (p, pDir) = engine { $0.passwords.enabled = true }
    let fake = FakePasswords(.bitwarden, fakeVault)
    p.passwordProviders = [fake]
    _ = p.searchAsync("pass", limit: 9) { _ in }
    Thread.sleep(forTimeInterval: 0.3)
    check(fake.lists == 0, "pass ohne Leerzeichen: keine Liste geladen")
    _ = p.searchAsync("pass ", limit: 9) { _ in }
    check(waitFor { fake.lists == 1 }, "pass + Leerzeichen: Liste geladen")

    // C09: Zeitlimit der Mail-Suche wird nicht gemerkt
    let calls = OSAllocatedUnfairLock(initialState: 0)
    let timedOut = OSAllocatedUnfairLock(initialState: true)
    m.mailAccess = { true }
    m.mailSearch = { _, _ in calls.withLock { $0 += 1 }; return timedOut.withLock { $0 } ? nil : [] }
    func mailRun(_ q: String) {
        let u = Updates()
        _ = m.searchAsync(q, limit: 9) { u.add($0) }
        _ = u.done.wait(timeout: .now() + 2)
    }
    mailRun("mail rechnung")
    mailRun("mail rechnung")
    check(calls.withLock { $0 } == 2, "Mail-Zeitlimit: gleiche Eingabe fragt erneut (\(calls.withLock { $0 }))")
    timedOut.withLock { $0 = false }
    mailRun("mail rechnung")
    _ = m.searchAsync("mail rechnung", limit: 9) { _ in }
    Thread.sleep(forTimeInterval: 0.4)
    check(calls.withLock { $0 } == 3, "vollständiges Ergebnis wird gemerkt")

    // C10: LRU
    var lru = LRUCache<String, Int>(capacity: 2)
    lru.set(1, for: "a"); lru.set(2, for: "b")
    _ = lru.value(for: "a")
    lru.set(3, for: "c")
    check(lru.count == 2 && lru.value(for: "a") == 1 && lru.value(for: "b") == nil && lru.value(for: "c") == 3,
          "LRU: höchstens capacity, zuletzt benutzter bleibt")

    // C14: Home-Präfix nur an Pfadgrenze
    check(HomePath.abbreviate("/Users/bob2/x", home: "/Users/bob") == "/Users/bob2/x"
          && HomePath.abbreviate("/Users/bob/x", home: "/Users/bob") == "~/x" && HomePath.abbreviate("/Users/bob", home: "/Users/bob") == "~",
          "Home-Präfix: /Users/bob2 bleibt, /Users/bob/x -> ~/x")

    // C19: Hotkey-Schreibweisen
    check(HotKeyNames.same("Alt + Space", "option+space") && HotKeyNames.same("cmd+shift+k", "Shift+Command+K")
          && HotKeyNames.same("ctrl+enter", "control+return") && HotKeyNames.same(nil, nil),
          "Hotkey: andere Schreibweise = dieselbe Kombination")
    check(!HotKeyNames.same("ctrl+k", "cmd+k") && !HotKeyNames.same("option+space", nil) && HotKeyNames.canonical("hyper+k") == nil,
          "Hotkey: andere Kombination, aus, unbekannter Modifier")

    // Unklar: Zeitlimit beendet die ganze Prozessgruppe (auch Enkelprozesse)
    let r = CommandRunner.run("/bin/sh", ["-c", "sleep 30 & echo $!; wait"], timeout: 0.5)
    let child = Int32(r.output.split(separator: "\n").first.map(String.init) ?? "") ?? 0
    Thread.sleep(forTimeInterval: 0.2)
    check(r.timedOut && child > 0 && kill(child, 0) != 0, "Zeitlimit: Kindprozess der Gruppe beendet")

    for d in [mDir, pDir] { try? fm.removeItem(at: d) }
}

@MainActor func runConfigPhase16() {
    print("== config (Phase 16)")
    let fm = FileManager.default

    // C04: falscher Typ setzt nur das Feld zurück, Sicherung und Meldung
    let dir = tempDir()
    try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
    let url = dir.appendingPathComponent("config.json")
    try? Data(#"{"hotkey":"ctrl+k","checkUpdates":"ja","clipboard":{"keyword":"cb","retentionDays":"x"}}"#.utf8).write(to: url)
    let store = ConfigStore(directory: dir)
    let bak = dir.appendingPathComponent("config.json.bak")
    check(store.config.hotkey == "ctrl+k" && store.config.checkUpdates == GibbyConfig().checkUpdates
          && store.config.clipboard.keyword == "cb" && store.config.clipboard.retentionDays == GibbyConfig().clipboard.retentionDays,
          "falscher Typ: nur dieses Feld Standard, Rest bleibt")
    check(fm.fileExists(atPath: bak.path) && (try? Data(contentsOf: bak)) == (try? Data(contentsOf: url)), "falscher Typ: Sicherung vor Überschreiben")
    let problem = store.problems.joined()
    check(problem.contains("checkUpdates") && problem.contains("clipboard.retentionDays") && problem.contains("config.json.bak"),
          "falscher Typ: Meldung nennt Felder und Sicherung (\(problem))")
    store.update { $0.theme = "dunkel" }
    check(store.problems.isEmpty && fm.fileExists(atPath: bak.path), "nach Speichern: Meldung weg, Sicherung bleibt")
    try? Data("[1]".utf8).write(to: url)
    let whole = ConfigStore(directory: dir)
    check(whole.config == GibbyConfig() && whole.problems.count == 1, "kein JSON-Objekt: Standard und Meldung")

    // C16: Schreibfehler wird gemeldet
    let ro = tempDir()
    let roStore = ConfigStore(directory: ro)
    try? fm.setAttributes([.posixPermissions: 0o500], ofItemAtPath: ro.path)
    roStore.update { $0.theme = "hell" }
    let failed = roStore.problems
    try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: ro.path)
    check(failed.count == 1 && failed[0].hasPrefix("Einstellungen nicht gespeichert"), "Schreibfehler gemeldet (\(failed))")
    roStore.update { $0.theme = "hell" }
    check(roStore.problems.isEmpty, "danach gespeichert: Meldung weg")

    // C05: eigene Änderungen und Neuladen: Speicher und Datei stimmen am Ende überein
    let race = tempDir()
    let rs = ConfigStore(directory: race)
    let group = DispatchGroup()
    for i in 0..<40 {
        DispatchQueue.global().async(group: group) { rs.update { $0.sshKeyword = "k\(i)" } }
        if i % 8 == 0 { try? Data(#"{"sshKeyword":"extern\#(i)"}"#.utf8).write(to: race.appendingPathComponent("config.json"), options: .atomic) }
    }
    group.wait()
    settle()
    settle()
    check(ConfigStore(directory: race).config == rs.config, "Reload-Race: Speicher und config.json gleich (\(rs.config.sshKeyword))")

    for d in [dir, ro, race] { try? fm.removeItem(at: d) }
}
