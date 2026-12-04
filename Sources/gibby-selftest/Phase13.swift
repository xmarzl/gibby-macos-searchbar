import Foundation
import GibbyCore
import os

// Selbsttests Phase 13: Mails über Spotlight. Nie echte Mails: Fake-Suche und Fake-Attribute, erfundene Daten unter example.com.

@MainActor func runCorePhase13() {
    print("== core (Phase 13)")

    // Standard aus, Kachel mit Seite, tolerantes Decoding ohne Feld
    let d = GibbyConfig()
    check(!d.mail.enabled && d.mail.keyword == "mail" && !d.isEnabled(feature: "mail"), "Mails: Standard aus, Keyword mail")
    let old = try? JSONDecoder().decode(GibbyConfig.self, from: Data(#"{"hotkey":"option+space"}"#.utf8))
    check(old?.mail.enabled == false && old?.mail.keyword == "mail", "Mails: Config ohne Feld -> Standard")
    var t = d
    t.setEnabled(feature: "mail", true)
    check(t.mail.enabled && t.isEnabled(feature: "mail"), "Schalter mail")
    let tile = FeatureInfo.overview(d, workflows: []).first { $0.id == "mail" }
    check(tile?.enabled == false && tile?.settingsPage == "mail" && SettingsPage.all.map(\.id).contains("mail"),
          "Übersicht: Kachel Mails (aus) mit eigener Seite")

    // Abfrage-Aufbau: Wörter UND, je Wort Betreff/Name/Adresse/Inhalt ODER, ohne Groß/Klein und Akzente
    let q = MailSearch.query("  Rechnung   anna@ ") ?? ""
    check(q.hasPrefix(#"kMDItemContentType == "com.apple.mail.emlx" && "#), "Abfrage: nur com.apple.mail.emlx")
    check(q.contains(#"(kMDItemSubject == "Rechnung*"cdw || kMDItemAuthors == "Rechnung*"cdw || kMDItemAuthorEmailAddresses == "*Rechnung*"cd || kMDItemTextContent == "Rechnung*"cdw)"#)
          && q.contains(#"kMDItemAuthorEmailAddresses == "*anna@*"cd"#) && q.components(separatedBy: ") && (").count == 2,
          "Abfrage: zwei Wörter UND-verknüpft, Betreff, Absender (Name, Adresse), Inhalt")
    check(MailSearch.query("a\"b*c")?.contains(#"kMDItemSubject == "a\"b\*c*"cdw"#) == true, "Abfrage: Anführungszeichen und Stern maskiert")
    check(MailSearch.query("   ") == nil && MailSearch.query("") == nil, "Abfrage: ohne Wörter keine Abfrage")

    // Treffer-Mapping aus Fake-Attributen
    let received = Date(timeIntervalSince1970: 1_790_000_000)
    let m = MailSearch.message(path: "/tmp/1.emlx", attributes: [
        "kMDItemSubject": "Ihre Rechnung", "kMDItemAuthors": ["Anna Beispiel"],
        "kMDItemAuthorEmailAddresses": ["anna@example.com"], "com_apple_mail_dateReceived": received,
        "kMDItemContentCreationDate": Date(timeIntervalSince1970: 1), "com_apple_mail_messageID": "<abc.1@example.com>",
    ])
    check(m.subject == "Ihre Rechnung" && m.senderName == "Anna Beispiel" && m.senderAddress == "anna@example.com"
          && m.date == received && m.messageID == "abc.1@example.com" && m.path == "/tmp/1.emlx",
          "Mapping: Betreff, Absender, Empfangsdatum, Message-ID ohne Klammern")
    check(m.sender == "Anna Beispiel" && m.senderLine == "Anna Beispiel <anna@example.com>", "Absender: Name, kopiert mit Adresse")
    let bare = MailSearch.message(path: "/tmp/2.emlx", attributes: [
        "kMDItemDisplayName": "Ohne Betreff-Feld", "kMDItemAuthorEmailAddresses": ["bob@example.com"],
        "kMDItemContentCreationDate": received,
    ])
    check(bare.subject == "Ohne Betreff-Feld" && bare.sender == "bob@example.com" && bare.senderLine == "bob@example.com"
          && bare.date == received && bare.messageID.isEmpty && bare.url == nil,
          "Mapping: Anzeigename statt Betreff, Adresse statt Name, Erstelldatum, ohne Message-ID keine URL")
    check(MailSearch.message(path: "/tmp/3.emlx", attributes: [:]).subject.isEmpty, "Mapping: leere Attribute")

    // URL-Bildung inkl. Escaping
    check(m.url == "message://%3Cabc.1@example.com%3E", "URL: message://%3C<id>%3E (\(m.url ?? "-"))")
    check(MailMessage.url(messageID: " <a/b%c d?e#f>g@example.com> ") == "message://%3Ca%2Fb%25c%20d%3Fe%23f%3Eg@example.com%3E",
          "URL: /, %, Leerzeichen, ?, #, > kodiert")
    check(MailMessage.url(messageID: "x+y=z$1@example.com") == "message://%3Cx+y=z$1@example.com%3E", "URL: erlaubte Zeichen bleiben")
    check(MailMessage.url(messageID: "") == nil && MailMessage.url(messageID: "<>") == nil, "URL: ohne ID nil")

    // Router nur nach dem Keyword, nur wenn an
    let (off, offDir) = engine { _ in }
    check(off.route("mail rechnung") != .mail("rechnung"), "Router: Funktion aus -> kein Mail-Route")
    let (e, eDir) = engine { $0.mail.enabled = true; $0.learning.suggestWhenEmpty = true }
    check(e.route("mail rechnung") == .mail("rechnung") && e.route("MAIL Anna Beispiel") == .mail("Anna Beispiel")
          && e.route("mail ") == .mail("") && e.route("mail") == .standard("mail") && e.route("rechnung") == .standard("rechnung"),
          "Router: mail <text> -> Mails, sonst Standard")
    let (custom, customDir) = engine { $0.mail.enabled = true; $0.mail.keyword = "post" }
    check(custom.route("post anna") == .mail("anna") && custom.route("mail anna") != .mail("anna"), "Router: Keyword konfigurierbar")
    check(e.search("? mai", limit: 50).contains { $0.item.title == "mail" }, "Hilfe `?` listet mail")

    // Fake-Suche: zählt Aufrufe, unsortiert, Daten erfunden
    let calls = OSAllocatedUnfairLock<[String]>(initialState: [])
    let older = MailMessage(path: "/tmp/old.emlx", subject: "Alte Rechnung", senderName: "Anna Beispiel",
                            senderAddress: "anna@example.com", date: Date(timeIntervalSince1970: 1_700_000_000), messageID: "old@example.com")
    let newer = MailMessage(path: "/tmp/new.emlx", subject: "Neue Rechnung", senderAddress: "bob@example.com",
                            date: Date(timeIntervalSince1970: 1_790_000_000))
    let access = OSAllocatedUnfairLock(initialState: false)
    e.mailAccess = { access.withLock { $0 } }
    e.mailSearch = { text, _ in calls.withLock { $0.append(text) }; return [older, newer] }
    func run(_ query: String) -> [SearchResult] {
        let u = Updates()
        _ = e.searchAsync(query, limit: 9) { u.add($0) }
        _ = waitFor { u.list.count >= 2 }
        return u.list.last ?? []
    }

    // Ohne Recht: keine Abfrage, keine Treffer, genau eine Statuszeile (P38)
    let denied = run("mail rechnung")
    check(denied.map(\.item.id) == ["mail:denied"] && calls.withLock { $0 }.isEmpty,
          "ohne Festplattenvollzugriff: keine Abfrage, nur die Statuszeile (\(denied.map(\.item.id)))")

    // Mit Recht: neueste zuerst, Betreff, Absender und Datum, Icon der Mail-App
    access.withLock { $0 = true }
    let hits = run("mail rechnung")
    let first = hits.first?.item
    check(hits.map(\.item.title) == ["Neue Rechnung", "Alte Rechnung"] && hits.allSatisfy { $0.item.kind == .mail },
          "Treffer neueste zuerst (\(hits.map(\.item.title)))")
    check(first?.icon == .app(bundleID: "com.apple.mail") && first?.action == .mail(newer) && first?.id == "mail:/tmp/new.emlx"
          && first?.subtitle.hasPrefix("bob@example.com · ") == true && hits.last?.item.subtitle.hasPrefix("Anna Beispiel · ") == true
          && (first?.subtitle.count ?? 0) > "bob@example.com · ".count,
          "Treffer: Absender und Datum im Untertitel, Mail-Icon, Aktion mit Message")
    check(calls.withLock { $0 } == ["rechnung"], "eine Abfrage mit dem Text nach dem Keyword")
    _ = e.searchAsync("mail rechnung", limit: 9) { _ in }
    Thread.sleep(forTimeInterval: 0.4)
    check(e.search("mail rechnung", limit: 9).count == 2 && calls.withLock { $0.count } == 1,
          "gleiche Eingabe: Treffer aus dem Speicher, keine neue Abfrage")

    // Leere Ergebnisse: eine Zeile „Keine Mails gefunden“
    e.mailSearch = { text, _ in calls.withLock { $0.append(text) }; return [] }
    let none = run("mail xyz")
    check(none.map(\.item.id) == ["mail:empty"], "keine Treffer: eine Zeile (\(none.map(\.item.id)))")

    // Debounce: schnelle Eingaben -> nur die letzte fragt Spotlight
    calls.withLock { $0 = [] }
    let u = Updates()
    for s in ["mail a", "mail an", "mail ann"] { _ = e.searchAsync(s, limit: 9) { u.add($0) } }
    _ = waitFor { calls.withLock { !$0.isEmpty } }
    Thread.sleep(forTimeInterval: 0.4)
    check(calls.withLock { $0 } == ["ann"], "Debounce: nur die letzte Eingabe fragt (\(calls.withLock { $0 }))")

    // Abbruch: laufende Abfrage sieht isCancelled
    let sawCancel = OSAllocatedUnfairLock(initialState: false)
    e.mailSearch = { _, isCancelled in
        let end = Date().addingTimeInterval(2)
        while !isCancelled(), Date() < end { Thread.sleep(forTimeInterval: 0.01) }
        let cancelled = isCancelled()
        sawCancel.withLock { $0 = cancelled }
        return []
    }
    let token = e.searchAsync("mail langsam", limit: 9) { _ in }
    Thread.sleep(forTimeInterval: 0.35)
    token.cancel()
    check(waitFor { sawCancel.withLock { $0 } }, "Abbruch erreicht die laufende Spotlight-Abfrage")

    // Nie im Standardmodus
    e.mailSearch = { _, _ in [older, newer] }
    _ = run("mail neu")
    let std = Updates()
    _ = e.searchAsync("rechnung", limit: 9) { std.add($0) }
    Thread.sleep(forTimeInterval: 0.4)
    check(std.list.allSatisfy { $0.allSatisfy { $0.item.kind != .mail } } && e.search("neue rechnung", limit: 9).allSatisfy { $0.item.kind != .mail },
          "Standardmodus zeigt nie Mails")

    // Universal Actions: Betreff und Absender kopieren
    if let item = first {
        let kinds = e.actions(for: item)?.actions.map(\.kind) ?? []
        check(kinds == [.copyValue("Neue Rechnung"), .copyValue("bob@example.com")], "Aktionen: Betreff, Absender kopieren (\(kinds))")
        let annaItem = hits.last!.item
        check(e.actions(for: annaItem)?.actions.map(\.kind) == [.copyValue("Alte Rechnung"), .copyValue("Anna Beispiel <anna@example.com>")],
              "Aktionen: Absender mit Name und Adresse")
    }

    // Nie lernen, nie in Leer-Vorschlägen
    e.recordSelection(query: "mail rechnung", itemID: "mail:/tmp/new.emlx")
    e.recordSelection(query: "rechnung", itemID: first?.id ?? "mail:/tmp/new.emlx")
    e.flush()
    check(e.knowledgeCounts == (0, 0) && e.learnedEntries().isEmpty, "Mail-Treffer werden nie gelernt")
    check(e.search("", limit: 9).allSatisfy { $0.item.kind != .mail }, "Leer-Vorschläge ohne Mails")
    let knowledge = (try? String(contentsOf: eDir.appendingPathComponent("knowledge.json"), encoding: .utf8)) ?? ""
    check(!knowledge.contains("emlx") && !knowledge.contains("Rechnung"), "knowledge.json ohne Mail-Daten")

    for dir in [offDir, eDir, customDir] { try? FileManager.default.removeItem(at: dir) }
}
