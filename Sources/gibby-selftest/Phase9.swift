import Foundation
import GibbyCore
import os

// Selbsttests Phase 9: Kontakte (Fake-Quelle, nie das echte Adressbuch) und Musik (Fake-Player, nie AppleScript an Music).
// Nur erfundene Beispieldaten unter example.com/example.org.

/// Feste Kontaktliste statt CNContactStore.
struct FakeContacts: ContactSource {
    func contacts() throws -> [Contact] {
        [
            Contact(id: "A1:ABPerson", name: "Anna Beispiel", organization: "Beispiel GmbH",
                    emails: ["anna.beispiel@example.com"], phones: ["+49 (0)170 1234567"],
                    addresses: ["Musterstraße 1, 12345 Musterstadt"]),
            Contact(id: "B2:ABPerson", name: "Jürgen Müller", organization: "Bäckerei Süß", nickname: "Jupp",
                    emails: ["juergen@example.org"]),
            Contact(id: "C3:ABPerson", name: "", organization: "Example Labs", phones: ["030 5550100 x56"]),
        ]
    }
}

/// Musik-Player ohne AppleScript. Zählt Abfragen, damit „nicht laufend“ prüfbar ist.
final class FakeMusic: MusicPlayer, @unchecked Sendable {
    let running: Bool, authorized: Bool, error: MusicError?
    private let calls = OSAllocatedUnfairLock(initialState: 0)
    init(running: Bool, authorized: Bool = true, error: MusicError? = nil) {
        self.running = running
        self.authorized = authorized
        self.error = error
    }
    var isRunning: Bool { running }
    var isAuthorized: Bool { authorized }
    var queries: Int { calls.withLock { $0 } }

    func nowPlaying() -> Result<NowPlaying?, MusicError> {
        calls.withLock { $0 += 1 }
        if let error { return .failure(error) }
        return .success(NowPlaying(title: "Beispieltitel", artist: "Beispielband", album: "Beispielalbum", playing: true))
    }

    func search(_ query: String, isCancelled: () -> Bool) -> Result<[MusicHit], MusicError> {
        calls.withLock { $0 += 1 }
        if let error { return .failure(error) }
        return .success([MusicHit(kind: .track, id: "T1", title: "Jazz am Morgen", detail: "Beispielband"),
                MusicHit(kind: .album, id: "Jazz Sammlung", title: "Jazz Sammlung", detail: "Beispielband"),
                MusicHit(kind: .playlist, id: "P1", title: "Jazz-Mix")])
    }
}

