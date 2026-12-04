import Foundation
import GibbyCore
import os

// Selbsttests Phase 21: Mail-Fehler sichtbar (P38). Nie echte Mails: Fake-Abfragen, erfundene Daten unter example.com.

@MainActor func runCorePhase21() {
    print("== core (Phase 21)")

    check(MailSearch.lookup("   ") == .found([]) && MailSearch.lookup("x", limit: 0) == .found([]),
          "Ohne Wörter oder ohne Limit: keine Abfrage, leeres Ergebnis")

    // Zustandsmaschine (rein)
    let res: (query: String, lookup: MailLookup) = ("rechnung", .noFolder)
    check(SearchEngine.mailStatus("rechnung", authorized: nil, result: res) == nil, "ungeprüft: keine Zeile")
    check(SearchEngine.mailStatus("rechnung", authorized: false, result: res) == .denied, "kein Recht: Statuszeile, auch mit altem Ergebnis")
    check(SearchEngine.mailStatus("rechnung", authorized: true, result: nil) == .searching
          && SearchEngine.mailStatus("andere", authorized: true, result: res) == .searching, "Recht, kein Ergebnis zur Eingabe: Suche läuft")
    check(SearchEngine.mailStatus("rechnung", authorized: true, result: res) == .done(.noFolder), "Ergebnis zur Eingabe: fertig")

    // Engine mit Fake-Abfrage: je Ergebnis genau eine Zeile mit Grund
    let (e, dir) = engine { $0.mail.enabled = true }
    let access = OSAllocatedUnfairLock(initialState: true)
    let answer = OSAllocatedUnfairLock<MailLookup>(initialState: .found([]))
    let calls = OSAllocatedUnfairLock(initialState: 0)
    e.mailAccess = { access.withLock { $0 } }
    e.mailLookup = { _, _ in calls.withLock { $0 += 1 }; return answer.withLock { $0 } }
    func run(_ query: String) -> [SearchItem] {
        let u = Updates()
        _ = e.searchAsync(query, limit: 9) { u.add($0) }
        _ = waitFor { u.list.count >= 2 }
        return (u.list.last ?? []).map(\.item)
    }

    answer.withLock { $0 = .found([]) }
    check(run("mail nichts").map(\.id) == ["mail:empty"], "nichts gefunden: Zeile „Keine Mail gefunden“")
    _ = e.searchAsync("mail nichts", limit: 9) { _ in }
    Thread.sleep(forTimeInterval: 0.4)
    check(calls.withLock { $0 } == 1 && e.search("mail nichts", limit: 9).map(\.item.id) == ["mail:empty"],
          "nichts gefunden wird gemerkt")

    let m1 = MailMessage(path: "/tmp/p21.emlx", subject: "Beispiel", senderAddress: "anna@example.com",
                         date: Date(timeIntervalSince1970: 1_790_000_000))
    answer.withLock { $0 = .found([m1]) }
    let hits = run("mail beispiel")
    check(hits.map(\.id) == ["mail:/tmp/p21.emlx"] && hits.first?.action == .mail(m1), "Erfolg: Treffer")

    access.withLock { $0 = false }
    let before = calls.withLock { $0 }
    let denied = run("mail anderes")
    check(denied.map(\.id) == ["mail:denied"] && denied.first?.action == .openSettings(page: "mail")
          && denied.first?.title == L10n.t("item.mail.denied") && calls.withLock { $0 } == before,
          "kein Recht: keine Abfrage, eine Zeile mit Weg zu Einstellungen > Mail (Assistent)")

    // Keyword-Regel unverändert
    let (off, offDir) = engine { $0.mail.enabled = false }
    check(e.route("mail rechnung") == .mail("rechnung") && e.route("mail") == .standard("mail") && e.route("mail ") == .mail("")
          && off.route("mail rechnung") != .mail("rechnung"), "Keyword: mail <text>, aus = kein Mail-Route")
    check(!e.search("mail ", limit: 9).contains { $0.item.id.hasPrefix("mail:") }, "mail ohne Text: keine Mail-Zeile")

    for d in [dir, offDir] { try? FileManager.default.removeItem(at: d) }
}
