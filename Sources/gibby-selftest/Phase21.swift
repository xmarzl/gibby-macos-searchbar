import Foundation
import GibbyCore
import os

// Selbsttests Phase 21: Mail-Fehler sichtbar (P38). Nie echte Mails: Fake-Abfragen, erfundene Daten unter example.com.

@MainActor func runCorePhase21() {
    print("== core (Phase 21)")

    // Prädikat: nur Inhaltstyp emlx (Mail-Importer), jedes Wort in Betreff, Absender, Adresse oder Inhalt
    let q = MailSearch.query("Rechnung anna@") ?? ""
    check(q.hasPrefix(#"kMDItemContentType == "com.apple.mail.emlx" && ("#) && !q.contains("ContentTypeTree")
          && q.components(separatedBy: " && ").count == 3 && q.contains(#"kMDItemTextContent == "anna@*"cdw"#),
          "Prädikat: emlx, ein Block je Wort (\(q))")
    check(MailSearch.query("*") == #"kMDItemContentType == "com.apple.mail.emlx""# && MailSearch.query(" * ") == MailSearch.query("*")
          && MailSearch.query("* rechnung") == MailSearch.query("rechnung") && MailSearch.query("a*b")?.contains(#"a\*b*"#) == true,
          "Prädikat: Wort * passt auf jede Mail (Probe), Stern im Wort bleibt maskiert")
    // Präfix je Wort (rech findet Rechnung), UND über die Wörter, je Wort ODER über Betreff, Absender, Adresse, Inhalt
    let two = MailSearch.query("rech anna") ?? ""
    let blocks = two.components(separatedBy: " && ").dropFirst()
    check(blocks.count == 2 && blocks.allSatisfy { $0.components(separatedBy: " || ").count == 4 }
          && two.contains(#"kMDItemSubject == "rech*"cdw"#) && two.contains(#"kMDItemTextContent == "rech*"cdw"#)
          && two.contains(#"kMDItemAuthors == "anna*"cdw"#) && two.contains(#"kMDItemAuthorEmailAddresses == "*anna*"cd"#),
          "Prädikat: Präfix je Wort, UND über Wörter, ODER über Felder")
    check(MailSearch.lookup("   ") == .found([]) && MailSearch.lookup("x", limit: 0) == .found([]),
          "Ohne Wörter oder ohne Limit: keine Abfrage, leeres Ergebnis")

    // Ergebnis-Typ: Zeitlimit und leerer Index werden nicht gemerkt
    let m1 = MailMessage(path: "/tmp/p21.emlx", subject: "Beispiel", senderAddress: "anna@example.com",
                         date: Date(timeIntervalSince1970: 1_790_000_000))
    check(MailLookup(nil) == .timedOut && MailLookup([]) == .found([]) && MailLookup([m1]) == .found([m1]),
          "MailLookup aus Kurzform: nil = Zeitlimit")
    check(MailLookup.noMatch(indexed: 3).cacheable && MailLookup.noMatch(indexed: 3).hits == []
          && MailLookup.found([]).cacheable && !MailLookup.timedOut.cacheable && !MailLookup.notIndexed.cacheable,
          "Merken nur bei echtem Ergebnis")
    check(MailLookup.timedOut.hits == nil && MailLookup.notIndexed.hits == [] && MailLookup.found([m1]).hits == [m1],
          "Kurzform zurück: Treffer, nil = Zeitlimit")

    // Zustandsmaschine (rein)
    let res: (query: String, lookup: MailLookup) = ("rechnung", .timedOut)
    check(SearchEngine.mailStatus("rechnung", authorized: nil, result: res) == nil, "ungeprüft: keine Zeile")
    check(SearchEngine.mailStatus("rechnung", authorized: false, result: res) == .denied, "kein Recht: Statuszeile, auch mit altem Ergebnis")
    check(SearchEngine.mailStatus("rechnung", authorized: true, result: nil) == .searching
          && SearchEngine.mailStatus("andere", authorized: true, result: res) == .searching, "Recht, kein Ergebnis zur Eingabe: Suche läuft")
    check(SearchEngine.mailStatus("rechnung", authorized: true, result: res) == .done(.timedOut), "Ergebnis zur Eingabe: fertig")

    // Engine mit Fake-Abfrage: je Ergebnis genau eine Zeile mit Grund
    let (e, dir) = engine { $0.mail.enabled = true }
    let access = OSAllocatedUnfairLock(initialState: true)
    let answer = OSAllocatedUnfairLock<MailLookup>(initialState: .timedOut)
    let calls = OSAllocatedUnfairLock(initialState: 0)
    e.mailAccess = { access.withLock { $0 } }
    e.mailLookup = { _, _ in calls.withLock { $0 += 1 }; return answer.withLock { $0 } }
    func run(_ query: String) -> [SearchItem] {
        let u = Updates()
        _ = e.searchAsync(query, limit: 9) { u.add($0) }
        _ = waitFor { u.list.count >= 2 }
        return (u.list.last ?? []).map(\.item)
    }

    let timeout = run("mail rechnung")
    check(timeout.map(\.id) == ["mail:timeout"] && timeout.first?.action == .autocomplete("mail rechnung")
          && timeout.first?.title == L10n.t("item.mail.timeout") && timeout.first?.subtitle == L10n.t("item.mail.retry"),
          "Zeitlimit: Zeile „Zeitüberschreitung“, Enter versucht erneut (\(timeout.map(\.id)))")
    _ = run("mail rechnung")
    check(calls.withLock { $0 } == 2, "Zeitlimit wird nicht gemerkt (\(calls.withLock { $0 }))")

    answer.withLock { $0 = .notIndexed }
    let noIndex = run("mail rechnung")
    check(noIndex.map(\.id) == ["mail:noIndex"] && noIndex.first?.action == .openSettings(page: "mail")
          && noIndex.first?.subtitle == L10n.t("item.mail.noIndex.hint"),
          "Spotlight ohne Mails: Zeile mit Grund, Enter öffnet Einstellungen > Mail")
    _ = run("mail rechnung")
    check(calls.withLock { $0 } == 4, "leerer Index wird nicht gemerkt")

    answer.withLock { $0 = .found([]) }
    check(run("mail nichts").map(\.id) == ["mail:empty"], "nichts gefunden: Zeile „Keine Mail gefunden“")
    _ = e.searchAsync("mail nichts", limit: 9) { _ in }
    Thread.sleep(forTimeInterval: 0.4)
    check(calls.withLock { $0 } == 5 && e.search("mail nichts", limit: 9).map(\.item.id) == ["mail:empty"],
          "nichts gefunden wird gemerkt")

    answer.withLock { $0 = .noMatch(indexed: 1234) }
    let noMatch = run("mail xyz")
    check(noMatch.map(\.id) == ["mail:empty"] && noMatch.first?.title == L10n.t("item.mail.none")
          && noMatch.first?.subtitle.contains("1") == true && noMatch.first?.subtitle.contains("234") == true
          && noMatch.first?.subtitle.contains("xyz") == true && noMatch.first?.subtitle.contains("{") == false,
          "N Mails indexiert, keine passt: Zahl und Suchtext im Untertitel (\(noMatch.first?.subtitle ?? "-"))")
    answer.withLock { $0 = .noMatch(indexed: nil) }
    let some = run("mail xyz2")
    check(some.first?.subtitle == L10n.t("item.mail.noMatch.some", ["query": "xyz2"]), "Zählung zu langsam: Text ohne Zahl")

    answer.withLock { $0 = .found([m1]) }
    let hits = run("mail beispiel")
    check(hits.map(\.id) == ["mail:/tmp/p21.emlx"] && hits.first?.action == .mail(m1), "Erfolg: Treffer")

    access.withLock { $0 = false }
    let before = calls.withLock { $0 }
    let denied = run("mail anderes")
    check(denied.map(\.id) == ["mail:denied"] && denied.first?.action == .openSettings(page: "mail")
          && denied.first?.title == L10n.t("item.mail.denied") && calls.withLock { $0 } == before,
          "kein Recht: keine Abfrage, eine Zeile mit Weg zu Einstellungen > Mail (Assistent)")

    // Kurzform `mailSearch` setzt `mailLookup` (ältere Tests)
    access.withLock { $0 = true }
    e.mailSearch = { _, _ in nil }
    check(run("mail kurz").map(\.id) == ["mail:timeout"], "mailSearch nil = Zeitlimit-Zeile")

    // Diagnose der Einstellungsseite
    check(MailSearch.diagnosis(.count(0)) == L10n.t("mail.diag.none") && MailSearch.diagnosis(.denied) == L10n.t("mail.diag.denied")
          && MailSearch.diagnosis(.timedOut) == L10n.t("mail.diag.timeout") && MailSearch.diagnosis(.count(7)).contains("7")
          && !MailSearch.diagnosis(.count(7)).contains("{count}"), "Diagnose: Zahl oder Grund für 0")
    check(MailSearch.indexState(authorized: false) == .denied, "Diagnose ohne Recht: keine Zählung")

    // Keyword-Regel unverändert
    let (off, offDir) = engine { $0.mail.enabled = false }
    check(e.route("mail rechnung") == .mail("rechnung") && e.route("mail") == .standard("mail") && e.route("mail ") == .mail("")
          && off.route("mail rechnung") != .mail("rechnung"), "Keyword: mail <text>, aus = kein Mail-Route")
    check(!e.search("mail ", limit: 9).contains { $0.item.id.hasPrefix("mail:") }, "mail ohne Text: keine Mail-Zeile")

    for d in [dir, offDir] { try? FileManager.default.removeItem(at: d) }
}
