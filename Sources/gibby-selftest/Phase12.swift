import Foundation
import GibbyCore
import os

// Selbsttests Phase 12: „Jetzt sperren“ je Anbieter. Nie `op` oder `bw`: Fake-CLI aus Phase 10.

@MainActor func runCorePhase12() {
    print("== core (Phase 12)")
    let dir = tempDir()
    let (exe, log) = writeFakeCLI(dir)
    try? Data(#"[{"id":"o1","title":"Arbeit Wiki","category":"LOGIN","additional_information":"jupp@example.org"}]"#.utf8)
        .write(to: dir.appendingPathComponent("op-list.json"))
    try? Data(#"[{"object":"item","id":"u1","type":1,"name":"Beispiel","login":{"username":"anna@example.com"}}]"#.utf8)
        .write(to: dir.appendingPathComponent("bw-list.json"))
    func failure(_ r: Result<Void, PasswordError>) -> PasswordError? { if case .failure(let e) = r { e } else { nil } }

    let (e, eDir) = engine { $0.passwords.enabled = true }
    let op = OnePasswordCLI(path: { exe }, timeout: 5), bw = BitwardenCLI(path: { exe }, timeout: 5)
    e.passwordProviders = [op, bw]
    let locked = OSAllocatedUnfairLock<[String]>(initialState: [])
    let obs = NotificationCenter.default.addObserver(forName: SearchEngine.passwordsDidLock, object: e, queue: nil) { n in
        let p = SearchEngine.lockedProvider(n)?.rawValue ?? "alle"
        locked.withLock { $0.append(p) }
    }
    func loadBoth() -> Bool {
        _ = e.searchAsync("pass ", limit: 9) { _ in }
        return waitFor { e.passwordItem(.onePassword, id: "o1") != nil && e.passwordItem(.bitwarden, id: "u1") != nil }
    }

    check(failure(e.unlockPasswords(.bitwarden, secret: "richtig")) == nil && bw.holdsSession, "bw entsperrt")
    check(loadBoth(), "beide Listen geladen")

    // 1Password sperren: Bitwarden bleibt entsperrt, kein CLI-Aufruf zum Sperren
    let before = fakeCalls(log).count
    e.lockPasswords(provider: .onePassword)
    check(e.passwordItem(.onePassword, id: "o1") == nil && e.passwordStatus(.onePassword).status == nil,
          "1Password gesperrt: Liste und Zustand verworfen")
    check(bw.holdsSession && e.passwordItem(.bitwarden, id: "u1") != nil && e.passwordStatus(.bitwarden).status == .unlocked,
          "1Password sperren lässt Bitwarden entsperrt")
    Thread.sleep(forTimeInterval: 0.3)
    let opLockCalls = fakeCalls(log).dropFirst(before).filter { ["lock", "signout"].contains($0.argv.first ?? "") }
    check(opLockCalls.isEmpty, "1Password: kein bw lock, kein op signout (gibby meldet sich nie an)")
    check(locked.withLock { $0 } == ["1password"], "Meldung nennt nur 1Password")

    // Bitwarden sperren: 1Password-Liste bleibt
    check(loadBoth(), "1Password-Liste neu geladen")
    e.lockPasswords(provider: .bitwarden)
    check(!bw.holdsSession && e.passwordItem(.bitwarden, id: "u1") == nil, "Bitwarden gesperrt: Sitzung und Liste weg")
    check(waitFor { fakeCalls(log).contains { $0.argv == ["lock"] } }, "Bitwarden: bw lock")
    check(e.passwordItem(.onePassword, id: "o1") != nil && e.passwordStatus(.onePassword).status == .unlocked,
          "Bitwarden sperren lässt 1Password-Liste stehen")
    check(locked.withLock { $0 } == ["1password", "bitwarden"], "Meldung nennt nur Bitwarden")

    // Nach dem Sperren eines Anbieters lädt der andere weiter (Ladelauf nicht verworfen)
    check(failure(e.unlockPasswords(.bitwarden, secret: "richtig")) == nil, "bw erneut entsperrt")
    e.lockPasswords(provider: .onePassword)
    check(loadBoth(), "nach getrenntem Sperren laden beide Listen wieder")

    // Ohne Argument: alles (Bildschirmsperre, Ausschalten, Beenden)
    e.lockPasswords()
    check(!bw.holdsSession && e.passwordItem(.onePassword, id: "o1") == nil && e.passwordItem(.bitwarden, id: "u1") == nil,
          "lockPasswords() sperrt alle")
    check(locked.withLock { $0.last } == "alle", "Meldung ohne Anbieter = alle")

    NotificationCenter.default.removeObserver(obs)
    for d in [dir, eDir] { try? FileManager.default.removeItem(at: d) }
}
