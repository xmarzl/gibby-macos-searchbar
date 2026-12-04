import Foundation
import GibbyCore
import os

// Selbsttests Phase 25 (P43): Mail-Suche direkt in den emlx-Dateien, ohne Spotlight. Nie echte Mails: alle Dateien
// sind synthetisch (temporäres Verzeichnis, Apple-Format: Byteanzahl-Zeile, Nachricht, Plist-Trailer), Daten unter example.com.

/// emlx im Apple-Format aus rohen Nachrichtenbytes.
private func emlx(_ message: [UInt8]) -> Data {
    let trailer = """
    <?xml version="1.0" encoding="UTF-8"?>
    <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
    <plist version="1.0">
    <dict>
    \t<key>flags</key>
    \t<integer>8590195713</integer>
    \t<key>subject</key>
    \t<string>trailerwort</string>
    </dict>
    </plist>

    """
    return Data("\(message.count)\n".utf8) + Data(message) + Data(trailer.utf8)
}

private func emlx(_ message: String) -> Data { emlx(Array(message.utf8)) }

/// Einfache Nachricht (LF-Zeilenenden).
private func plain(_ subject: String, from: String, date: String, id: String? = "x@example.com", body: String,
                   type: String = "text/plain; charset=utf-8", cte: String? = nil) -> String {
    var h = "From: \(from)\nTo: test@example.com\nSubject: \(subject)\nDate: \(date)\n"
    if let id { h += "Message-ID: <\(id)>\n" }
    h += "MIME-Version: 1.0\nContent-Type: \(type)\n"
    if let cte { h += "Content-Transfer-Encoding: \(cte)\n" }
    return h + "\n" + body + "\n"
}

private var fm: FileManager { .default }

private func write(_ data: Data, _ url: URL) {
    try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    fm.createFile(atPath: url.path, contents: data)
}

/// Alle Dateien unter `dir` (relativ), für „nichts gespeichert“.
private func listing(_ dir: URL) -> Set<String> {
    Set((fm.enumerator(atPath: dir.path)?.allObjects as? [String]) ?? [])
}

/// `n` gleichförmige Mails (neueste zuerst nach Index), ca. 1,5 KB Text je Mail.
private func bulk(_ n: Int, into messages: URL, base: Date) {
    let filler = String(repeating: "Lorem ipsum dolor sit amet, consectetur adipiscing elit. ", count: 25)
    let dates = DateFormatter()
    dates.locale = Locale(identifier: "en_US_POSIX")
    dates.dateFormat = "EEE, d MMM yyyy HH:mm:ss Z"
    for i in 0..<n {
        let dir = messages.appendingPathComponent("\(i / 1000)")
        let msg = plain("Nachricht \(i)", from: "Person \(i) <p\(i)@example.com>",
                        date: dates.string(from: base.addingTimeInterval(-3600 * Double(i))), id: "bulk.\(i)@example.com",
                        body: filler + " wort\(i % 50)")
        write(emlx(msg), dir.appendingPathComponent("\(i).emlx"))
    }
}

@MainActor func runCorePhase25() {
    print("== core (Phase 25)")
    runMailParser()
    runMailFiles()
    runMailEngine()
    runMailTiming()
}

// MARK: Parser (rein)

