import Foundation
import GibbyCore
import os

// Selbsttests Phase 10: Passwort-Manager. Nie `op` oder `bw`: Fake-Anbieter im Speicher und ein Fake-CLI-Skript
// im Temp-Ordner, das argv protokolliert. Nur erfundene Daten unter example.com/example.org.

/// Anbieter ohne CLI. Zählt Listenabrufe.
final class FakePasswords: PasswordProvider, @unchecked Sendable {
    let id: PasswordProviderID
    let items: [PasswordItem]
    let state: PasswordStatus
    private let lock = NSLock()
    private var count = 0

    init(_ id: PasswordProviderID, _ items: [PasswordItem], status: PasswordStatus = .unlocked) {
        self.id = id
        self.items = items
        self.state = status
    }

    var executable: String? { "/nicht/vorhanden/" + id.command }
    var lists: Int { lock.lock(); defer { lock.unlock() }; return count }
    func status() -> PasswordStatus { state }
    func list() -> Result<[PasswordItem], PasswordError> {
        lock.lock(); count += 1; lock.unlock()
        return .success(items)
    }
    func value(_ field: PasswordField, id: String) -> Result<String, PasswordError> { .success("wert-" + field.rawValue) }
}

let fakeVault: [PasswordItem] = [
    PasswordItem(provider: .bitwarden, id: "b1", title: "Beispiel Mail", username: "anna@example.com",
                 urls: ["https://mail.example.com/login"], hasTOTP: true),
    PasswordItem(provider: .bitwarden, id: "b2", title: "Router", username: "admin", urls: ["192.0.2.1"], hasTOTP: false),
    PasswordItem(provider: .bitwarden, id: "b3", title: "Zugang Übung", username: "", urls: ["example.org"], hasTOTP: false),
]
let fakeOP: [PasswordItem] = [
    PasswordItem(provider: .onePassword, id: "o1", title: "Arbeit Wiki", username: "jupp@example.org", urls: ["https://wiki.example.org"]),
]

/// Fake-CLI für op und bw. Protokolliert je Aufruf argv (getrennt durch US), Master-Passwort und Sitzung.
/// `bw unlock --passwordfile /dev/stdin`: PW = gelesen von stdin, nur wenn GIBBY_BW_PW nicht in der Umgebung (sonst `ENV`)
/// und keine Datei im TMPDIR genau das Passwort enthält (sonst `FILE`).
/// Liest nie Argumente als Code. `mode` = `slow` schläft 5 s.
func writeFakeCLI(_ dir: URL) -> (exe: String, log: URL) {
    let log = dir.appendingPathComponent("argv.log")
    let script = """
    #!/bin/sh
    D='\(dir.path)'
    US=$(printf '\\037'); R=''
    for a in "$@"; do R="$R$a$US"; done
    PW="${GIBBY_BW_PW-}"
    if [ "$1" = unlock ] && [ "$3" = --passwordfile ] && [ "$4" = /dev/stdin ]; then
      PW=$(cat "$4")
      if [ -n "${GIBBY_BW_PW+x}" ]; then PW=ENV
      elif [ -n "$PW" ] && find "${TMPDIR:-/tmp}" -maxdepth 2 -type f -size -2k -mmin -1 -exec grep -lxF -- "$PW" {} + 2>/dev/null | grep -q .
      then PW=FILE; fi
    fi
    printf '%sPW=%s\\037SESSION=%s\\036' "$R" "$PW" "${BW_SESSION-}" >> "$D/argv.log"
    M=$(cat "$D/mode" 2>/dev/null)
    if [ "$M" = slow ]; then echo $$ > "$D/pid"; exec sleep 5; fi
    case "$1" in
      account) printf '[{"account_uuid":"A1"}]' ;;
      item)
        if [ "$2" = list ]; then cat "$D/op-list.json"; exit 0; fi
        if [ "$4" = "--otp" ]; then echo 123456; exit 0; fi
        if [ "$5" = "label=username" ]; then cat "$D/op-user.json"; exit 0; fi
        cat "$D/op-pw.json" ;;
      status)
        if [ -n "${BW_SESSION-}" ]; then echo '{"status":"unlocked"}'; else echo '{"status":"locked","userEmail":"x@example.com"}'; fi ;;
      unlock)
        if [ "$M" = slowunlock ]; then sleep 1; fi
        if [ "$PW" = richtig ]; then printf 'SITZUNG123'; else echo 'Invalid master password.' >&2; exit 1; fi ;;
      list)
        if [ "${BW_SESSION-}" != SITZUNG123 ]; then echo 'Vault is locked.' >&2; exit 1; fi
        cat "$D/bw-list.json" ;;
      get) printf 'bw-%s:%s' "$2" "$3" ;;
      lock) echo 'Your vault is locked.' ;;
      sync)
        if [ "$M" = syncfail ]; then echo 'Sync failed: server unreachable' >&2; exit 1; fi
        echo 'Syncing complete.' ;;
    esac
    """
    let exe = dir.appendingPathComponent("fake-cli")
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    try? script.write(to: exe, atomically: true, encoding: .utf8)
    chmod(exe.path, 0o700)
    return (exe.path, log)
}

