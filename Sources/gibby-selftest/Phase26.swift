import Foundation
import GibbyCore
import os

// Selbsttests Phase 26 (P44): Maximale Suchdauer und Maximale Treffer der Mail-Suche als Einstellungen.
// Nie echte Mails: synthetische emlx-Dateien im temporären Verzeichnis, Daten unter example.com.

/// `n` Mails mit dem Wort `p26wort`, neueste zuerst stündlich älter.
private func corpus(_ n: Int) -> URL {
    let home = tempDir().appendingPathComponent("p26-\(UUID().uuidString)")
    let dir = home.appendingPathComponent("Library/Mail/V10/P26/Messages")
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let dates = DateFormatter()
    dates.locale = Locale(identifier: "en_US_POSIX")
    dates.dateFormat = "EEE, d MMM yyyy HH:mm:ss Z"
    let base = Date(timeIntervalSince1970: 1_790_000_000)
    for i in 0..<n {
        let msg = "From: Person \(i) <p\(i)@example.com>\nSubject: Test \(i)\nDate: \(dates.string(from: base.addingTimeInterval(-3600 * Double(i))))\n"
            + "Message-ID: <p26.\(i)@example.com>\nContent-Type: text/plain; charset=utf-8\n\np26wort \(i)\n"
        let data = Data("\(msg.utf8.count)\n".utf8) + Data(msg.utf8)
        try? data.write(to: dir.appendingPathComponent("\(i).emlx"))
    }
    return home
}

