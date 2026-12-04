import Foundation
import GibbyCore

// Selbsttests Phase 22: Zählung der Mail-Dateien (P39). Spotlight-Diagnose und mdimport-Reparatur entfernt (P43).
// Nie echte Mails: ein erfundener Ordner im temporären Verzeichnis mit leeren Dateien.

@MainActor func runCorePhase22() {
    print("== core (Phase 22)")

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
    check(scan.path == mail.appendingPathComponent("V10").path && scan.count == 3 && !scan.more && !scan.denied, "Zählung: höchstes V<n>, nur .emlx (\(scan.count))")
    let small = MailIndex.scan(home: home.path, limit: 3)
    check(small.more && small.count < 3, "Zählgrenze: „mehr als N“ (\(small.count))")

    // Kein Leserecht (Ordner 000)
    try? fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: mail.path)
    if getuid() != 0 { check(MailIndex.scan(home: home.path).denied, "Zählung ohne Leserecht: kein Festplattenvollzugriff statt Zahl") }
    try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: mail.path)
    try? fm.removeItem(at: home)


    // Quellen: keine Rechte-Eskalation, Knöpfe mit Tooltip
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let core = (try? String(contentsOf: root.appendingPathComponent("Sources/GibbyCore/Mail.swift"), encoding: .utf8)) ?? ""
    let page = (try? String(contentsOf: root.appendingPathComponent("Sources/Gibby/Settings/MailPage.swift"), encoding: .utf8)) ?? ""
    check(!core.isEmpty && !page.isEmpty && !(core + page).contains("administrator privileges") && !(core + page).contains("\"/usr/bin/sudo\"")
          && !(core + page).contains("\"on\"]"), "Kein sudo, keine Admin-Eskalation, kein mdutil -i on")
}
