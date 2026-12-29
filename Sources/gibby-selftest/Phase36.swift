import Foundation
import GibbyCore

// Selbsttests Phase 36: welche nicht ausgeführte Eingabe beim nächsten Öffnen wieder erscheint.

@MainActor func runCorePhase36() {
    print("== core (Phase 36: letzte Eingabe)")
    let (e, dir) = engine { $0.passwords.enabled = true; $0.passwords.keyword = "pass" }
    defer { try? FileManager.default.removeItem(at: dir) }
    for q in ["saf", "wiki swift", "12*7+3", " open x", "clip rechnung", "passat"] {
        check(e.keepsDraft(q), "p36: „\(q)“ bleibt")
    }
    for q in ["", "   ", "pass", "pass bank", "PASS bank", "clip", "clip "] {
        check(!e.keepsDraft(q), "p36: „\(q)“ bleibt nicht")
    }
    let (off, offDir) = engine { $0.learning.enabled = false }
    defer { try? FileManager.default.removeItem(at: offDir) }
    check(off.keepsDraft("saf") && off.historyEntries().isEmpty, "p36: unabhängig von Lernen und Suchverlauf")
}
