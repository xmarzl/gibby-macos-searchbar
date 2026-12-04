import Foundation
import GibbyCore
import os

// Selbsttests Phase 22: Mail-Index-Diagnose und Reparatur (P39). Nie echte Mails, nie echtes mdutil/mdls/mdimport:
// Fake-Runner und ein erfundener Ordner im temporären Verzeichnis mit leeren Dateien.

@MainActor func runCorePhase22() {
    print("== core (Phase 22)")

    // Zustandsmaschine (rein): Recht, Dateizahl, Datenträger, Indexzahl -> Zustand
    let some = MailFolder(path: "/x/Library/Mail/V10", count: 100, sample: "/x/1.emlx")
    func h(_ i: Int?, _ s: SpotlightIndexing = .on, folder f: MailFolder = some, auth: Bool = true, sample: Bool? = nil) -> MailIndexHealth {
        MailIndex.health(folder: f, indexed: i, spotlight: s, authorized: auth, sampleIndexed: sample, volume: "/V")
    }
    check(h(nil, auth: false) == .denied && h(5, folder: MailFolder(path: "/x", denied: true)) == .denied, "Zustand: kein Recht")
    check(h(0, folder: MailFolder()) == .notSetUp && h(3, folder: MailFolder(path: "/x/V10")) == .notSetUp, "Zustand: Mail nicht eingerichtet (kein V<n>, keine emlx)")
    check(h(5, .off) == .spotlightOff(volume: "/V"), "Zustand: Spotlight aus für den Datenträger")
    check(h(0) == .notIndexed(files: 100, more: false) && h(0, .unknown) == .notIndexed(files: 100, more: false),
          "Zustand: Mail-Ordner nicht indexiert (0 von N)")
    check(h(40) == .partial(indexed: 40, files: 100, more: false), "Zustand: teilweise (X von N)")
    check(h(100) == .complete(100) && h(103) == .complete(103), "Zustand: vollständig")
    check(h(nil) == .unknown && h(nil, sample: true) == .unknown && h(nil, sample: false) == .notIndexed(files: 100, more: false),
          "Zustand: Zahl unbekannt -> unbekannt, Stichprobe nicht im Index -> nicht indexiert")
    var capped = some; capped.more = true
    check(h(10, folder: capped) == .partial(indexed: 10, files: 100, more: true), "Zustand: Zählgrenze erreicht bleibt sichtbar")

    // Fake-Runner: zeichnet Aufrufe auf, nie ein echter Prozess
    let calls = OSAllocatedUnfairLock<[[String]]>(initialState: [])
    func fake(_ status: Int32, _ out: String = "", _ err: String = "") -> MailIndex.Run {
        { exe, args, timeout, _ in
            calls.withLock { $0.append([exe] + args + ["t=\(Int(timeout))"]) }
            return CommandRunner.Output(status: status, output: out, error: err)
        }
    }
    func last() -> [String] { calls.withLock { $0.last ?? [] } }

    check(MailIndex.parseStatus("/System/Volumes/Data:\n\tIndexing enabled. ") == .on
          && MailIndex.parseStatus("/:\n\tIndexing disabled.") == .off && MailIndex.parseStatus("/:\n\tIndexing and searching disabled.") == .off
          && MailIndex.parseStatus("/:\n\tError: unknown indexing state.") == .unknown, "mdutil -s: an, aus, unbekannt")
    check(MailIndex.spotlight(volume: "/System/Volumes/Data", run: fake(0, "/System/Volumes/Data:\n\tIndexing enabled.")) == .on
          && last() == ["/usr/bin/mdutil", "-s", "/System/Volumes/Data", "t=10"], "mdutil nur lesend: -s <Datenträger> (\(last()))")
    check(MailIndex.spotlight(volume: "/", run: fake(1, "", "boom")) == .unknown, "mdutil Fehler: unbekannt")

    check(MailIndex.sampleIndexed("/x/1.emlx", run: fake(0, "com.apple.mail.emlx")) == true
          && last() == ["/usr/bin/mdls", "-name", "kMDItemContentType", "-raw", "/x/1.emlx", "t=10"],
          "mdls: nur kMDItemContentType der Stichprobe (\(last()))")
    check(MailIndex.sampleIndexed("/x/1.emlx", run: fake(0, "(null)")) == false && MailIndex.sampleIndexed("/x/1.emlx", run: fake(0, "")) == false
          && MailIndex.sampleIndexed("/x/1.emlx", run: fake(1)) == nil && MailIndex.sampleIndexed("/x/1.emlx", run: fake(0, "public.data")) == nil,
          "mdls: (null) = nicht im Index, Fehler = unklar")

    // mdimport über den Fake: Erfolg, Fehler (gekürzt, ohne Pfade und Folgezeilen), Zeitlimit, Abbruch
    check(MailIndex.reindex(folder: "/x/Library/Mail/V10", run: fake(0)) == .done
          && last() == ["/usr/bin/mdimport", "-i", "/x/Library/Mail/V10", "t=\(Int(MailIndex.reindexTimeout))"],
          "mdimport -i <Mail-Ordner>, ohne sudo, mit Zeitlimit (\(last()))")
    let err = "mdimport: failed to import /Users/x/Library/Mail/V10/A.mbox/1.emlx: denied\nSubject: Geheim\nFrom: anna@example.com"
    let failed = MailIndex.reindex(folder: "/x/Library/Mail/V10", run: fake(3, "", err))
    let msg = { if case .failed(_, let m) = failed { return m }; return "" }()
    check(failed == .failed(status: 3, message: "mdimport: failed to import … denied") && !msg.contains("/") && !msg.contains("Geheim"),
          "Fehler: Rückgabecode und erste Zeile ohne Pfade, kein Mail-Inhalt (\(msg))")
    let long = MailIndex.errorSummary(String(repeating: "x", count: 500))
    check(long.count == 120 && long.hasSuffix("…") && MailIndex.errorSummary("\n\n") == "", "Fehler: auf 120 Zeichen gekürzt")
    check(MailIndex.reindex(folder: "/x", run: fake(124)) == .timedOut, "mdimport Zeitlimit")
    check(MailIndex.reindex(folder: "/x", run: fake(124), isCancelled: { true }) == .cancelled, "mdimport Abbruch")
    let before = calls.withLock { $0.count }
    check(MailIndex.reindex(folder: "relativ", run: fake(0)) == .failed(status: -1, message: "") && calls.withLock { $0.count } == before,
          "relativer Ordner: kein Aufruf")
    let fail = MailIndex.text(.failed(status: 3, message: "kaputt")) ?? ""
    check(MailIndex.text(.done) == nil && fail.contains("3") && fail.contains("kaputt") && !fail.contains("{")
          && MailIndex.text(.timedOut) == L10n.t("mail.reindex.timeout") && MailIndex.text(.cancelled) == L10n.t("mail.reindex.cancelled"),
          "Ergebnistexte: Erfolg ohne Zusatz, Fehler mit Code")

    // Zeitlimit und Abbruch am echten Runner, mit harmlosem Programm statt mdimport
    let sleeper: MailIndex.Run = { _, _, t, c in CommandRunner.run("/bin/sleep", ["5"], timeout: t, isCancelled: c) }
    var start = Date()
    check(MailIndex.reindex(folder: "/x", run: sleeper, timeout: 0.3) == .timedOut && Date().timeIntervalSince(start) < 3,
          "Zeitlimit beendet den Prozess")
    let stop = OSAllocatedUnfairLock(initialState: false)
    DispatchQueue.global().asyncAfter(deadline: .now() + 0.2) { stop.withLock { $0 = true } }
    start = Date()
    check(MailIndex.reindex(folder: "/x", run: sleeper, timeout: 30, isCancelled: { stop.withLock { $0 } }) == .cancelled
          && Date().timeIntervalSince(start) < 3, "Abbruch beendet den Prozess")

    // Dateizählung im erfundenen Ordner (leere Dateien, nur Namen)
    let fm = FileManager.default
    let home = tempDir().appendingPathComponent("p22-\(UUID().uuidString)")
    let mail = home.appendingPathComponent("Library/Mail")
    check(MailIndex.scan(home: home.path) == MailFolder(), "kein ~/Library/Mail: nicht eingerichtet")
    let msgs = mail.appendingPathComponent("V10/ABC/INBOX.mbox/Data/Messages")
    try? fm.createDirectory(at: msgs, withIntermediateDirectories: true)
    try? fm.createDirectory(at: mail.appendingPathComponent("V2"), withIntermediateDirectories: true)
    try? fm.createDirectory(at: mail.appendingPathComponent("MailData"), withIntermediateDirectories: true)
    for n in ["1.emlx", "2.emlx", "3.partial.emlx", "Info.plist"] { fm.createFile(atPath: msgs.appendingPathComponent(n).path, contents: nil) }
    let scan = MailIndex.scan(home: home.path)
    check(scan.path == mail.appendingPathComponent("V10").path && scan.count == 3 && !scan.more && !scan.denied
          && scan.sample?.hasSuffix(".emlx") == true, "Zählung: höchstes V<n>, nur .emlx (\(scan.count))")
    let small = MailIndex.scan(home: home.path, limit: 3)
    check(small.more && small.count < 3, "Zählgrenze: „mehr als N“ (\(small.count))")

    // Diagnose komplett mit Fakes
    let none = OSAllocatedUnfairLock(initialState: 0)
    func counter(_ n: Int?) -> () -> Int? { { none.withLock { $0 += 1 }; return n } }
    calls.withLock { $0 = [] }
    check(MailIndex.diagnose(home: home.path, authorized: false, run: fake(0), indexed: counter(1)).health == .denied
          && calls.withLock { $0.isEmpty } && none.withLock { $0 } == 0, "Diagnose ohne Recht: kein Aufruf, keine Zählung")
    let enabled = fake(0, "/V:\n\tIndexing enabled.")
    let done = MailIndex.diagnose(home: home.path, authorized: true, run: enabled, indexed: counter(3))
    check(done.health == .complete(3) && done.folder == scan.path, "Diagnose: vollständig, Ordner für mdimport")
    check(MailIndex.diagnose(home: home.path, authorized: true, run: enabled, indexed: counter(0)).health == .notIndexed(files: 3, more: false),
          "Diagnose: 0 von 3")
    let n = none.withLock { $0 }
    if case .spotlightOff = MailIndex.diagnose(home: home.path, authorized: true, run: fake(0, "/V:\n\tIndexing disabled."), indexed: counter(0)).health {
        check(none.withLock { $0 } == n, "Diagnose: Spotlight aus, keine Indexzählung")
    } else { check(false, "Diagnose: Spotlight aus") }
    let unclear: MailIndex.Run = { exe, _, _, _ in
        CommandRunner.Output(status: 0, output: exe.hasSuffix("mdls") ? "(null)" : "/V:\n\tIndexing enabled.", error: "")
    }
    check(MailIndex.diagnose(home: home.path, authorized: true, run: unclear, indexed: counter(nil)).health == .notIndexed(files: 3, more: false),
          "Diagnose: Zählung unklar, Stichprobe (null) -> nicht indexiert")
    // Kein Leserecht (Ordner 000)
    try? fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: mail.path)
    if getuid() != 0 { check(MailIndex.scan(home: home.path).denied, "Zählung ohne Leserecht: kein Festplattenvollzugriff statt Zahl") }
    try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: mail.path)
    try? fm.removeItem(at: home)

    // Texte: jeder Zustand, Platzhalter ersetzt, de und en
    let states: [MailIndexHealth] = [.notSetUp, .denied, .spotlightOff(volume: "/System/Volumes/Data"), .notIndexed(files: 1200, more: true),
                                     .partial(indexed: 7, files: 9, more: false), .complete(42), .unknown]
    for lang in ["de", "en"] {
        L10n.set(language: lang)
        let texts = states.map(MailIndex.text)
        check(texts.allSatisfy { !$0.isEmpty && !$0.contains("{") } && Set(texts).count == states.count
              && texts[2].contains("mdutil -i on /System/Volumes/Data") && texts[3].contains("1") && texts[4].contains("7"),
              "Diagnosetexte \(lang): je Zustand eigener Satz, Zahlen eingesetzt")
    }
    L10n.set(language: "de")
    check(MailIndex.text(.notIndexed(files: 5, more: true)).contains("mehr als 5"), "Zählgrenze im Text: „mehr als N“")

    // Systemeinstellungen-URL: nur gebildet, nie geöffnet
    let url = URL(string: MailIndex.settingsURL)
    check(url?.scheme == "x-apple.systempreferences" && MailIndex.settingsURL.lowercased().contains("spotlight"),
          "URL Systemeinstellungen > Spotlight (\(MailIndex.settingsURL))")

    // Quellen: keine Rechte-Eskalation, Knöpfe mit Tooltip
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let core = (try? String(contentsOf: root.appendingPathComponent("Sources/GibbyCore/Mail.swift"), encoding: .utf8)) ?? ""
    let page = (try? String(contentsOf: root.appendingPathComponent("Sources/Gibby/Settings/MailPage.swift"), encoding: .utf8)) ?? ""
    check(!core.isEmpty && !page.isEmpty && !(core + page).contains("administrator privileges") && !(core + page).contains("\"/usr/bin/sudo\"")
          && !(core + page).contains("\"on\"]"), "Kein sudo, keine Admin-Eskalation, kein mdutil -i on")
    check(page.contains("hint: S(\"mail.reindex.hint\")") && page.contains("hint: S(\"mail.spotlight.hint\")"),
          "Beide Knöpfe (Neu indexieren, Spotlight-Einstellungen) mit Tooltip")
}