@MainActor func runCorePhase26() {
    print("== core (Phase 26)")
    // Defaults und Grenzen
    let d = GibbyConfig().mail
    check(d.searchSeconds == 3 && d.maxResults == 20 && d.budget == 3 && d.limit == 20 && !d.enabled && d.keyword == "mail"
          && MailSearch.budget == 3 && MailSearch.limit == 20, "Mail: Standard 3 s, 20 Treffer, aus, Keyword mail")
    check(MailConfig.seconds(0) == 3 && MailConfig.seconds(-5) == 3 && MailConfig.seconds(500) == 60 && MailConfig.seconds(1) == 1
          && MailConfig.results(500) == 200 && MailConfig.results(1) == 5 && MailConfig.results(50) == 50,
          "Grenzen: 0 = Standard, 1–60 s, 5–200 Treffer")
    func decode(_ json: String) -> GibbyConfig? { try? JSONDecoder().decode(GibbyConfig.self, from: Data(json.utf8)) }
    let old = decode(#"{"mail":{"keyword":"post","enabled":true}}"#)
    check(old?.mail.keyword == "post" && old?.mail.enabled == true && old?.mail.searchSeconds == 3 && old?.mail.maxResults == 20,
          "alte Config ohne die Felder lädt mit Standards")
    let clamped = decode(#"{"mail":{"keyword":"mail","enabled":true,"searchSeconds":0.1,"maxResults":500}}"#)?.mail
    check(clamped?.searchSeconds == 1 && clamped?.maxResults == 200, "Werte außerhalb eingeklemmt (0,1 -> 1 s, 500 -> 200)")
    let zero = decode(#"{"mail":{"searchSeconds":0,"maxResults":1}}"#)?.mail
    check(zero?.searchSeconds == 3 && zero?.maxResults == 5 && decode(#"{"mail":{"searchSeconds":2.5}}"#)?.mail.searchSeconds == 3,
          "0 = Standard, 1 Treffer -> 5, 2,5 s -> 3 s")
    var big = MailConfig()
    big.searchSeconds = 500
    big.maxResults = 9999
    check(big.budget == 60 && big.limit == 200, "Suche klemmt auch Werte im Speicher ein")
    if let c = old, let data = try? JSONEncoder().encode(c), let back = decode(String(decoding: data, as: UTF8.self)) {
        check(back.mail == c.mail, "Mail-Einstellungen überstehen Speichern und Laden")
    } else { check(false, "Mail-Einstellungen überstehen Speichern und Laden") }

    // Suche nutzt die Werte: Limit 5 -> genau 5, die neuesten
    let home = corpus(30)
    var five = MailConfig()
    five.maxResults = 5
    let r5 = MailSearch.lookup("p26wort", config: five, home: home.path)
    check(r5 == .found(r5.hits) && r5.hits.map(\.subject) == (0..<5).map { "Test \($0)" }, "Limit 5: genau 5, die neuesten (\(r5.hits.count))")
    check(MailSearch.lookup("p26wort", config: MailConfig(), home: home.path).hits.count == 20, "Standard: 20 Treffer")
    // Kleines Budget (1 s, Fake-Uhr +0,4 s je Abfrage): Teilergebnis mit Datum, Statuszeile „durchsucht bis …“
    var short = MailConfig()
    short.searchSeconds = 1
    var t = 0.0
    // Fake-Uhr +0,3 s: Start, Kopfzeilen, zwei Blöcke geprüft, dann vorbei
    let many = corpus(200)
    let cut = MailSearch.lookup("nirgendwo", config: short, home: many.path, clock: { t += 0.3; return t - 0.3 })
    try? FileManager.default.removeItem(at: many)
    if case .stopped(_, let scanned, let until) = cut {
        check(scanned > 0 && scanned < 200 && until != nil, "Budget 1 s: endet mit Teilergebnis (\(scanned) geprüft)")
    } else { check(false, "Budget 1 s: erwartet stopped, bekommen \(cut)") }
    var t2 = 0.0
    var long = MailConfig()
    long.searchSeconds = 60
    check(MailSearch.lookup("nirgendwo", config: long, home: home.path, clock: { t2 += 0.4; return t2 - 0.4 }) == .noMatch(scanned: 30),
          "Budget 60 s: alles geprüft")
    // Abbruch wirkt auch bei langem Budget sofort
    var asked = 0
    let started = Date()
    let stop = MailSearch.lookup("p26wort", config: long, home: home.path, isCancelled: { asked += 1; return asked > 1 })
    check(stop == .found([]) && Date().timeIntervalSince(started) < 1, "Abbruch bei 60 s Budget sofort")

    // Engine: Werte live aus der Config, Statuszeile beim Zeitbudget
    let (e, dir) = engine { $0.mail.enabled = true }
    e.mailAccess = { true }
    let seen = OSAllocatedUnfairLock<[MailConfig]>(initialState: [])
    e.mailRunner = { text, cfg, cancelled, progress in
        seen.withLock { $0.append(cfg) }
        return MailSearch.lookup(text, config: cfg, home: home.path, clock: { 0 }, isCancelled: cancelled, progress: progress)
    }
    func run(_ q: String) -> [SearchItem] {
        let u = Updates()
        _ = e.searchAsync(q, limit: 9) { u.add($0) }
        _ = waitFor { u.list.last?.first.map { $0.item.id != "mail:loading" } ?? false }
        Thread.sleep(forTimeInterval: 0.3)
        return u.list.last?.map(\.item) ?? []
    }
    let first = run("mail p26wort")
    check(seen.withLock { $0.last?.limit } == 20 && first.count == 9, "Engine: Standard-Werte, Leiste zeigt höchstens ihre Zeilen (\(first.count))")
    ConfigStore(directory: dir).update { $0.mail.maxResults = 5; $0.mail.searchSeconds = 7 }
    var second: [SearchItem] = []
    _ = waitFor(timeout: 8) { second = run("mail p26wort"); return second.count == 5 }
    check(seen.withLock { $0.last.map { $0.limit == 5 && $0.budget == 7 } } == true && second.count == 5,
          "Engine: geänderte Werte gelten ab der nächsten Suche, auch für dieselbe Eingabe (\(second.count))")
    e.mailRunner = { _, _, _, _ in .stopped([], scanned: 0, until: nil) }
    check(run("mail p26x").map(\.id) == ["mail:stopped"], "Zeitbudget vorbei: Statuszeile „Suche eingrenzen“")

    // Einstellungsseite und Doku
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    func src(_ p: String) -> String { (try? String(contentsOf: root.appendingPathComponent(p), encoding: .utf8)) ?? "" }
    let page = src("Sources/Gibby/Settings/MailPage.swift"), strings = src("Sources/Gibby/Settings/SettingsStrings.swift")
    check(page.contains("S(\"mail.seconds.hint\")") && page.contains("S(\"mail.results.hint\")")
          && page.contains("binder.number(MailConfig.resultsRange"),
          "Mail-Seite: zwei Zahlfelder mit Tooltip")
    check(strings.components(separatedBy: "\"mail.seconds.hint\"").count == 3 && strings.components(separatedBy: "\"mail.results.hint\"").count == 3,
          "Tooltips de und en")
    let readme = src("README.md"), docs = src("docs/README.md")
    check(readme.contains("Maximum search time") && readme.contains("Maximum results") && readme.contains("default 3 s")
          && !readme.contains("2.5 s"), "README nennt beide Einstellungen mit Standard")
    check(docs.contains("Maximale Suchdauer") && docs.contains("Maximale Treffer") && !docs.contains("2,5 s"), "docs/README nennt beide Einstellungen")
    try? FileManager.default.removeItem(at: home)
    try? FileManager.default.removeItem(at: dir)
}