@MainActor private func runMailParser() {
    // RFC 2047: B und Q, UTF-8, Latin-1, Windows-1252, Leerraum zwischen Encoded Words entfällt
    check(MailParse.decodeWords("=?UTF-8?B?R3LDvMOfZQ==?=") == "Grüße", "RFC 2047: B, UTF-8")
    check(MailParse.decodeWords("=?iso-8859-1?q?Stra=DFe_gesperrt?=") == "Straße gesperrt", "RFC 2047: Q, Latin-1, _ = Leerzeichen")
    check(MailParse.decodeWords("=?windows-1252?Q?=80_Rechnung?=") == "€ Rechnung", "RFC 2047: Windows-1252")
    check(MailParse.decodeWords("=?UTF-8?Q?a?= \n =?UTF-8?B?Yg==?=") == "ab" && MailParse.decodeWords("x =?UTF-8?Q?a?= y") == "x a y",
          "RFC 2047: Leerraum zwischen Encoded Words entfällt, sonst bleibt er")
    check(MailParse.decodeWords("=?kaputt") == "=?kaputt" && MailParse.decodeWords("=?UTF-8?X?abc?=") == "=?UTF-8?X?abc?=",
          "RFC 2047: ungültige Wörter bleiben stehen")
    check(MailParse.decodeWords("=?UTF-8*de?Q?Hallo?=") == "Hallo", "RFC 2231: Sprache am Zeichensatz wird ignoriert")
    check(MailParse.value("M\u{00C3}\u{00BC}ller") == "Müller" && MailParse.value("M\u{00FC}ller") == "Müller",
          "8-Bit-Kopfzeile: UTF-8, sonst Windows-1252")

    // Gefaltete Kopfzeilen
    let h = MailParse.headers("Subject: =?UTF-8?Q?Projekt?=\r\n =?UTF-8?Q?_Bericht?=\r\n\tTeil 2\r\nFrom: a@example.com\r\nSubject: zweiter\r\n\r\nKörper: nein")
    check(MailParse.value(h["subject"] ?? "") == "Projekt Bericht Teil 2" && h["from"] == " a@example.com" && h["körper"] == nil,
          "Kopfzeilen: entfaltet, erster Eintrag gilt, Körper nicht (\(MailParse.value(h["subject"] ?? "")))")

    // Datum RFC 2822
    var utc = Calendar(identifier: .gregorian)
    utc.timeZone = TimeZone(identifier: "UTC")!
    func at(_ y: Int, _ mo: Int, _ d: Int, _ hh: Int, _ mi: Int = 0) -> Date {
        utc.date(from: DateComponents(year: y, month: mo, day: d, hour: hh, minute: mi))!
    }
    check(MailParse.date("Tue, 1 Dec 2026 10:00:00 +0100") == at(2026, 12, 1, 9), "Datum: +0100")
    check(MailParse.date("Tue, 01 Dec 2026 10:00:00 -0800 (PST)") == at(2026, 12, 1, 18), "Datum: -0800 mit Kommentar")
    check(MailParse.date("1 Dec 26 10:00 GMT") == at(2026, 12, 1, 10), "Datum: ohne Wochentag, zweistelliges Jahr, GMT")
    check(MailParse.date("Mon, 29 Feb 2016 23:59:59 +0530") == utc.date(from: DateComponents(year: 2016, month: 2, day: 29, hour: 18, minute: 29, second: 59)),
          "Datum: Schaltjahr, +0530")
    check(MailParse.date("Tue Dec  1 10:00:00 2026") == at(2026, 12, 1, 10), "Datum: asctime-Reihenfolge")
    check(MailParse.date("kaputt") == nil && MailParse.date("") == nil && MailParse.date("32 Dec 2026 10:00") == nil, "Datum: Unsinn -> nil")

    // Absender, Message-ID, Faltung für den Vergleich
    check(MailParse.sender("\"Müller, Anna\" <anna@example.com>") == ("Müller, Anna", "anna@example.com")
          && MailParse.sender("anna@example.com (Anna)") == ("Anna", "anna@example.com")
          && MailParse.sender("anna@example.com, bob@example.com") == ("", "anna@example.com"), "Absender: Name/Adresse")
    check(MailParse.messageID(" <a/b@example.com> (Kommentar)") == "a/b@example.com", "Message-ID ohne Klammern")
    check(MailParse.fold("Grüße") == "grusse" && MailParse.fold("GRÜSSE") == "grusse" && MailParse.fold("Straße") == "strasse"
          && MailParse.fold("Café") == "cafe" && MailParse.fold("Grüße") != "gruesse",
          "Faltung: Groß/Klein und Akzente weg, ß = ss; ü wird u, nicht ue")

    // emlx-Rahmen: Trailer ignoriert, abgeschnitten, ohne Zahl
    let one = [UInt8](emlx("Subject: a\n\nText\n"))
    check(MailParse.emlxMessage(one).map { String(decoding: $0, as: UTF8.self) } == "Subject: a\n\nText\n", "emlx: Trailer abgeschnitten")
    check(MailParse.emlxMessage(Array("9999\nSubject: kurz".utf8)).map { $0.count } == 13, "emlx: abgeschnittene Datei liefert, was da ist")
    check(MailParse.emlxMessage(Array("Subject: x\n".utf8)) == nil && MailParse.emlxMessage([]) == nil, "emlx: ohne Byteanzahl nil")

    // Textkörper: QP, base64, HTML, Multipart mit Anhang
    func body(_ s: String) -> String { MailParse.bodyText(MailParse.emlxMessage([UInt8](emlx(s)))!) }
    check(body(plain("q", from: "a@example.com", date: "", body: "Sch=F6ne Gr=FC=DFe, der Igel=\n kommt",
                     type: "text/plain; charset=iso-8859-1", cte: "quoted-printable")).contains("Schöne Grüße, der Igel kommt"),
          "Körper: quoted-printable, Latin-1, weicher Umbruch")
    let b64 = Data("Der Kranich fliegt über München".utf8).base64EncodedString(options: .lineLength64Characters)
    check(body(plain("b", from: "a@example.com", date: "", body: b64, cte: "base64")).contains("Kranich fliegt über München"),
          "Körper: base64, UTF-8")
    let html = body(plain("h", from: "a@example.com", date: "", body:
        "<html><head><title>Kopf</title><style>.x{color:red}</style></head><body><p>Die Eule&nbsp;schl&auml;ft &#8211; &#x263A;</p><script>var geheimscript=1</script></body></html>",
                          type: "text/html; charset=utf-8"))
    check(html.contains("Die Eule schläft – ☺") && !html.contains("geheimscript") && !html.contains("color") && !html.contains("<p>"),
          "Körper: nur HTML wird grob zu Text (\(html.trimmingCharacters(in: .whitespacesAndNewlines)))")
    let multi = body(multipartMessage())
    check(multi.contains("Plain Dachs") && !multi.contains("Marder") && !multi.contains("Wiesel") && !multi.contains("Otter")
          && !multi.contains("V2llc2Vs"), "Multipart: text/plain bevorzugt, Anhänge übersprungen (\(multi.trimmingCharacters(in: .whitespacesAndNewlines)))")

    // Kaputte Eingaben: kein Absturz
    var rng = SystemRandomNumberGenerator()
    for _ in 0..<200 {
        let junk = (0..<Int.random(in: 0..<400, using: &rng)).map { _ in UInt8.random(in: 0...255, using: &rng) }
        _ = MailParse.header(Array("\(junk.count + 7)\n".utf8) + junk, path: "/x")
        _ = MailParse.bodyText(ArraySlice(junk))
        _ = MailParse.decodeWords(String(decoding: junk, as: UTF8.self))
        _ = MailParse.date(String(decoding: junk, as: UTF8.self))
    }
    _ = MailParse.bodyText(ArraySlice(Array("Content-Type: multipart/mixed; boundary=\"Q\"\n\n--Q\nContent-Type: text/plain\nContent-Transfer-Encoding: base64\n\n@@@=".utf8)))
    check(true, "Zufallsbytes, kaputtes Multipart, kaputtes base64: kein Absturz")
}