@MainActor func runCorePhase9() {
    print("== core (Phase 9)")
    let fm = FileManager.default

    // Config: Kontakte aus, Musik an; alte Config ohne die Felder bekommt die Defaults
    let d = GibbyConfig()
    check(!d.contacts.enabled && d.contacts.keyword == "contact" && d.music.enabled && d.music.keyword == "music",
          "Defaults: Kontakte aus (contact), Musik an (music)")
    let old = try? JSONDecoder().decode(GibbyConfig.self, from: Data(#"{"hotkey":"option+space"}"#.utf8))
    check(old?.contacts == d.contacts && old?.music == d.music, "alte Config ohne contacts/music -> Defaults")
    var t = d
    t.setEnabled(feature: "contacts", true)
    t.setEnabled(feature: "music", false)
    check(t.contacts.enabled && !t.music.enabled && t.isEnabled(feature: "contacts") && !t.isEnabled(feature: "music"),
          "Schalter contacts/music")
    let tiles = FeatureInfo.overview(d, workflows: [])
    check(tiles.suffix(2).map(\.id) == ["contacts", "music"] && tiles.suffix(2).map(\.enabled) == [false, true]
          && tiles.suffix(2).allSatisfy { SettingsPage.all.map(\.id).contains($0.settingsPage) }, "Übersicht: Kontakte und Musik mit Seite")

    // Routing Musik: nur mit Player der App
    let (plain, plainDir) = engine { _ in }
    check(plain.route("music") == .standard("music") && plain.route("music jazz") == .standard("music jazz"),
          "ohne Player kein Musik-Routing")
    let (m, mDir) = engine { _ in }
    let player = FakeMusic(running: true)
    m.music = player
    check(m.route("music") == .standard("music") && m.route("music jazz") == .music("jazz") && m.route("MUSIC Jazz") == .music("Jazz"),
          "Route music, music jazz")
    check(m.search("?", limit: 100).contains { $0.item.title == "music" }, "? listet music")
    let (mk, mkDir) = engine { $0.music.keyword = "mu" }
    mk.music = player
    check(mk.route("mu x") == .music("x") && mk.route("music x") == .standard("music x"), "Musik-Keyword konfigurierbar")
    let (moff, moffDir) = engine { $0.music.enabled = false }
    moff.music = player
    check(moff.route("music") == .standard("music"), "Musik aus -> kein Routing")

    // Musik: Befehle, aktueller Titel, Mediathek (Fake)
    let base = m.search("music ", limit: 9).map(\.item.action)
    check(base.prefix(6) == MusicCommand.allCases.map { .music($0) }[...] && base.last == .openApp(path: AppleMusic.appPath),
          "music: Befehle und Musik öffnen sofort")
    let u = Updates()
    _ = m.searchAsync("music ", limit: 9) { u.add($0) }
    _ = u.done.wait(timeout: .now() + 3)
    let now = u.list.last?.first?.item
    check(u.list.count == 2 && now?.title == "Beispieltitel" && now?.subtitle == "Läuft · Beispielband · Beispielalbum"
          && now?.action == .music(.playPause), "music: aktueller Titel zuerst (\(now?.title ?? "-"))")
    check(m.search("music next", limit: 9).first?.item.action == .music(.next)
          && m.search("music pause", limit: 9).first?.item.action == .music(.playPause)
          && m.search("music leiser", limit: 9).first?.item.action == .music(.volumeDown), "music next/pause/leiser -> Befehl")
    check(m.search("music jazz", limit: 9).first?.item.title == "Suche in der Mediathek …", "music jazz: lädt …")
    let u2 = Updates()
    _ = m.searchAsync("music jazz", limit: 9) { u2.add($0) }
    _ = u2.done.wait(timeout: .now() + 3)
    let hits = u2.list.last?.map(\.item.action) ?? []
    check(hits == [.musicPlay(kind: .track, id: "T1"), .musicPlay(kind: .album, id: "Jazz Sammlung"), .musicPlay(kind: .playlist, id: "P1")],
          "music jazz: Titel, Album, Playlist (\(hits.count))")
    check(m.search("music jazz", limit: 9).first?.item.subtitle == "Titel · Beispielband", "Treffer im Cache, Untertitel mit Art")
    let closed = FakeMusic(running: false)
    m.music = closed
    let off = m.search("music jazz", limit: 9).map(\.item.action)
    _ = m.searchAsync("music ", limit: 9) { _ in }
    RunLoop.main.run(until: Date().addingTimeInterval(0.4))
    check(off == [.openApp(path: AppleMusic.appPath)] && closed.queries == 0
          && !m.search("music ", limit: 9).contains { $0.item.id == "music:now" }, "Musik zu: keine Abfrage, nur Musik öffnen")

    // Ohne Recht: keine Abfrage, Zeile „Musik freigeben“ (Enter fragt an); Fehler sichtbar und nicht gecacht
    func run(_ e: SearchEngine, _ q: String) -> [SearchItem] {
        let u = Updates()
        _ = e.searchAsync(q, limit: 9) { u.add($0) }
        _ = u.done.wait(timeout: .now() + 3)
        return u.list.last?.map(\.item) ?? []
    }
    let locked = FakeMusic(running: true, authorized: false)
    m.music = locked
    let lockedNow = run(m, "music "), lockedJazz = run(m, "music jazz2")
    check(lockedNow.first?.action == .musicAccess && lockedNow.first?.title == "Musik freigeben"
          && lockedJazz.last?.action == .musicAccess && locked.queries == 0, "ohne Recht: Musik freigeben, keine Abfrage")
    let slow = FakeMusic(running: true, error: .timedOut)
    m.music = slow
    let timeout = run(m, "music jazz3")
    _ = run(m, "music jazz3")
    check(timeout.last?.title == "Musik antwortet nicht" && slow.queries == 2, "Zeitlimit: Fehlerzeile, nicht gecacht (\(slow.queries) Läufe)")
    let broken = FakeMusic(running: true, error: .failed("Beispielfehler"))
    m.music = broken
    check(run(m, "music ").first?.subtitle == "Beispielfehler", "Fehler von osascript sichtbar")
    check(MusicError.from((1, "", "0:10: execution error: Not authorized (-1743)")) == .denied
          && MusicError.from((124, "", "")) == .timedOut && MusicError.from((1, "", "0:1: execution error: kaputt (-2700)")) == .failed("kaputt (-2700)"),
          "osascript-Fehler zugeordnet")
    m.music = player
    check(m.keywordConflict("music", ignoring: "wf-music") == "Musik", "Workflow-Keyword music: belegt durch Musik")

    // AppleScript: Eingaben nur als argv, nie im Skripttext (Probe ohne Musik-App)
    let probe = "on run argv\nreturn item 1 of argv\nend run"
    check(MusicScript.arguments(MusicScript.play, ["track", "x"]) == ["-e", MusicScript.play, "--", "track", "x"],
          "osascript: Quelle per -e, Eingaben nach --")
    for evil in [#"a"b"#, #"back\slash\"#, "zeile1\nzeile2", #"" & (do shell script "touch INJ9") & ""#, "-e x", "ä ö ü ß"] {
        let r = MusicScript.run(probe, [evil])
        check(r.status == 0 && r.output == evil, "argv unverändert: \(evil.debugDescription)")
    }
    check(!fm.fileExists(atPath: "INJ9"), "kein Befehl aus der Eingabe ausgeführt")
    check(MusicScript.command(.next) == #"tell application id "com.apple.Music" to next track"#
          && !MusicScript.play.contains("\\(") && MusicScript.play.hasPrefix("on run argv"), "Befehle fest, play liest argv")
    let us = "\u{1F}", rs = "\u{1E}"
    let parsedHits = MusicScript.parseHits("track\(us)id1\(us)Ti\"tel\nzwei\(us)Band\(rs)album\(us)A\(us)A\(us)X\(rs)album\(us)a\(us)a\(us)Y")
    check(parsedHits.map(\.title) == ["Ti\"tel\nzwei", "A"], "Treffer zerlegt, Alben ohne Doppelte")

    // Kontakte: Fake-Quelle, Funktion aus -> nichts
    let (c, cDir) = engine { $0.contacts.enabled = true }
    c.contacts.reload(from: FakeContacts())
    check(waitFor { c.contacts.count == 3 }, "Fake-Kontakte geladen (\(c.contacts.count))")
    func contact(_ e: SearchEngine, _ q: String) -> [String] { e.search(q, limit: 9).filter { $0.item.kind == .contact }.map(\.item.title) }
    check(contact(c, "anna") == ["Anna Beispiel"] && c.search("anna", limit: 9).first?.item.action == .contact(id: "A1:ABPerson"),
          "Standard: Name -> Kontakt, Enter öffnet ihn")
    check(contact(c, "beispiel gmbh") == ["Anna Beispiel"] && contact(c, "example labs") == ["Example Labs"], "Standard: Firma")
    check(contact(c, "jurgen") == ["Jürgen Müller"] && contact(c, "juergen mueller") == ["Jürgen Müller"]
          && contact(c, "baeckerei") == ["Jürgen Müller"] && contact(c, "jupp") == ["Jürgen Müller"], "Umlaute und Spitzname")
    check(contact(c, "beispiel@example").isEmpty, "Standard: keine Suche in E-Mail")
    check(c.route("contact anna") == .contacts("anna"), "Route contact")
    check(contact(c, "contact beispiel@example") == ["Anna Beispiel"] && contact(c, "contact juergen@") == ["Jürgen Müller"],
          "Keyword: E-Mail")
    check(contact(c, "contact 0170 123") == ["Anna Beispiel"] && contact(c, "contact 5550100") == ["Example Labs"], "Keyword: Telefon")
    check(c.search("mus", limit: 9).first?.item.kind == .application, "Kontakte unter Apps")
    check(c.search("?", limit: 100).contains { $0.item.title == "contact" }, "? listet contact")
    let (ck, ckDir) = engine { $0.contacts.enabled = true; $0.contacts.keyword = "kontakt" }
    check(ck.route("kontakt x") == .contacts("x") && ck.route("contact x") == .standard("contact x"), "Kontakt-Keyword konfigurierbar")
    let (coff, coffDir) = engine { _ in }
    coff.contacts.reload(from: FakeContacts())
    check(waitFor { coff.contacts.count == 3 } && contact(coff, "anna").isEmpty && coff.route("contact anna") == .standard("contact anna"),
          "Kontakte aus -> keine Treffer, kein Routing")

    // Universal Actions für Kontakte
    let anna = c.search("anna", limit: 9).first { $0.item.kind == .contact }!.item
    let found = c.actions(for: anna)
    let kinds = found?.actions.map(\.kind) ?? []
    check(found?.subject == .contact(try! FakeContacts().contacts()[0]), "Kontakt: Objekt ist der Kontakt")
    check(ContactIndex.dial("+49 (0)170 1234567") == ("+491701234567", nil) && ContactIndex.dial("030 1234 x56") == ("0301234", "56")
          && ContactIndex.dial("+1 555 0100 ext. 7") == ("+15550100", "7") && ContactIndex.dial("0301234,99") == ("0301234", "99"),
          "Nummern: (0) entfernt, Durchwahl getrennt")
    check(kinds.prefix(6) == [.link("addressbook://A1:ABPerson"), .link("mailto:anna.beispiel@example.com"),
                              .link("tel:+491701234567"), .link("sms:+491701234567"),
                              .link("maps://?q=Musterstra%C3%9Fe%201,%2012345%20Musterstadt"),
                              .copyValue("anna.beispiel@example.com")][...]
          && kinds.contains(.copyValue("+49 (0)170 1234567")), "Kontakt: öffnen, E-Mail, Anrufen, Nachricht, Karten, Kopieren")
    check(found?.actions.map(\.title).prefix(3) == ["In Kontakte öffnen", "E-Mail an anna.beispiel@example.com", "+49 (0)170 1234567 anrufen"][...],
          "Kontakt-Aktionen: Titel de")
    let jupp = c.search("jupp", limit: 9).first { $0.item.kind == .contact }!.item
    check(c.actions(for: jupp)?.actions.map(\.kind).contains(.link("imessage:juergen@example.org")) == true,
          "ohne Nummer: Nachricht per iMessage an die E-Mail")
    let labs = c.search("example labs", limit: 9).first { $0.item.kind == .contact }!.item
    let labKinds = c.actions(for: labs)?.actions.map(\.kind) ?? []
    check(labKinds.contains(.link("tel:0305550100;ext=56")) && labKinds.contains(.link("sms:0305550100")),
          "Durchwahl: tel: mit ;ext=, sms: ohne")
    check(c.keywordConflict("contact", ignoring: nil) == "Kontakte", "Workflow-Keyword contact: belegt durch Kontakte")

    // Veraltetes Laden nach clear wird verworfen
    struct SlowContacts: ContactSource {
        func contacts() throws -> [Contact] { Thread.sleep(forTimeInterval: 0.3); return try FakeContacts().contacts() }
    }
    c.contacts.reload(from: SlowContacts())
    c.contacts.clear()
    RunLoop.main.run(until: Date().addingTimeInterval(0.6))
    check(c.contacts.count == 0, "clear nach reload: alter Ladelauf verworfen")

    for dir in [plainDir, mDir, mkDir, moffDir, cDir, ckDir, coffDir] { try? fm.removeItem(at: dir) }
}
