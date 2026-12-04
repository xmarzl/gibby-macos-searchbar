import Darwin
import Foundation
import GibbyCore
import Security

// Selbsttests Phase 18 (Sicherheit P34, P36): Signatur-Vorgaben (F01), SSH-Befehlszeile ohne Passwort, Aufräumen des
// alten SSH-Schlüsselbunds (nur eigener Test-Dienst), Bitwarden per stdin-Pipe (F04), Zip-Prüfung (F05/F06),
// CLI-Rechte und Team-ID (F07), Dateirechte im Datenordner und Suchverlauf ohne Geheimnisse.

@MainActor func runCorePhase18() {
    print("== core (Phase 18)")
    runSigningFiles()
    runSSHCommand()
    runLegacyKeychainPurge()
    runBitwardenStdin()
    runCLITrust()
    runZipCheck()
    runPrivateFiles()
}

private func mode(_ path: String) -> mode_t? {
    var st = stat()
    return lstat(path, &st) == 0 ? st.st_mode & 0o777 : nil
}

private var repoRoot: URL {
    URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
}

// MARK: F01

@MainActor private func runSigningFiles() {
    let ent = repoRoot.appendingPathComponent("Resources/gibby.entitlements")
    let dict = (try? Data(contentsOf: ent)).flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) } as? [String: Any]
    check(Set(dict?.keys ?? [:].keys) == ["com.apple.security.automation.apple-events", "com.apple.security.personal-information.addressbook"]
          && dict?.values.allSatisfy { ($0 as? Bool) == true } == true,
          "F01: Entitlements nur Apple Events und Kontakte (kein get-task-allow, keine Library-/DYLD-Ausnahme)")
    let script = (try? String(contentsOf: repoRoot.appendingPathComponent("scripts/build-app.sh"), encoding: .utf8)) ?? ""
    check(script.contains("--options runtime") && script.contains("--entitlements Resources/gibby.entitlements")
          && script.split(separator: "\n").filter { $0.contains("--sign ") }.allSatisfy { $0.contains("${SIGN[@]}") }, "F01: build-app.sh signiert mit Hardened Runtime (auch ad-hoc)")
}

// MARK: SSH ohne Passwort (P36)