private func multipartMessage() -> String {
    let pdf = Data("Wiesel im Anhang".utf8).base64EncodedString()
    return """
    From: Multi <multi@example.com>
    Subject: Multipart Test
    Date: Mon, 23 Nov 2026 12:00:00 +0000
    Message-ID: <multi@example.com>
    MIME-Version: 1.0
    Content-Type: multipart/mixed; boundary="XYZ"

    Vorspann
    --XYZ
    Content-Type: multipart/alternative; boundary=ALT

    --ALT
    Content-Type: text/plain; charset=utf-8

    Plain Dachs Text
    --ALT
    Content-Type: text/html; charset=utf-8

    <p>Html Marder</p>
    --ALT--
    --XYZ
    Content-Type: application/pdf; name=x.pdf
    Content-Transfer-Encoding: base64
    Content-Disposition: attachment; filename=x.pdf

    \(pdf)
    --XYZ
    Content-Type: text/plain
    Content-Disposition: attachment; filename=notiz.txt

    Otter im Anhang
    --XYZ--

    """
}

// MARK: Dateien (synthetischer Mail-Ordner)

@MainActor private func runMailFiles() {
    let home = tempDir().appendingPathComponent("p25-\(UUID().uuidString)")
    let v10 = home.appendingPathComponent("Library/Mail/V10")
    let msgs = v10.appendingPathComponent("ACC/INBOX.mbox/Data/1/Messages")
    try? fm.createDirectory(at: home.appendingPathComponent("Library/Mail/V9"), withIntermediateDirectories: true)
    let b64subject = "=?UTF-8?B?" + Data("Grüße aus Köln".utf8).base64EncodedString() + "?="
    write(emlx(plain(b64subject, from: "=?UTF-8?Q?J=C3=BCrgen_M=C3=BCller?= <juergen@example.com>",
                     date: "Tue, 01 Dec 2026 10:00:00 +0100", id: "abc/1@example.com", body: "Hallo Welt zebrafink")),
          msgs.appendingPathComponent("1.emlx"))
    let latin = Array("From: \"M".utf8) + [0xFC] + Array("ller, Anna\" <anna@example.com>\nSubject: =?ISO-8859-1?Q?Stra=DFe_gesperrt?=\nDate: 30 Nov 2026 08:00 -0500\nMessage-ID: <latin@example.com>\nContent-Type: text/plain; charset=iso-8859-1\nContent-Transfer-Encoding: quoted-printable\n\nSch=F6ne Gr=FC=DFe, der Igel=\n kommt\n".utf8)
    write(emlx(latin), msgs.appendingPathComponent("2.emlx"))
    let folded = "From: Bob <bob@example.com>\r\nSubject: =?UTF-8?Q?Projekt?=\r\n =?UTF-8?Q?_Bericht?=\r\n\tTeil 2\r\nDate: Wed, 2 Dec 2026 23:30:00 GMT\r\nMessage-ID: <folded@example.com>\r\n\r\nNur Kopf zaehlt\r\n"
    write(emlx(folded), msgs.appendingPathComponent("3.emlx"))
    let b64 = Data("Der Kranich fliegt über München".utf8).base64EncodedString(options: .lineLength64Characters)
    write(emlx(plain("Base64", from: "c@example.com", date: "Wed, 25 Nov 2026 09:00:00 +0000", id: "b64@example.com", body: b64, cte: "base64")),
          msgs.appendingPathComponent("4.emlx"))
    write(emlx(plain("Nur HTML", from: "d@example.com", date: "Thu, 26 Nov 2026 09:00:00 +0000", id: "html@example.com",
                     body: "<html><body><p>Die Eule&nbsp;schl&auml;ft</p><script>var geheimscript=1</script></body></html>",
                     type: "text/html; charset=utf-8")), msgs.appendingPathComponent("5.emlx"))
    write(emlx(multipartMessage()), msgs.appendingPathComponent("6.emlx"))
    write(emlx(plain("Teilweise geladen", from: "e@example.com", date: "Fri, 27 Nov 2026 09:00:00 +0000", id: nil, body: "Biber")),
          msgs.appendingPathComponent("7.partial.emlx"))
    write(emlx(plain("Anhangteil Biber", from: "e@example.com", date: "Fri, 27 Nov 2026 09:00:00 +0000", body: "Biber")),
          msgs.appendingPathComponent("7.2.emlxpart"))
    // kaputt: leer, Zufall ohne Zahl, abgeschnitten im Kopf, Byteanzahl größer als die Datei
    write(Data(), msgs.appendingPathComponent("8.emlx"))
    write(Data((0..<300).map { UInt8(truncatingIfNeeded: $0 &* 37) }), msgs.appendingPathComponent("9.emlx"))
    write(Data("5000\nSubject: Abgeschnitten Luchs\nFrom: x@example.com\nDa".utf8), msgs.appendingPathComponent("10.emlx"))
    write(Data(".hidden".utf8), msgs.appendingPathComponent(".versteckt.emlx"))
    // Symlinks aus dem Ordner heraus: Datei und Ordner, beide ignoriert
    let outside = home.appendingPathComponent("draussen")
    write(emlx(plain("Symlink Leopard", from: "f@example.com", date: "Sat, 28 Nov 2026 09:00:00 +0000", body: "Leopard")),
          outside.appendingPathComponent("geheim.emlx"))
    try? fm.createSymbolicLink(atPath: msgs.appendingPathComponent("link.emlx").path, withDestinationPath: outside.appendingPathComponent("geheim.emlx").path)
    try? fm.createSymbolicLink(atPath: v10.appendingPathComponent("ACC/Link.mbox").path, withDestinationPath: outside.path)

    func run(_ q: String, limit: Int = 20) -> MailLookup { MailSearch.lookup(q, limit: limit, home: home.path) }
    func subjects(_ r: MailLookup) -> [String] { r.hits.map(\.subject) }

    // Zählung: nur reguläre .emlx (auch .partial.emlx), keine Symlinks, keine versteckten, keine .emlxpart
    let scan = MailIndex.scan(home: home.path)
    check(scan.count == 10 && scan.path == v10.path, "Zählung: 10 .emlx ohne Symlinks, versteckte und .emlxpart (\(scan.count))")

    // Kopfdaten
    let first = run("zebrafink")
    let m = first.hits.first
    check(first == .found(first.hits) && first.hits.count == 1 && m?.subject == "Grüße aus Köln" && m?.senderName == "Jürgen Müller"
          && m?.senderAddress == "juergen@example.com" && m?.messageID == "abc/1@example.com",
          "Treffer: Betreff B-kodiert, Absender Q-kodiert, Message-ID (\(subjects(first)))")
    check(m?.url == "message://%3Cabc%2F1@example.com%3E", "message://-URL mit spitzen Klammern, / kodiert (\(m?.url ?? "-"))")
    check(run("igel").hits.first?.senderName == "Müller, Anna" && subjects(run("igel")) == ["Straße gesperrt"],
          "Latin-1: 8-Bit-Name, Q-kodierter Betreff, QP-Körper")
    check(subjects(run("projekt bericht teil")) == ["Projekt Bericht Teil 2"], "gefalteter Betreff mit CRLF")
    check(subjects(run("kranich münchen")) == ["Base64"], "base64-Körper")
    check(subjects(run("eule schlaft")) == ["Nur HTML"] && run("geheimscript") == .noMatch(scanned: 8), "HTML-only: Text ja, Skript nein")
    check(subjects(run("dachs")) == ["Multipart Test"] && run("marder").hits.isEmpty && run("wiesel").hits.isEmpty && run("otter").hits.isEmpty,
          "Multipart: text/plain gefunden, HTML-Alternative und Anhänge nicht")
    check(subjects(run("biber")) == ["Teilweise geladen"] && run("biber").hits.first?.url == nil, ".partial.emlx ja, .emlxpart nein; ohne ID keine URL")
    check(subjects(run("luchs")) == ["Abgeschnitten Luchs"], "abgeschnittene Datei: lesbarer Kopf zählt, kein Absturz")
    check(run("leopard") == .noMatch(scanned: 8) && run("trailerwort").hits.isEmpty, "Symlink-Datei und -Ordner ignoriert, Plist-Trailer nie durchsucht")

    // UND, Felder, Teilstring, Akzente
    check(subjects(run("grusse zebrafink")) == ["Grüße aus Köln"] && run("zebrafink kranich") == .noMatch(scanned: 8),
          "UND über Betreff und Körper; ein Wort fehlt -> nichts (mit Zahl durchsuchter Mails)")
    check(subjects(run("juergen@")) == ["Grüße aus Köln"] && subjects(run("JÜRGEN")) == ["Grüße aus Köln"] && subjects(run("jurg")) == ["Grüße aus Köln"],
          "Absender: Adresse und Name, Teilstring, ohne Groß/Klein und Akzente")
    check(Set(subjects(run("grusse"))) == ["Grüße aus Köln", "Straße gesperrt"] && run("gruesse").hits.isEmpty,
          "„grusse“ findet „Grüße“ (Betreff und Latin-1-Körper), „gruesse“ nicht (ü -> u)")
    check(run("welt\nzebra").hits.count == 1 && run("köln wel").hits.count == 1, "Wörter an Leerraum getrennt, Teilstring")

    // Reihenfolge nach Datum (nicht nach Dateizeit), neueste zuerst
    let all = run("example")
    let dates = all.hits.compactMap(\.date)
    check(all.hits.first?.subject == "Projekt Bericht Teil 2" && dates == dates.sorted(by: >) && all.hits.count == 8,
          "alle passenden neueste zuerst (\(subjects(all)))")

    // Ordnerzustände
    let empty = tempDir().appendingPathComponent("p25-leer-\(UUID().uuidString)")
    check(MailSearch.lookup("x", home: empty.path) == .noFolder, "kein ~/Library/Mail: Mail-Ordner nicht gefunden")
    if getuid() != 0 {
        try? fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: v10.path)
        check(run("x") == .noAccess, "Mail-Ordner nicht lesbar: kein Zugriff")
        try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: v10.path)
    }

    // 20er-Limit, Datum statt Dateizeit, Zwischenstände
    let series = v10.appendingPathComponent("SERIE/Messages")
    let base = Date(timeIntervalSince1970: 1_780_000_000)
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.dateFormat = "EEE, d MMM yyyy HH:mm:ss Z"
    for i in 1...30 {
        let url = series.appendingPathComponent("s\(i).emlx")
        write(emlx(plain("Serie \(i)", from: "s@example.com", date: f.string(from: base.addingTimeInterval(86400 * Double(i))), body: "seriewort")), url)
        try? fm.setAttributes([.modificationDate: base.addingTimeInterval(-86400 * Double(i))], ofItemAtPath: url.path)  // umgekehrt
    }
    var steps: [[String]] = []
    let limited = MailSearch.lookup("seriewort", home: home.path, progress: { steps.append($0.map(\.subject)) })
    check(limited.hits.count == 20 && subjects(limited) == (11...30).reversed().map { "Serie \($0)" } && limited == .found(limited.hits),
          "20er-Limit: die 20 neuesten nach Date-Kopf, nicht nach Dateizeit")
    check(!steps.isEmpty && steps.last == subjects(limited) && steps.allSatisfy { $0.count <= 20 }
          && zip(steps, steps.dropFirst()).allSatisfy { $1.starts(with: $0) }, "Zwischenstände wachsen, letzter = Ergebnis (\(steps.map(\.count)))")
    check(MailSearch.lookup("seriewort", limit: 3, home: home.path).hits.map(\.subject) == ["Serie 30", "Serie 29", "Serie 28"], "Limit 3")

    // Zeitbudget: Fake-Uhr (jede Abfrage +1 s), Budget 2,5 s -> genau ein Block geprüft
    let budgetHome = tempDir().appendingPathComponent("p25-budget-\(UUID().uuidString)")
    let bulkBase = Date(timeIntervalSince1970: 1_790_000_000)
    bulk(300, into: budgetHome.appendingPathComponent("Library/Mail/V10/B/Messages"), base: bulkBase)
    var ticks = 0.0
    let stopped = MailSearch.lookup("nirgendwo", home: budgetHome.path, clock: { ticks += 1; return ticks - 1 })
    if case .stopped(let hits, let scanned, let until) = stopped {
        check(hits.isEmpty && scanned > 0 && scanned < 300 && until == bulkBase.addingTimeInterval(-3600 * Double(scanned - 1)),
              "Zeitbudget: Abbruch nach einem Block, durchsucht bis zur ältesten geprüften Mail (\(scanned))")
    } else { check(false, "Zeitbudget: erwartet stopped, bekommen \(stopped)") }
    var ticks2 = 0.0
    let early = MailSearch.lookup("wort1", home: budgetHome.path, clock: { ticks2 += 1; return ticks2 - 1 })
    check(early.hits.count > 0 && early.hits.allSatisfy { $0.subject.hasPrefix("Nachricht ") } && early != .found(early.hits),
          "Zeitbudget: Treffer bis dahin bleiben (\(early.hits.count))")
    check(MailSearch.lookup("nirgendwo", home: budgetHome.path, budget: 0) == .stopped([], scanned: 0, until: nil), "Budget 0: nichts geprüft")
    check(MailSearch.lookup("nirgendwo", home: budgetHome.path) == .noMatch(scanned: 300), "Normales Budget: alle 300 geprüft")

    // Abbruch: nach zwei Abfragen gilt abgebrochen, keine Zwischenstände
    var asked = 0, progressed = false
    let cancelled = MailSearch.lookup("wort1", home: budgetHome.path, isCancelled: { asked += 1; return asked > 2 },
                                      progress: { _ in progressed = true })
    check(cancelled == .found([]) && !progressed, "Abbruch: leeres Ergebnis, keine Zwischenstände")
    let flag = OSAllocatedUnfairLock(initialState: false)
    DispatchQueue.global().asyncAfter(deadline: .now() + 0.02) { flag.withLock { $0 = true } }
    let t0 = Date()
    let fromOutside = MailSearch.lookup("nirgendwo", home: budgetHome.path, isCancelled: { flag.withLock { $0 } })
    check((fromOutside == .found([]) || fromOutside == .noMatch(scanned: 300)) && Date().timeIntervalSince(t0) < 2, "Abbruch von außen greift")

    // Nichts gespeichert: Mail-Ordner und TMPDIR unverändert
    let tmp = fm.temporaryDirectory
    let beforeTmp = Set((try? fm.contentsOfDirectory(atPath: tmp.path)) ?? []), beforeHome = listing(home)
    for q in ["zebrafink", "grusse", "nirgendwo", "seriewort"] { _ = run(q) }
    let afterTmp = Set((try? fm.contentsOfDirectory(atPath: tmp.path)) ?? [])
    check(listing(home) == beforeHome && afterTmp.subtracting(beforeTmp).isEmpty,
          "nichts gespeichert: keine neue Datei im Mail-Ordner und im TMPDIR (\(afterTmp.subtracting(beforeTmp).sorted()))")

    // Engine mit echtem Suchlauf im Fixture-Ordner: Treffer ohne Textkörper, nichts im Datenordner, nie gelernt
    let (e, dir) = engine { $0.mail.enabled = true }
    e.mailAccess = { true }
    let homePath = home.path
    e.mailScan = { MailSearch.lookup($0, home: homePath, isCancelled: $1, progress: $2) }
    e.flush()
    let beforeData = listing(dir)
    let u = Updates()
    _ = e.searchAsync("mail zebrafink", limit: 9) { u.add($0) }
    _ = waitFor { u.list.last?.first?.item.kind == .mail && u.list.last?.first?.item.id.hasPrefix("mail:/") == true }
    let item = u.list.last?.first?.item
    let large = item.flatMap { e.largeText(for: $0) } ?? ""
    check(item?.title == "Grüße aus Köln" && item?.subtitle.hasPrefix("Jürgen Müller · ") == true
          && ![item?.title, item?.subtitle, item?.argument, large].contains { ($0 ?? "").lowercased().contains("zebrafink") },
          "Treffer zeigt Betreff, Absender, Datum; kein Textkörper in Zeile, Argument oder großer Schrift")
    e.recordSelection(query: "mail zebrafink", itemID: item?.id ?? "")
    e.flush()
    let newData = listing(dir).subtracting(beforeData)
    let knowledge = (try? String(contentsOf: dir.appendingPathComponent("knowledge.json"), encoding: .utf8)) ?? ""
    check(newData.allSatisfy { !$0.contains("emlx") } && !knowledge.contains("emlx") && !knowledge.contains("Köln"),
          "Datenordner ohne Mail-Daten (neu: \(newData.sorted()))")
    try? fm.removeItem(at: dir)
    try? fm.removeItem(at: home)
    try? fm.removeItem(at: budgetHome)
}