/// Aufrufe aus dem Protokoll: argv und Umgebung (`PW=…`, `SESSION=…`).
func fakeCalls(_ log: URL) -> [(argv: [String], pw: String, session: String)] {
    let text = (try? String(contentsOf: log, encoding: .utf8)) ?? ""
    return text.split(separator: "\u{1E}").map { rec in
        var parts = rec.split(separator: "\u{1F}", omittingEmptySubsequences: false).map(String.init)
        let session = String(parts.removeLast().dropFirst("SESSION=".count))
        let pw = String(parts.removeLast().dropFirst("PW=".count))
        return (parts, pw, session)
    }
}

@MainActor func runCorePhase10() {
    print("== core (Phase 10)")
    let fm = FileManager.default

    // Config: aus, Keyword pass, 30 s, 5 min; alte Config bekommt die Defaults
    let d = GibbyConfig()
    check(!d.passwords.enabled && d.passwords.keyword == "pass" && d.passwords.clearSeconds == 30 && d.passwords.lockMinutes == 5
          && d.passwords.onePassword.enabled && d.passwords.bitwarden.enabled && d.passwords.bitwarden.path.isEmpty,
          "Defaults: Passwörter aus, pass, 30 s, 5 min")
    let old = try? JSONDecoder().decode(GibbyConfig.self, from: Data(#"{"hotkey":"option+space"}"#.utf8))
    let part = try? JSONDecoder().decode(GibbyConfig.self, from: Data(#"{"passwords":{"enabled":true,"bitwarden":{"path":"/x/bw"}}}"#.utf8))
    check(old?.passwords == d.passwords && part?.passwords.enabled == true && part?.passwords.keyword == "pass"
          && part?.passwords.bitwarden.path == "/x/bw" && part?.passwords.bitwarden.enabled == true, "alte/teilweise Config -> Defaults")
    var t = d
    t.setEnabled(feature: "passwords", true)
    check(t.passwords.enabled && t.isEnabled(feature: "passwords"), "Schalter passwords")
    let tile = FeatureInfo.overview(d, workflows: []).first { $0.id == "passwords" }
    check(tile?.enabled == false && SettingsPage.all.map(\.id).contains("passwords") && tile?.settingsPage == "passwords",
          "Übersicht: Passwörter mit Seite")

    // Parser 1Password
    let opJSON = #"""
    [{"id":"aaa","title":"Beispiel Login","category":"LOGIN","additional_information":"anna@example.com",
      "vault":{"id":"v1","name":"Privat"},"urls":[{"label":"website","primary":true,"href":"https://www.example.com/a"}]},
     {"id":"bbb","title":"Nur Passwort","category":"PASSWORD","additional_information":"Jun 3"},
     {"id":"ccc","category":"LOGIN"},
     {"title":"ohne id"},
     {"id":"ddd","title":"Komisch","urls":"kein array","additional_information":7},
     42]
    """#
    let op = PasswordParser.onePassword(Data(opJSON.utf8)) ?? []
    check(op.map(\.id) == ["aaa", "bbb", "ccc", "ddd"] && op[0].username == "anna@example.com" && op[0].hosts == ["example.com"]
          && op[1].username.isEmpty && op[2].title == "ccc" && op[3].urls.isEmpty && op.allSatisfy { $0.hasTOTP == nil },
          "op: Felder, fehlende Felder, falsche Typen")
    check(PasswordParser.onePassword(Data("[{\"id\":".utf8)) == nil && PasswordParser.onePassword(Data("{}".utf8)) == nil
          && PasswordParser.onePassword(Data()) == nil, "op: kaputtes JSON -> nil")
    let bigOP = "[" + (0..<5000).map { #"{"id":"id\#($0)","title":"Eintrag \#($0)","category":"LOGIN","urls":[{"href":"https://h\#($0).example.com"}]}"# }
        .joined(separator: ",") + "]"
    let t0 = Date()
    let bigParsed = PasswordParser.onePassword(Data(bigOP.utf8))
    check(bigParsed?.count == 5000 && Date().timeIntervalSince(t0) < 1, "op: 5000 Einträge schnell (\(Int(Date().timeIntervalSince(t0) * 1000)) ms)")

    // Parser Bitwarden: nur Logins, Passwort nie übernommen
    let bwJSON = #"""
    [{"object":"item","id":"u1","type":1,"name":"Beispiel Mail","login":{"username":"anna@example.com","password":"NIE-SPEICHERN",
      "totp":"otpauth://totp/x?secret=ABC","uris":[{"match":null,"uri":"mail.example.com"}]}},
     {"object":"item","id":"u2","type":2,"name":"Notiz","notes":"x"},
     {"object":"item","id":"u3","type":1,"name":"Ohne Login","login":null},
     {"object":"item","id":"u4","type":1,"name":"","login":{"totp":""}}]
    """#
    let bw = PasswordParser.bitwarden(Data(bwJSON.utf8)) ?? []
    check(bw.map(\.id) == ["u1", "u3", "u4"] && bw[0].hasTOTP == true && bw[1].hasTOTP == false && bw[2].hasTOTP == false
          && bw[0].website == "https://mail.example.com" && bw[2].title == "u4", "bw: nur Logins, TOTP, URL ohne Schema")
    check(!String(describing: bw).contains("NIE-SPEICHERN"), "bw: Passwort aus der Liste nicht übernommen")
    check(PasswordParser.bitwarden(Data("kaputt".utf8)) == nil, "bw: kaputtes JSON -> nil")
    check(PasswordItem(provider: .bitwarden, id: "x", title: "x", urls: ["javascript:alert(1)", "file:///etc/hosts"]).website == nil,
          "Website nur http(s)")

    // Routing und Suche mit Fake-Anbietern
    let (plain, plainDir) = engine { $0.passwords.enabled = true }
    check(plain.route("pass") == .standard("pass"), "ohne Anbieter kein Passwort-Routing")
    let (off, offDir) = engine { _ in }
    off.passwordProviders = [FakePasswords(.bitwarden, fakeVault)]
    check(off.route("pass mail") == .standard("pass mail"), "Funktion aus -> kein Routing")
    let (e, eDir) = engine { $0.passwords.enabled = true }
    let bwFake = FakePasswords(.bitwarden, fakeVault), opFake = FakePasswords(.onePassword, fakeOP)
    e.passwordProviders = [opFake, bwFake]
    check(e.route("pass") == .standard("pass") && e.route("pass ") == .passwords("") && e.route("pass mail") == .passwords("mail") && e.route("PASS Mail") == .passwords("Mail"),
          "Route pass, pass mail")
    check(e.search("pass ", limit: 9).map(\.item.title).allSatisfy { $0.hasSuffix("Lade …") }, "pass: erst „Lade …“")
    _ = e.searchAsync("pass ", limit: 9) { _ in }
    check(waitFor { e.search("pass ", limit: 9).count == 4 }, "pass: Liste asynchron geladen")
    let all = e.search("pass ", limit: 9).map(\.item)
    check(all.map(\.title) == ["Arbeit Wiki", "Beispiel Mail", "Router", "Zugang Übung"]
          && all.allSatisfy { $0.kind == .password && $0.id.hasPrefix("pass:") }, "pass: alle nach Titel, beide Anbieter")
    check(all[1].subtitle == "anna@example.com · mail.example.com · Bitwarden" && all[1].icon == .password(.bitwarden)
          && all[1].action == .password(.bitwarden, id: "b1"), "Treffer: Untertitel ohne Passwort, Anbieter-Icon, Aktion")
    func titles(_ q: String) -> [String] { e.search(q, limit: 9).filter { $0.item.kind == .password }.map(\.item.title) }
    check(titles("pass mail").first == "Beispiel Mail" && titles("pass anna@").first == "Beispiel Mail"
          && titles("pass wiki.example").first == "Arbeit Wiki" && titles("pass ubung") == ["Zugang Übung"]
          && titles("pass rtr") == ["Router"], "Suche: Titel, Benutzername, Host, Umlaut, Subsequenz")
    check(titles("pass zzqx").isEmpty, "Suche ohne Treffer leer")
    check(e.search("mail", limit: 9).allSatisfy { $0.item.kind != .password } && e.search("router", limit: 9).allSatisfy { $0.item.kind != .password },
          "nie im Standardmodus")
    check(e.search("?", limit: 100).contains { $0.item.title == "pass" } && e.keywordConflict("pass", ignoring: nil) == "Passwörter",
          "? listet pass, Workflow-Keyword pass belegt")
    let (ek, ekDir) = engine { $0.passwords.enabled = true; $0.passwords.keyword = "pw" }
    ek.passwordProviders = [bwFake]
    check(ek.route("pw x") == .passwords("x") && ek.route("pass x") == .standard("pass x"), "Keyword konfigurierbar")
    let lists = bwFake.lists
    _ = e.searchAsync("pass m", limit: 9) { _ in }
    settle()
    check(bwFake.lists == lists, "Liste aus dem Cache, kein neuer Abruf")
    let (eo, eoDir) = engine { $0.passwords.enabled = true; $0.passwords.onePassword.enabled = false }
    eo.passwordProviders = [opFake, bwFake]
    _ = eo.searchAsync("pass ", limit: 9) { _ in }
    check(waitFor { eo.search("pass ", limit: 9).count == 3 } && !eo.search("pass ", limit: 9).contains { $0.item.title == "Arbeit Wiki" },
          "Anbieter abschaltbar")

    // Zustandszeilen
    let (el, elDir) = engine { $0.passwords.enabled = true }
    el.passwordProviders = [FakePasswords(.bitwarden, fakeVault, status: .locked), FakePasswords(.onePassword, [], status: .error("Beispielfehler"))]
    _ = el.searchAsync("pass ", limit: 9) { _ in }
    _ = waitFor { el.search("pass ", limit: 9).count == 2 && !el.search("pass ", limit: 9).contains { $0.item.title.hasSuffix("Lade …") } }
    let rows = el.search("pass ", limit: 9).map(\.item)
    check(rows.contains { $0.action == .passwordUnlock(.bitwarden) && $0.title == "Bitwarden entsperren" }
          && rows.contains { $0.subtitle == "Beispielfehler" && $0.title == "1Password nicht bereit" }, "gesperrt: Entsperren-Zeile, Fehler sichtbar")
    let (en, enDir) = engine { $0.passwords.enabled = true }
    en.passwordProviders = [FakePasswords(.bitwarden, [], status: .notInstalled), FakePasswords(.onePassword, [], status: .notInstalled)]
    _ = en.searchAsync("pass ", limit: 9) { _ in }
    check(waitFor { en.search("pass ", limit: 9).first?.item.action == .openSettings(page: "passwords") }, "nichts installiert: Zeile öffnet Einstellungen")

    // Universal Actions
    func kinds(_ title: String) -> [UniversalAction.Kind] {
        guard let item = e.search("pass ", limit: 9).first(where: { $0.item.title == title })?.item else {
            check(false, "Treffer \(title) fehlt")
            return []
        }
        return e.actions(for: item)?.actions.map(\.kind) ?? []
    }
    check(kinds("Beispiel Mail") == [.passwordCopy(.username), .passwordCopy(.password), .passwordCopy(.totp), .link("https://mail.example.com/login")],
          "Aktionen: Benutzername, Passwort, Einmalcode, Website")
    check(kinds("Router") == [.passwordCopy(.username), .passwordCopy(.password), .link("https://192.0.2.1")]
          && kinds("Zugang Übung") == [.passwordCopy(.password), .link("https://example.org")]
          && kinds("Arbeit Wiki").contains(.passwordCopy(.totp)), "Einmalcode nur mit (möglichem) TOTP, ohne Benutzername keine Zeile")
    e.workflows.save(Workflow(id: "wf-p", name: "Skript", keyword: "skript", argument: .required, script: "true\n"))
    check(!kinds("Router").contains { if case .workflow = $0 { true } else { false } }, "keine Workflows auf Passwörtern")
    check(e.actions(for: all[1])?.actions.first?.title == "Benutzername kopieren", "Aktionstitel de")
    check(e.passwordValue(.password, provider: .bitwarden, id: "b1") == .success("wert-password")
          && e.passwordValue(.password, provider: .bitwarden, id: "unbekannt") == .failure(.unknownItem), "nur IDs aus der eigenen Liste")

    // Lernen und Verlauf
    e.recordSelection(query: "pass mail", itemID: all[1].id)
    e.recordSelection(query: "mail", itemID: "pass:bitwarden:b1")
    e.flush()
    check(e.knowledgeCounts == (0, 0), "Knowledge lernt pass-Treffer nicht")
    var clip = ClipboardConfig()
    clip.enabled = true
    check(ClipboardStore.shouldIgnore(types: SecretClipboard.types, app: nil, config: clip)
          && e.clipboard.record(.text("geheim-123"), types: SecretClipboard.types, app: "com.example.app", config: clip) == nil
          && e.clipboard.entries.isEmpty, "Concealed-Typ: eigener Verlauf speichert nicht")

    // Sperren: Cache weg, Leerlauf
    e.lockPasswords()
    check(e.passwordItem(.bitwarden, id: "b1") == nil && e.search("pass ", limit: 9).allSatisfy { $0.item.title.hasSuffix("Lade …") },
          "Sperren verwirft den Cache")
    _ = e.searchAsync("pass ", limit: 9) { _ in }
    _ = waitFor { e.passwordItem(.bitwarden, id: "b1") != nil }
    check(!e.lockIdlePasswords(now: Date().addingTimeInterval(60)) && e.lockIdlePasswords(now: Date().addingTimeInterval(15 * 60 + 1))
          && e.passwordItem(.bitwarden, id: "b1") == nil, "Leerlauf: nach 15 min gesperrt")

    // Fake-CLI: argv ohne Shell, Umgebung nur für den Prozess, Zeitlimit
    let cliDir = tempDir()
    let (exe, log) = writeFakeCLI(cliDir)
    let evilID = #"x"; touch INJ10a; $(touch INJ10b) `touch INJ10c` 'q"#
    let evilTitle = #"Titel ; $(touch INJ10d) "q""#
    let listJSON = try! JSONSerialization.data(withJSONObject: [
        ["id": evilID, "title": evilTitle, "category": "LOGIN", "additional_information": "anna@example.com"],
        ["id": "plain", "title": "Normal", "category": "LOGIN"],
    ])
    try? listJSON.write(to: cliDir.appendingPathComponent("op-list.json"))
    try? Data(bwJSON.utf8).write(to: cliDir.appendingPathComponent("bw-list.json"))
    // op item get … --format json: Wert mit Anführungszeichen, Leerzeichen und Zeilenumbruch am Ende
    try? Data(#"{"id":"password","type":"CONCEALED","purpose":"PASSWORD","label":"password","value":"geh \"eim\" \n"}"#.utf8)
        .write(to: cliDir.appendingPathComponent("op-pw.json"))
    try? Data(#"[{"id":"username","type":"STRING","label":"username","value":"nutzer"}]"#.utf8).write(to: cliDir.appendingPathComponent("op-user.json"))
    let (c, cDir) = engine { $0.passwords.enabled = true }
    let opCLI = OnePasswordCLI(path: { exe }, timeout: 5), bwCLI = BitwardenCLI(path: { exe }, timeout: 5)
    c.passwordProviders = [opCLI, bwCLI]
    _ = c.searchAsync("pass ", limit: 9) { _ in }
    check(waitFor { c.passwordItem(.onePassword, id: evilID) != nil }, "Fake-op: Liste mit Sonderzeichen geladen")
    check(c.search("pass ; $(touch", limit: 9).first?.item.title == evilTitle, "Titel mit ; $() \" suchbar")
    let pw = c.passwordValue(.password, provider: .onePassword, id: evilID)
    let otp = c.passwordValue(.totp, provider: .onePassword, id: evilID)
    let user = c.passwordValue(.username, provider: .onePassword, id: "plain")
    check(pw == .success("geh \"eim\" \n") && otp == .success("123456") && user == .success("nutzer"), "op: Passwort, Einmalcode, Benutzername")
    let opCalls = fakeCalls(log).map(\.argv)
    check(opCalls.contains(["account", "list", "--format", "json"])
          && opCalls.contains(["item", "list", "--format", "json", "--categories", "Login,Password"])
          && opCalls.contains(["item", "get", evilID, "--fields", "label=password", "--reveal", "--format", "json"])
          && opCalls.contains(["item", "get", evilID, "--otp"])
          && opCalls.contains(["item", "get", "plain", "--fields", "label=username", "--format", "json"]), "op: argv unverändert, ID als ein Argument")
    let injected = ["INJ10a", "INJ10b", "INJ10c", "INJ10d"].filter {
        fm.fileExists(atPath: $0) || fm.fileExists(atPath: cliDir.appendingPathComponent($0).path)
    }
    check(injected.isEmpty, "keine Injection aus ID oder Titel (\(injected))")
    let before = fakeCalls(log).count
    check(c.passwordValue(.password, provider: .onePassword, id: "fremd; rm -rf x") == .failure(.unknownItem)
          && fakeCalls(log).count == before, "fremde ID: kein CLI-Aufruf")

    // Bitwarden: gesperrt -> Entsperren mit Umgebung, Sitzung nur im Speicher
    check(waitFor { c.search("pass ", limit: 9).contains { $0.item.action == .passwordUnlock(.bitwarden) } }, "bw: gesperrt -> Entsperren-Zeile")
    func failure(_ r: Result<Void, PasswordError>) -> PasswordError? { if case .failure(let e) = r { e } else { nil } }
    check(failure(c.unlockPasswords(.bitwarden, secret: "falsch")) == .failed("Master-Passwort falsch"), "bw: falsches Master-Passwort")
    let unlocked = c.unlockPasswords(.bitwarden, secret: "richtig")
    check(failure(unlocked) == nil && bwCLI.holdsSession, "bw: entsperrt")
    _ = c.searchAsync("pass ", limit: 9) { _ in }
    check(waitFor { c.passwordItem(.bitwarden, id: "u1") != nil }, "bw: Liste nach dem Entsperren")
    check(c.passwordValue(.password, provider: .bitwarden, id: "u1") == .success("bw-password:u1")
          && c.passwordValue(.totp, provider: .bitwarden, id: "u1") == .success("bw-totp:u1"), "bw: get password/totp")
    let bwCalls = fakeCalls(log)
    let unlocks = bwCalls.filter { $0.argv.first == "unlock" }
    check(unlocks.count == 2 && unlocks.allSatisfy { $0.argv == ["unlock", "--raw", "--passwordfile", "/dev/stdin"] }
          && unlocks.map(\.pw) == ["falsch", "richtig"],
          "bw unlock: Master-Passwort nur über stdin (keine Passwortdatei im TMPDIR, nicht in der Umgebung)")
    check(bwCalls.allSatisfy { !$0.argv.contains("richtig") } && bwCalls.filter { $0.argv.first != "unlock" }.allSatisfy { $0.pw.isEmpty },
          "Master-Passwort nie in argv, nur im unlock-Prozess")
    check(bwCalls.filter { ["list", "get"].contains($0.argv.first ?? "") }.allSatisfy { $0.session == "SITZUNG123" }
          && bwCalls.contains { $0.argv == ["get", "password", "u1"] }, "Folgeaufrufe mit BW_SESSION")
    c.lockPasswords()
    check(!bwCLI.holdsSession && c.passwordItem(.bitwarden, id: "u1") == nil
          && waitFor { fakeCalls(log).contains { $0.argv == ["lock"] } }, "Jetzt sperren: Sitzung weg, bw lock")
    check(bwCLI.list() == .failure(.locked), "nach dem Sperren keine Liste")

    // Zeitlimit und Fehlertexte
    try? Data("slow".utf8).write(to: cliDir.appendingPathComponent("mode"))
    let slow = OnePasswordCLI(path: { exe }, timeout: 0.5)
    let t1 = Date()
    let r = slow.list()
    check(r == .failure(.timedOut) && Date().timeIntervalSince(t1) < 2.5, "Zeitlimit beendet die CLI (\(Int(Date().timeIntervalSince(t1) * 1000)) ms)")
    check(OnePasswordCLI(path: { nil }).status() == .notInstalled && BitwardenCLI(path: { nil }).list() == .failure(.locked)
          && BitwardenCLI(path: { nil }).status() == .notInstalled, "ohne CLI: nicht installiert")
    let real = URL(fileURLWithPath: exe).resolvingSymlinksInPath().path
    check(CommandRunner.locate(custom: exe, candidates: []) == real && CommandRunner.locate(custom: "/nicht/da", candidates: [exe]) == nil
          && CommandRunner.locate(custom: "", candidates: ["/nicht/da", exe]) == real, "Pfad: eigener vor Standardorten")
    let hint = OnePasswordCLI.errorText("[ERROR] 2026/12/03 10:00:00 You are not currently signed in. Please run `op signin --help`")
    check(hint.contains("Einstellungen > Entwickler"), "op: Hinweis auf Desktop-Integration")
    check(OnePasswordCLI.errorText("[ERROR] 2026/12/03 10:00:00 \"x\" isn't an item.\nmehr") == "1Password: \"x\" isn't an item.",
          "op: Fehlertext ohne Zeitstempel sichtbar")

    for dir in [plainDir, offDir, eDir, ekDir, eoDir, elDir, enDir, cDir, cliDir] { try? fm.removeItem(at: dir) }
}

/// Pfad der CLI zur Laufzeit änderbar (Test „Pfadänderung verwirft Sitzung“).
final class PathBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: String?
    init(_ v: String?) { value = v }
    var path: String? { get { lock.lock(); defer { lock.unlock() }; return value } set { lock.lock(); value = newValue; lock.unlock() } }
}

/// Runde 2: Review-Funde. Nur Fake-CLI und Fake-Anbieter.
@MainActor func runCorePhase10r2() {
    print("== core (Phase 10, Runde 2)")
    let fm = FileManager.default
    let dir = tempDir()
    let (exe, log) = writeFakeCLI(dir)
    try? Data(#"[{"object":"item","id":"u1","type":1,"name":"Beispiel","login":{"username":"anna@example.com"}}]"#.utf8)
        .write(to: dir.appendingPathComponent("bw-list.json"))
    func mode(_ m: String) { try? Data(m.utf8).write(to: dir.appendingPathComponent("mode")) }
    func failure(_ r: Result<Void, PasswordError>) -> PasswordError? { if case .failure(let e) = r { e } else { nil } }

    // 1. Sperren bei Funktion aus, Anbieter aus, Pfad geändert
    var a = PasswordsConfig(), b = a
    a.enabled = true
    b.enabled = true
    check(!b.needsLock(from: a), "gleiche Config: nicht sperren")
    b.enabled = false
    check(b.needsLock(from: a), "Funktion aus -> sperren")
    b = a; b.bitwarden.enabled = false
    check(b.needsLock(from: a), "Anbieter aus -> sperren")
    b = a; b.onePassword.path = "/x/op"
    check(b.needsLock(from: a), "Pfad geändert -> sperren")
    b = a; b.keyword = "pw"; b.clearSeconds = 10
    check(!b.needsLock(from: a) && !a.needsLock(from: b.enabledCopy(false)), "Keyword/Sekunden/Einschalten: nicht sperren")

    // 2. Pfad: nur reguläre Datei, Symlink aufgelöst, Pfadänderung verwirft Sitzung
    let real = URL(fileURLWithPath: exe).resolvingSymlinksInPath().path
    let folder = dir.appendingPathComponent("ordner")
    try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
    chmod(folder.path, 0o755)
    let link = dir.appendingPathComponent("bw-link").path
    try? fm.createSymbolicLink(atPath: link, withDestinationPath: exe)
    let plain = dir.appendingPathComponent("nicht-ausfuehrbar").path
    fm.createFile(atPath: plain, contents: Data("x".utf8))
    check(CommandRunner.locate(custom: folder.path, candidates: []) == nil
          && CommandRunner.locate(custom: "", candidates: [folder.path, plain]) == nil, "Verzeichnis und nicht ausführbare Datei zählen nicht")
    check(CommandRunner.locate(custom: link, candidates: []) == real, "Symlink aufgelöst (\(CommandRunner.locate(custom: link, candidates: []) ?? "-"))")
    let copy = dir.appendingPathComponent("fake-cli-2").path
    try? fm.copyItem(atPath: exe, toPath: copy)
    let box = PathBox(real)
    let moving = BitwardenCLI(path: { box.path }, timeout: 5)
    check(failure(moving.unlock("richtig")) == nil && moving.holdsSession, "entsperrt mit Pfad A")
    box.path = copy
    check(!moving.holdsSession && moving.list() == .failure(.locked), "anderer Pfad: Sitzung verworfen")
    box.path = real
    check(!moving.holdsSession, "zurück auf Pfad A: Sitzung bleibt weg")

    // 4. Sperren meldet sich (App leert dann die eigene Zwischenablage)
    let (e, eDir) = engine { $0.passwords.enabled = true }
    e.passwordProviders = [FakePasswords(.bitwarden, fakeVault)]
    let got = OSAllocatedUnfairLock(initialState: 0)
    let obs = NotificationCenter.default.addObserver(forName: SearchEngine.passwordsDidLock, object: e, queue: nil) { _ in
        got.withLock { $0 += 1 }
    }
    e.lockPasswords()
    check(got.withLock { $0 } == 1, "lockPasswords meldet passwordsDidLock")
    NotificationCenter.default.removeObserver(obs)

    // 5. Timer verwirft alte Listen
    _ = e.searchAsync("pass ", limit: 9) { _ in }
    check(waitFor { e.passwordItem(.bitwarden, id: "b1") != nil }, "Liste geladen")
    check(!e.pruneExpiredPasswords(now: Date().addingTimeInterval(60)) && e.passwordItem(.bitwarden, id: "b1") != nil
          && e.pruneExpiredPasswords(now: Date().addingTimeInterval(601)) && e.passwordItem(.bitwarden, id: "b1") == nil,
          "Liste älter als 10 min verworfen")

    // 6. op-Feld aus JSON
    check(PasswordParser.onePasswordField(Data(#"{"label":"password","value":" a\nb "}"#.utf8)) == " a\nb "
          && PasswordParser.onePasswordField(Data(#"[{"label":"username","value":"u"}]"#.utf8)) == "u"
          && PasswordParser.onePasswordField(Data(#"{"label":"password"}"#.utf8)) == ""
          && PasswordParser.onePasswordField(Data("geheim".utf8)) == nil, "op: Wert aus JSON, Text ohne JSON abgelehnt")
    try? Data("geheim-als-text".utf8).write(to: dir.appendingPathComponent("op-pw.json"))
    try? Data(#"[{"id":"o1","title":"Eins","category":"LOGIN"}]"#.utf8).write(to: dir.appendingPathComponent("op-list.json"))
    let (o, oDir) = engine { $0.passwords.enabled = true }
    o.passwordProviders = [OnePasswordCLI(path: { exe }, timeout: 5)]
    _ = o.searchAsync("pass ", limit: 9) { _ in }
    _ = waitFor { o.passwordItem(.onePassword, id: "o1") != nil }
    if case .failure(.failed(let t)) = o.passwordValue(.password, provider: .onePassword, id: "o1") {
        check(t.contains("nicht lesbar") && !t.contains("geheim"), "op: kein JSON -> Fehler ohne Wert")
    } else { check(false, "op: kein JSON -> Fehler ohne Wert") }

    // 7. bw sync nach dem Entsperren, Fehler nur als Hinweis
    let (w, wDir) = engine { $0.passwords.enabled = true }
    let bw = BitwardenCLI(path: { exe }, timeout: 5)
    w.passwordProviders = [bw]
    check(failure(w.unlockPasswords(.bitwarden, secret: "richtig")) == nil, "bw entsperrt")
    check(waitFor { fakeCalls(log).contains { $0.argv == ["sync"] && $0.session == "SITZUNG123" } }, "bw sync nach dem Entsperren mit Sitzung")
    check(waitFor { w.passwordItem(.bitwarden, id: "u1") != nil }, "Liste nach dem Entsperren im Hintergrund geladen")
    w.lockPasswords()
    mode("syncfail")
    check(failure(w.unlockPasswords(.bitwarden, secret: "richtig")) == nil, "bw erneut entsperrt")
    check(waitFor { w.passwordStatus(.bitwarden).notice?.contains("Sync failed") == true }, "Sync-Fehler als Hinweis")
    let rows = w.search("pass ", limit: 9).map(\.item)
    check(rows.last?.title == "Bitwarden: Abgleich fehlgeschlagen" && rows.contains { $0.action == .password(.bitwarden, id: "u1") },
          "Hinweiszeile am Ende, Liste bleibt nutzbar")
    w.lockPasswords()
    check(w.passwordStatus(.bitwarden).notice == nil, "Sperren verwirft den Hinweis")

    // 8. Sperren während des Entsperrens verwirft das Ergebnis, bw lock danach
    // Eigene Fake-CLI je Prüfung: keine Hintergrundaufrufe anderer Tests im Protokoll
    let dir8 = tempDir()
    let (exe8, log8) = writeFakeCLI(dir8)
    try? Data("slowunlock".utf8).write(to: dir8.appendingPathComponent("mode"))
    let slowBW = BitwardenCLI(path: { exe8 }, timeout: 5)
    let result = OSAllocatedUnfairLock<Result<Void, PasswordError>?>(initialState: nil)
    DispatchQueue.global().async { let r = slowBW.unlock("richtig"); result.withLock { $0 = r } }
    Thread.sleep(forTimeInterval: 0.3)
    slowBW.lock()
    // Bis Zeitlimit der CLI (5 s) plus Puffer: die Fake-CLI schläft 1 s und durchsucht TMPDIR, unter Last dauert das
    check(waitFor(timeout: 10) { result.withLock { $0 } != nil }, "Entsperren beendet")
    guard let r = result.withLock({ $0 }) else { check(false, "gesperrt während des Entsperrens: kein Ergebnis"); return }
    check(failure(r) == .locked && !slowBW.holdsSession, "gesperrt während des Entsperrens: Sitzung verworfen")
    check(waitFor { fakeCalls(log8).map { $0.argv.first ?? "" } == ["unlock", "lock"] }, "bw lock nach bw unlock (seriell)")

    // 9. Zeitlimit beendet das Kind
    let dir9 = tempDir()
    let (exe9, _) = writeFakeCLI(dir9)
    try? Data("slow".utf8).write(to: dir9.appendingPathComponent("mode"))
    let t0 = Date()
    let killed = CommandRunner.run(exe9, ["status"], timeout: 0.4)
    let pid = Int32((try? String(contentsOf: dir9.appendingPathComponent("pid"), encoding: .utf8))?
        .trimmingCharacters(in: .whitespacesAndNewlines) ?? "") ?? 0
    check(killed.timedOut && pid > 0 && kill(pid, 0) != 0 && Date().timeIntervalSince(t0) < 2, "Zeitlimit: Kindprozess beendet")

    for d in [dir, dir8, dir9, eDir, oDir, wDir] { try? fm.removeItem(at: d) }
}

extension PasswordsConfig {
    fileprivate func enabledCopy(_ on: Bool) -> PasswordsConfig { var c = self; c.enabled = on; return c }
}