@MainActor private func runSSHCommand() {
    let pw = SSHHost(id: "h-pw", name: "pw", host: "pw.example.com", user: "anna", port: 2222, auth: .password)
    check(pw.sshCommandLine == "ssh -p 2222 anna@pw.example.com" && SSHHost(name: "k", host: "[::1]").sshCommandLine == "ssh ::1",
          "P36: ssh-Befehlszeile nur ssh, Port und Ziel (keine Optionen, kein Askpass)")
    check(SSHHost(name: "x", host: "-oProxyCommand=x").sshCommandLine == nil
          && SSHHost(name: "x", host: "h", user: "a b").sshTarget == nil && SSHHost(name: "x", host: "h", port: 70000).sshTarget == nil,
          "F02: ungültiger Host/Benutzer/Port -> kein ssh")
    check(SSHHost.shellQuoted("a b") == "'a b'" && SSHHost.shellQuoted("it's") == "'it'\\''s'" && SSHHost.shellQuoted("") == "''"
          && SSHHost.shellQuoted("anna@h.example.com") == "anna@h.example.com", "P36: Shell-Quoting der Argumente")
    let d0 = GibbyConfig()
    let lock15 = try? JSONDecoder().decode(GibbyConfig.self, from: Data(#"{"passwords":{"lockMinutes":15}}"#.utf8))
    let lock30 = try? JSONDecoder().decode(GibbyConfig.self, from: Data(#"{"passwords":{"lockMinutes":30}}"#.utf8))
    let done = try? JSONDecoder().decode(GibbyConfig.self, from: Data(#"{"passwords":{"lockMinutes":15},"migrations":["bwLock5"]}"#.utf8))
    check(d0.passwords.lockMinutes == 5 && lock15?.passwords.lockMinutes == 5 && lock30?.passwords.lockMinutes == 30
          && done?.passwords.lockMinutes == 15, "F04: Auto-Sperre Standard 5 min, alter Standard 15 einmalig auf 5, eigene Werte bleiben")
    let old = try? JSONDecoder().decode(GibbyConfig.self, from: Data(#"{"sshConfirm":false,"sshKeyword":"s36"}"#.utf8))
    let written = old.flatMap { try? JSONEncoder().encode($0) }.map { String(decoding: $0, as: UTF8.self) } ?? ""
    check(old?.sshKeyword == "s36" && !written.isEmpty && !written.contains("sshConfirm"),
          "P36: alte Config mit sshConfirm wird gelesen, das Feld nicht mehr geschrieben")
    check(!d0.migrations.contains(GibbyConfig.sshKeychainPurged), "P36: Aufräumen des alten SSH-Schlüsselbunds steht für neue Configs aus")
}

// MARK: Aufräumen alter SSH-Passwörter (nur eigener Test-Dienst, nie `gibby.ssh`)

@MainActor private func runLegacyKeychainPurge() {
    check(SSHKeychain.legacyService == "gibby.ssh", "P36: alter Dienst gibby.ssh")
    let service = "gibby.selftest.p36.\(UUID().uuidString)", other = service + ".other"
    func add(_ account: String, _ svc: String) -> Bool {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: svc,
                                kSecAttrAccount as String: account, kSecValueData as String: Data("x".utf8)]
        return SecItemAdd(q as CFDictionary, nil) == errSecSuccess
    }
    func exists(_ svc: String) -> Bool {
        SecItemCopyMatching([kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: svc,
                             kSecMatchLimit as String: kSecMatchLimitOne] as CFDictionary, nil) == errSecSuccess
    }
    defer { SSHKeychain.removeAll(service: other) }
    let added = ["a", "b", "c"].allSatisfy { add($0, service) } && add("a", other)
    let first = SSHKeychain.removeAll(service: service)
    check(added && !exists(service) && exists(other) && SSHKeychain.purgeDone(first),
          "P36: alle Einträge des Dienstes gelöscht, andere Dienste unberührt, Merker wird gesetzt")
    let again = SSHKeychain.removeAll(service: service)
    check(!exists(service) && again == errSecItemNotFound && SSHKeychain.purgeDone(again), "P36: Aufräumen ohne Einträge ist harmlos")
    check(SSHKeychain.purgeDone(errSecSuccess) && SSHKeychain.purgeDone(errSecItemNotFound)
          && !SSHKeychain.purgeDone(errSecInteractionNotAllowed) && !SSHKeychain.purgeDone(errSecAuthFailed)
          && !SSHKeychain.purgeDone(errSecNoSuchKeychain), "P36: anderer Status -> kein Merker, nächster Start versucht erneut")
}

// MARK: F04

@MainActor private func runBitwardenStdin() {
    let r = CommandRunner.run("/bin/cat", [], input: Data("geheim".utf8), timeout: 5)
    check(r.status == 0 && r.output == "geheim", "F04: CommandRunner gibt input über stdin, Pipe danach geschlossen (EOF)")
    let quiet = CommandRunner.run("/usr/bin/true", [], input: Data("x".utf8), timeout: 5)
    check(quiet.status == 0, "F04: Kind liest stdin nicht -> kein SIGPIPE, kein Hängen")
    let big = CommandRunner.run("/bin/cat", [], input: Data(count: CommandRunner.maxInput + 1), timeout: 5)
    check(big.status == -1, "F04: zu großer input -> abgelehnt statt blockiert")
    // Ersatz-CLI (Shell-Skript, kein echtes bw): liest das Passwort von /dev/stdin, nie aus argv, Umgebung oder Datei
    let dir = tempDir()
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: dir) }
    let log = dir.appendingPathComponent("log").path
    let bw = dir.appendingPathComponent("bw").path
    let sh = """
    #!/bin/sh
    if [ "$1" = unlock ]; then
      PW=$(cat "$4")
      echo "args:$*" > "\(log)"; env >> "\(log)"; echo "stdin:$PW" >> "\(log)"
      [ "$PW" = geheim ] && echo SESSIONKEY && exit 0
      echo "Invalid master password." >&2; exit 1
    fi
    exit 0
    """
    FileManager.default.createFile(atPath: bw, contents: Data(sh.utf8), attributes: [.posixPermissions: 0o700])
    let cli = BitwardenCLI(path: { bw })
    let ok = cli.unlock("geheim")
    let text = (try? String(contentsOfFile: log, encoding: .utf8)) ?? ""
    check((try? ok.get()) != nil && cli.isUnlocked && text.contains("args:unlock --raw --passwordfile /dev/stdin\n")
          && text.contains("stdin:geheim")
          && !text.split(separator: "\n").contains { $0.hasPrefix("GIBBY_BW_PW") || ($0.contains("=") && $0.hasSuffix("=geheim")) },
          "F04: bw unlock --passwordfile /dev/stdin, Passwort nicht in argv oder Umgebung")
    let wrong = cli.unlock("falsch")
    check((try? wrong.get()) == nil && !cli.isUnlocked, "F04: falsches Passwort -> gesperrt")
    cli.lock()
}

// MARK: F07

@MainActor private func runCLITrust() {
    let dir = tempDir()
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
    defer { try? FileManager.default.removeItem(at: dir) }
    let f = dir.appendingPathComponent("op").path
    FileManager.default.createFile(atPath: f, contents: Data("#!/bin/sh\n".utf8), attributes: [.posixPermissions: 0o755])
    check(CommandRunner.isTrusted(f), "F07: eigene Datei 0755 in eigenem Ordner 0755 -> vertrauenswürdig")
    chmod(f, 0o775)
    check(!CommandRunner.isTrusted(f), "F07: gruppenbeschreibbare CLI -> abgelehnt")
    chmod(f, 0o755); chmod(dir.path, 0o777)
    check(!CommandRunner.isTrusted(f), "F07: weltbeschreibbarer Ordner -> abgelehnt")
    chmod(dir.path, 0o755)
    check(!CommandRunner.isTrusted(f, uid: getuid() + 1), "F07: fremder Besitzer -> abgelehnt")
    check(CommandRunner.isTrusted("/bin/ls") && !CommandRunner.isTrusted("/tmp/../tmp"), "F07: root-Datei ok, Symlink abgelehnt")
    check(!CommandRunner.hasTeamSignature("/bin/ls", teamID: CommandRunner.onePasswordTeamID) && !CommandRunner.hasTeamSignature(f, teamID: CommandRunner.onePasswordTeamID),
          "F07: Apple- bzw. unsignierte Datei hat nicht die Team-ID von 1Password")
    check(!CommandRunner.trustPolicy(.onePassword)(f) && CommandRunner.trustPolicy(.bitwarden)(f)
          && !CommandRunner.trustPolicy(.bitwarden)("/tmp/../tmp"), "F07: App-Prüfung: op braucht Team-ID, bw Besitz und Rechte")
    let op = OnePasswordCLI(path: { f }, verify: CommandRunner.trustPolicy(.onePassword))
    if case .error(let m) = op.status() { check(m.contains("1Password"), "F07: op ohne passende Signatur wird nicht ausgeführt") }
    else { check(false, "F07: op ohne passende Signatur wird nicht ausgeführt") }
    // Installierte op nur lesend prüfen (nie ausführen)
    if let real = CommandRunner.locate(custom: "", candidates: CommandRunner.candidates(.onePassword)) {
        check(CommandRunner.hasTeamSignature(real, teamID: CommandRunner.onePasswordTeamID), "F07: installierte op trägt die Team-ID \(CommandRunner.onePasswordTeamID)")
    }
}

// MARK: F05, F06

@MainActor private func runZipCheck() {
    for (name, ok) in [("gibby.app/Contents/Info.plist", true), ("gibby.app/", true), ("../x", false), ("/gibby.app/x", false),
                       ("gibby.app/../../x", false), ("other/x", false), ("gibby.app/a\\b", false), ("gibby.app//x", false)] {
        check(UpdatePolicy.zipNameIsSafe(name, root: "gibby.app") == ok, "F06: Zip-Name \(name) -> \(ok ? "ok" : "abgelehnt")")
    }
    let dir = tempDir()
    let app = dir.appendingPathComponent("gibby.app/Contents", isDirectory: true)
    try? FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    FileManager.default.createFile(atPath: app.appendingPathComponent("Info.plist").path, contents: Data("x".utf8))
    func zip(_ name: String) -> Data? {
        let out = dir.appendingPathComponent(name).path
        _ = CommandRunner.run("/usr/bin/ditto", ["-c", "-k", "--norsrc", "--keepParent", dir.appendingPathComponent("gibby.app").path, out], timeout: 20)
        return try? Data(contentsOf: URL(fileURLWithPath: out))
    }
    check(zip("ok.zip").map { UpdatePolicy.zipIsSafe($0) } == true, "F06: normales Bundle-Zip -> ok")
    try? FileManager.default.createSymbolicLink(atPath: app.appendingPathComponent("link").path, withDestinationPath: "/etc")
    check(zip("link.zip").map { UpdatePolicy.zipIsSafe($0) } == false, "F06: Zip mit Symlink -> abgelehnt")
    check(!UpdatePolicy.zipIsSafe(Data("kein zip".utf8)) && !UpdatePolicy.zipIsSafe(Data()), "F06: kaputtes Zip -> abgelehnt")
    // Veröffentlichtes Release besteht die Prüfung (falls im Repo)
    let releases = repoRoot.appendingPathComponent("releases")
    if let v = try? String(contentsOf: repoRoot.appendingPathComponent("VERSION"), encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
       let data = try? Data(contentsOf: releases.appendingPathComponent("\(v)/gibby-\(v).zip")) {
        check(UpdatePolicy.zipIsSafe(data), "F06: Release \(v) besteht die Zip-Prüfung")
    }
}

// MARK: Offen: Dateirechte, Suchverlauf

@MainActor private func runPrivateFiles() {
    let dir = tempDir()
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
    defer { try? FileManager.default.removeItem(at: dir) }
    let oldFile = dir.appendingPathComponent("knowledge.json").path
    FileManager.default.createFile(atPath: oldFile, contents: Data("{}".utf8), attributes: [.posixPermissions: 0o644])
    let store = ConfigStore(directory: dir)
    check(mode(dir.path) == 0o700 && mode(oldFile) == 0o600, "Offen: Datenordner 0700, Altbestand 0600 beim Start")
    store.update { $0.sshKeyword = "s18" }
    check(mode(store.url.path) == 0o600 && ConfigStore(directory: dir).config.sshKeyword == "s18", "Offen: config.json 0600")
    let leftovers = ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).filter { $0.hasSuffix(".tmp") }
    check(leftovers.isEmpty, "Offen: keine temporären Reste")
    let cfg = tempConfig()
    defer { try? FileManager.default.removeItem(at: cfg.dataDirectory) }
    let e = SearchEngine(config: cfg)
    check(e.recordHistory("hallo welt", item: nil), "Offen: Suchverlauf nimmt normale Eingabe")
    e.history.flush()
    check(mode(e.history.url.path) == 0o600 && mode(cfg.dataDirectory.path) == 0o700, "Offen: history.json 0600, Ordner 0700")
    check(!e.recordHistory("pass bank", item: nil) && !e.recordHistory("clip geheim", item: nil)
          && !e.recordHistory("abc123", item: nil, pasteboard: "abc123"), "Offen: Suchverlauf ohne Passwort-/Zwischenablage-Eingaben")
}