// MARK: Leiste (Engine mit Fake-Suchlauf)

@MainActor private func runMailEngine() {
    let (e, dir) = engine { $0.mail.enabled = true }
    e.mailAccess = { true }
    let a = MailMessage(path: "/tmp/p25-a.emlx", subject: "Erste", senderAddress: "a@example.com", date: Date(timeIntervalSince1970: 1_790_000_000))
    let b = MailMessage(path: "/tmp/p25-b.emlx", subject: "Zweite", senderAddress: "b@example.com", date: Date(timeIntervalSince1970: 1_780_000_000))
    let answer = OSAllocatedUnfairLock<MailLookup>(initialState: .noFolder)
    e.mailScan = { _, _, progress in
        let r = answer.withLock { $0 }
        if case .found(let hits) = r, hits.count > 1 {
            progress(Array(hits.prefix(1)))
            Thread.sleep(forTimeInterval: 0.3)
        }
        return r
    }
    func run(_ q: String) -> [[SearchItem]] {
        let u = Updates()
        _ = e.searchAsync(q, limit: 9) { u.add($0) }
        _ = waitFor { (u.list.last?.count ?? 0) > 0 && u.list.last?.first?.item.id != "mail:loading" }
        Thread.sleep(forTimeInterval: 0.4)
        return u.list.map { $0.map(\.item) }
    }
    let none = run("mail p1").last ?? []
    check(none.map(\.id) == ["mail:noFolder"] && none.first?.title == L10n.t("item.mail.noFolder")
          && none.first?.action == .openSettings(page: "mail"), "Mail-Ordner nicht gefunden: eine Zeile, Enter öffnet Einstellungen")
    answer.withLock { $0 = .noAccess }
    check(run("mail p2").last?.map(\.id) == ["mail:denied"], "kein Zugriff auf den Ordner: Zeile wie ohne Festplattenvollzugriff")
    answer.withLock { $0 = .noMatch(scanned: 1234) }
    let empty = run("mail p3").last ?? []
    check(empty.map(\.id) == ["mail:empty"] && empty.first?.title == L10n.t("item.mail.none") && empty.first?.subtitle.contains("1") == true
          && empty.first?.subtitle.contains("234") == true && empty.first?.subtitle.contains("{") == false,
          "nichts passt: „Keine Mail gefunden“ mit „N Mails durchsucht“ (\(empty.first?.subtitle ?? "-"))")
    let until = Date(timeIntervalSince1970: 1_780_000_000)
    answer.withLock { $0 = .stopped([a], scanned: 5000, until: until) }
    let stopped = run("mail p4").last ?? []
    let day = until.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted).locale(Locale(identifier: L10n.language)))
    check(stopped.map(\.id) == ["mail:/tmp/p25-a.emlx", "mail:stopped"] && stopped.last?.title == L10n.t("item.mail.stopped", ["date": day])
          && stopped.last?.title.contains(day) == true && stopped.last?.action == .autocomplete("mail p4"),
          "Zeitbudget: Treffer plus „durchsucht bis <Datum> – Suche eingrenzen“ (\(stopped.last?.title ?? "-"))")
    for lang in ["de", "en"] {
        L10n.set(language: lang)
        let t = [L10n.t("item.mail.stopped", ["date": day]), L10n.t("item.mail.stopped.none"), L10n.t("item.mail.noFolder"),
                 L10n.t("item.mail.scanned", ["count": "3"]), L10n.t("item.mail.noFolder.hint")]
        check(t.allSatisfy { !$0.isEmpty && !$0.contains("{") && !$0.hasPrefix("item.") } && t[0].contains(day)
              && t.allSatisfy { !$0.lowercased().contains("spotlight") }, "Texte \(lang) vollständig, ohne Spotlight")
    }
    L10n.set(language: "de")
    answer.withLock { $0 = .stopped([], scanned: 0, until: nil) }
    check(run("mail p5").last?.map(\.id) == ["mail:stopped"], "Zeitbudget ohne Treffer: nur die Hinweiszeile")

    // Schrittweise: erst ein Treffer, dann beide; vollständiges Ergebnis wird gemerkt, Zeitbudget-Ergebnis nicht
    answer.withLock { $0 = .found([a, b]) }
    let lists = run("mail p6").map { $0.map(\.id) }
    check(lists.contains(["mail:/tmp/p25-a.emlx"]) && lists.last == ["mail:/tmp/p25-a.emlx", "mail:/tmp/p25-b.emlx"],
          "Treffer fließen schrittweise in die Leiste (\(lists))")
    check(e.search("mail p6", limit: 9).count == 2, "vollständiges Ergebnis bleibt für dieselbe Eingabe")
    check(!MailLookup.stopped([a], scanned: 1, until: nil).cacheable && !MailLookup.partial([a]).cacheable
          && !MailLookup.noFolder.cacheable && MailLookup.noMatch(scanned: 1).cacheable && MailLookup(nil) == .stopped([], scanned: 0, until: nil),
          "gemerkt nur vollständig: Zeitbudget, Zwischenstand und fehlender Ordner suchen neu")

    // Quellen: kein Spotlight, kein mdimport, keine Mail-Inhalte in Logs
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    func src(_ f: String) -> String { (try? String(contentsOf: root.appendingPathComponent(f), encoding: .utf8)) ?? "" }
    let core = src("Sources/GibbyCore/Mail.swift"), page = src("Sources/Gibby/Settings/MailPage.swift")
    let strings = src("Sources/Gibby/Settings/SettingsStrings.swift")
    check(!core.isEmpty && !(core + page).contains("MDQuery") && !(core + page).contains("mdimport") && !(core + page).contains("CoreServices")
          && !core.contains("print(") && !core.contains("Logger") && !core.contains("NSLog") && !core.contains("write(") && !core.contains("createFile"),
          "Mail-Suche: kein Spotlight, kein mdimport, kein Log, kein Schreiben")
    check(page.contains("hint: S(\"mail.files.hint\")") && !page.contains("settingsURL")
          && strings.contains("gibby liest die Mail-Dateien von Apple Mail nur lesend und speichert nichts.")
          && strings.contains("gibby reads the Apple Mail files read-only and stores nothing."),
          "Einstellungen: Zeile Mail-Dateien mit Tooltip (de + en), keine Spotlight-Knöpfe")
    try? fm.removeItem(at: dir)
}

// MARK: Zeitmessung (nur Ausgabe)

@MainActor private func runMailTiming() {
    for n in [700, 20_000] {
        let home = tempDir().appendingPathComponent("p25-zeit-\(n)-\(UUID().uuidString)")
        let base = Date(timeIntervalSince1970: 1_790_000_000)
        bulk(n, into: home.appendingPathComponent("Library/Mail/V10/Z/Messages"), base: base)
        func time(_ q: String) -> (TimeInterval, String) {
            let t = Date()
            let r = MailSearch.lookup(q, home: home.path)
            let what = switch r {
            case .found(let h): "\(h.count) Treffer"
            case .noMatch(let s): "0 Treffer, \(s) durchsucht"
            case .stopped(let h, let s, _): "Zeitbudget: \(h.count) Treffer, \(s) durchsucht"
            default: "\(r)"
            }
            return (Date().timeIntervalSince(t), what)
        }
        let scan = Date()
        let count = MailIndex.scan(home: home.path).count
        let tScan = Date().timeIntervalSince(scan)
        let subject = time("nachricht 1")
        let nothing = time("nirgendwo")
        let rare = time("wort7")
        print(String(format: "     Zeit %5d Mails: Zählung %.0f ms (%d); Betreff-Treffer %.0f ms (%@); kein Treffer %.0f ms (%@); Körper-Treffer %.0f ms (%@)",
                     n, tScan * 1000, count, subject.0 * 1000, subject.1, nothing.0 * 1000, nothing.1, rare.0 * 1000, rare.1))
        try? fm.removeItem(at: home)
    }
}
