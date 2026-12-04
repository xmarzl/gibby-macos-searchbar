import Foundation
import os

// Passwort-Manager über die offiziellen CLIs (`op`, `bw`). Liste (Titel, Benutzername, URLs) nur im Speicher,
// Geheimnisse nur auf Abruf, nie gecacht, nie in Logs. Eingaben und IDs nur als argv, nie in einer Shell.

/// Anbieter. Raw-Wert = Schlüssel in IDs und Config.
public enum PasswordProviderID: String, Sendable, Hashable, CaseIterable, Codable {
    case onePassword = "1password", bitwarden

    public var title: String {
        switch self {
        case .onePassword: "1Password"
        case .bitwarden: "Bitwarden"
        }
    }

    /// Bundle-ID der Desktop-App (Icon je Treffer).
    public var bundleID: String {
        switch self {
        case .onePassword: "com.1password.1password"
        case .bitwarden: "com.bitwarden.desktop"
        }
    }

    /// Name der CLI.
    public var command: String { self == .onePassword ? "op" : "bw" }
}

/// Login-Eintrag ohne Geheimnisse. `hasTOTP`: nil = erst beim Abruf bekannt (1Password listet es nicht).
public struct PasswordItem: Sendable, Hashable {
    public let provider: PasswordProviderID
    public let id: String
    public let title: String
    public let username: String
    public let urls: [String]
    public let hasTOTP: Bool?

    public init(provider: PasswordProviderID, id: String, title: String, username: String = "", urls: [String] = [],
                hasTOTP: Bool? = nil) {
        self.provider = provider
        self.id = id
        self.title = title
        self.username = username
        self.urls = urls
        self.hasTOTP = hasTOTP
    }

    /// Hosts der URLs ohne `www.` (Suche, Untertitel).
    public var hosts: [String] {
        urls.compactMap { PasswordItem.host($0) }
    }

    /// Erste URL mit http(s), ohne Schema mit `https://` ergänzt. Andere Schemata nie.
    public var website: String? {
        for u in urls {
            let t = u.trimmingCharacters(in: .whitespaces)
            let lower = t.lowercased()
            if lower.hasPrefix("https://") || lower.hasPrefix("http://") { return t }
            if !t.contains("://"), !t.isEmpty, !t.contains(" "), PasswordItem.host(t) != nil { return "https://" + t }
        }
        return nil
    }

    static func host(_ url: String) -> String? {
        let t = url.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty else { return nil }
        let full = t.contains("://") ? t : "https://" + t
        guard var h = URL(string: full)?.host?.lowercased(), !h.isEmpty else { return nil }
        if h.hasPrefix("www.") { h.removeFirst(4) }
        return h
    }
}

/// Zustand eines Anbieters.
public enum PasswordStatus: Sendable, Hashable {
    case notInstalled
    case locked
    case unlocked
    case error(String)
}

/// Fehler eines Abrufs. Text kommt aus der CLI (ohne Geheimnisse) oder aus L10n.
public enum PasswordError: Error, Sendable, Hashable {
    case notInstalled
    case locked
    case timedOut
    case unknownItem
    case noValue          // Feld leer bzw. kein Einmalcode
    case failed(String)

    public var text: String {
        switch self {
        case .notInstalled: L10n.t("item.pass.notInstalled")
        case .locked: L10n.t("item.pass.locked")
        case .timedOut: L10n.t("item.pass.timeout")
        case .unknownItem: L10n.t("item.pass.unknown")
        case .noValue: L10n.t("item.pass.noValue")
        case .failed(let t): t
        }
    }
}

/// Welches Geheimnis bzw. Feld.
public enum PasswordField: String, Sendable, Hashable { case password, username, totp }

/// Zugriff auf einen Passwort-Manager. Alle Aufrufe blockieren: nie auf dem Hauptthread.
public protocol PasswordProvider: Sendable {
    var id: PasswordProviderID { get }
    /// Gefundener Pfad der CLI, nil = nicht installiert.
    var executable: String? { get }
    func status() -> PasswordStatus
    func list() -> Result<[PasswordItem], PasswordError>
    func value(_ field: PasswordField, id: String) -> Result<String, PasswordError>
    /// Entsperren mit Master-Passwort (Bitwarden). Andere Anbieter entsperren selbst.
    func unlock(_ secret: String) -> Result<Void, PasswordError>
    /// Sitzung vergessen.
    func lock()
    /// Hält gibby eine Sitzung im Speicher (Bitwarden)?
    var holdsSession: Bool { get }
    /// Gleicht mit einem Server ab (`bw sync`)? Dann ruft die Suche nach dem Laden `sync()` im Hintergrund.
    var syncs: Bool { get }
    /// Abgleich; Fehler nur zum Anzeigen.
    func sync() -> PasswordError?
}

extension PasswordProvider {
    public func password(_ id: String) -> Result<String, PasswordError> { value(.password, id: id) }
    public func username(_ id: String) -> Result<String, PasswordError> { value(.username, id: id) }
    public func totp(_ id: String) -> Result<String, PasswordError> { value(.totp, id: id) }
    public func unlock(_ secret: String) -> Result<Void, PasswordError> { .success(()) }
    public func lock() {}
    public var holdsSession: Bool { false }
    public var syncs: Bool { false }
    public func sync() -> PasswordError? { nil }
}

/// Pasteboard-Typen für kopierte Geheimnisse. Der eigene Verlauf ignoriert `concealedType` (`ClipboardStore.ignoredTypes`).
public enum SecretClipboard {
    public static let concealedType = "org.nspasteboard.ConcealedType"
    public static let types = ["public.utf8-plain-text", concealedType]
}

// MARK: Parser

public enum PasswordParser {
    /// `op item list --format json`. Nil bei kaputtem JSON. Einträge ohne ID oder Titel fallen weg.
    /// Benutzername steht bei Logins in `additional_information`, URLs in `urls[].href`.
    public static func onePassword(_ data: Data) -> [PasswordItem]? {
        guard let list = (try? JSONSerialization.jsonObject(with: data)) as? [Any] else { return nil }
        return list.compactMap { any in
            guard let o = any as? [String: Any], let id = o["id"] as? String, !id.isEmpty else { return nil }
            let title = (o["title"] as? String) ?? ""
            let category = (o["category"] as? String) ?? ""
            let user = category == "LOGIN" ? (o["additional_information"] as? String) ?? "" : ""
            let urls = ((o["urls"] as? [Any]) ?? []).compactMap { ($0 as? [String: Any])?["href"] as? String }
            return PasswordItem(provider: .onePassword, id: id, title: title.isEmpty ? id : title, username: user, urls: urls)
        }
    }

    /// `bw list items`. Nur Logins (`type` 1). Das Passwort im JSON wird nie übernommen. Nil bei kaputtem JSON.
    public static func bitwarden(_ data: Data) -> [PasswordItem]? {
        guard let list = (try? JSONSerialization.jsonObject(with: data)) as? [Any] else { return nil }
        return list.compactMap { any in
            guard let o = any as? [String: Any], let id = o["id"] as? String, !id.isEmpty,
                  (o["type"] as? Int) == 1 else { return nil }
            let login = o["login"] as? [String: Any] ?? [:]
            let title = (o["name"] as? String) ?? ""
            let urls = ((login["uris"] as? [Any]) ?? []).compactMap { ($0 as? [String: Any])?["uri"] as? String }
            let totp = (login["totp"] as? String).map { !$0.isEmpty } ?? false
            return PasswordItem(provider: .bitwarden, id: id, title: title.isEmpty ? id : title,
                                username: (login["username"] as? String) ?? "", urls: urls, hasTOTP: totp)
        }
    }

    /// `op item get … --fields … --format json`: Objekt oder Liste von Feldern, Wert aus `value`. Nil = nicht lesbar.
    public static func onePasswordField(_ data: Data) -> String? {
        let any = try? JSONSerialization.jsonObject(with: data)
        let field = (any as? [String: Any]) ?? (any as? [Any])?.first as? [String: Any]
        guard let field else { return nil }
        return field["value"] as? String ?? ""
    }

    /// `bw status` -> gesperrt, entsperrt oder Fehler (nicht angemeldet).
    static func bitwardenStatus(_ output: String) -> PasswordStatus {
        guard let o = (try? JSONSerialization.jsonObject(with: Data(output.utf8))) as? [String: Any],
              let s = o["status"] as? String else { return .error(L10n.t("item.pass.bw.unknown")) }
        switch s {
        case "unlocked": return .unlocked
        case "locked": return .locked
        default: return .error(L10n.t("item.pass.bw.login"))
        }
    }
}

// MARK: CLI

/// Startet ein Programm ohne Shell, stdin leer bzw. `input` über eine Pipe (danach geschlossen), mit Zeitlimit. Zeitlimit oder Abbruch beenden das Programm samt
/// Kindprozessen per SIGKILL (Status 124); `Process` legt eine eigene Prozessgruppe an (wie in `WorkflowRunner`).
/// Offene Pipes eines Prozesses außerhalb der Gruppe werden nach höchstens 1 s geschlossen. Blockiert.
/// stdout/stderr nur an den Aufrufer.
public enum CommandRunner {
    public struct Output: Sendable {
        public let status: Int32
        public let output: String
        public let error: String
        public var timedOut: Bool { status == 124 }

        public init(status: Int32, output: String, error: String) {
            self.status = status
            self.output = output
            self.error = error
        }
    }

    /// `input`: kleine Daten für stdin (höchstens `maxInput`); vollständig geschrieben, höchstens bis zum Zeitlimit.
    public static func run(_ executable: String, _ arguments: [String], environment: [String: String]? = nil,
                           input: Data? = nil, timeout: TimeInterval, maxOutput: Int = 64 << 20,
                           isCancelled: () -> Bool = { false }) -> Output {
        if let input, input.count > maxInput { return Output(status: -1, output: "", error: "input too large") }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: executable)
        p.arguments = arguments
        if let environment { p.environment = environment }
        let inPipe = input.map { _ in Pipe() }
        p.standardInput = inPipe ?? FileHandle.nullDevice
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        let outBuf = WorkflowRunner.Buffer(limit: maxOutput), errBuf = WorkflowRunner.Buffer(limit: 64 * 1024)
        for (pipe, buf) in [(out, outBuf), (err, errBuf)] {
            pipe.fileHandleForReading.readabilityHandler = { h in
                let d = h.availableData
                if d.isEmpty { h.readabilityHandler = nil; buf.finish() } else { buf.append(d) }
            }
        }
        func closePipes() {
            for pipe in [out, err] {
                pipe.fileHandleForReading.readabilityHandler = nil
                try? pipe.fileHandleForReading.close()
            }
        }
        let exited = DispatchSemaphore(value: 0)
        p.terminationHandler = { _ in exited.signal() }
        do { try p.run() } catch {
            closePipes()
            if let inPipe { try? inPipe.fileHandleForWriting.close(); try? inPipe.fileHandleForReading.close() }
            return Output(status: -1, output: "", error: error.localizedDescription)
        }
        let deadline = Date().addingTimeInterval(timeout)
        var stopped = false
        // Nicht alles geschrieben bis zum Zeitlimit: wie Zeitüberschreitung behandeln (nie mit halbem Passwort weiter)
        if let inPipe, let input, !write(input, to: inPipe, until: deadline) {
            stopped = true
            if kill(-p.processIdentifier, SIGKILL) != 0 { kill(p.processIdentifier, SIGKILL) }
        }
        while !stopped, exited.wait(timeout: .now() + 0.05) == .timedOut {
            if isCancelled() || Date() >= deadline {
                stopped = true
                if kill(-p.processIdentifier, SIGKILL) != 0 { kill(p.processIdentifier, SIGKILL) }
                break
            }
        }
        if stopped { exited.wait() }
        let eof = Date().addingTimeInterval(1)
        while !(outBuf.finished && errBuf.finished), Date() < eof { usleep(5_000) }
        closePipes()
        var text = String(decoding: outBuf.data, as: UTF8.self)
        if text.hasSuffix("\n") { text.removeLast() }
        return Output(status: stopped ? 124 : p.terminationStatus, output: text, error: String(decoding: errBuf.data, as: UTF8.self))
    }

    /// Obergrenze für `input`.
    public static let maxInput = 4096

    /// Schreibt alles in die Pipe (ohne SIGPIPE; wartet per poll auf Platz, höchstens bis `deadline`) und schließt beide
    /// Enden auf unserer Seite (EOF fürs Kind). false: Zeitlimit erreicht, bevor alles geschrieben war. Hat das Kind
    /// stdin schon geschlossen (EPIPE), entscheidet sein Ergebnis: true.
    private static func write(_ data: Data, to pipe: Pipe, until deadline: Date) -> Bool {
        try? pipe.fileHandleForReading.close()
        let fd = pipe.fileHandleForWriting.fileDescriptor
        defer { try? pipe.fileHandleForWriting.close() }
        _ = fcntl(fd, F_SETNOSIGPIPE, 1)
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        return data.withUnsafeBytes { buf -> Bool in
            var off = 0
            while off < buf.count {
                let n = Darwin.write(fd, buf.baseAddress! + off, buf.count - off)
                if n > 0 { off += n; continue }
                if n < 0, errno == EINTR { continue }
                guard n < 0, errno == EAGAIN else { return n < 0 && errno == EPIPE }
                let ms = Int32(max(0, min(deadline.timeIntervalSinceNow * 1000, 1000)))
                guard ms > 0 else { return false }
                var p = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                _ = poll(&p, 1, ms)
            }
            return true
        }
    }

    /// Feste Suchliste für Interpreter (`env node`) und PATH der Kindprozesse; der geerbte PATH zählt nie.
    public static let searchDirectories = ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"]

    /// PATH-Ordner einer CLI: ihr eigener Ordner, dann die feste Suchliste; nur Ordner, die `isTrustedPath` bestehen.
    public static func searchPath(for executable: String, uid: uid_t = getuid()) -> [String] {
        var seen = Set<String>()
        return ([(executable as NSString).deletingLastPathComponent] + searchDirectories)
            .filter { seen.insert($0).inserted && isTrustedPath($0, uid: uid) }
    }

    /// Von op/bw dokumentierte Einstellungen, die aus der Umgebung der App durchgereicht werden (nur wenn gesetzt).
    public static let passedVariables: Set<String> = ["BITWARDENCLI_APPDATA_DIR", "OP_ACCOUNT", "OP_BIOMETRIC_UNLOCK_ENABLED"]

    /// Feste Minimal-Umgebung für CLIs (N6): HOME und USER aus der Benutzerdatenbank, LANG/LC_*, `passedVariables`, TMPDIR,
    /// PATH nur aus geprüften Ordnern, dazu `extra` (z. B. BW_SESSION). Sonst wird nichts geerbt; DYLD_*, LD_*, NODE_* nie.
    public static func environment(for executable: String, extra: [String: String] = [:]) -> [String: String] {
        var env = ProcessInfo.processInfo.environment.filter {
            $0.key == "LANG" || $0.key.hasPrefix("LC_") || passedVariables.contains($0.key)
        }
        if let pw = getpwuid(getuid()) {
            env["HOME"] = String(cString: pw.pointee.pw_dir)
            env["USER"] = String(cString: pw.pointee.pw_name)
            env["LOGNAME"] = env["USER"]
        }
        env["TMPDIR"] = NSTemporaryDirectory()
        env["PATH"] = searchPath(for: executable).joined(separator: ":")
        for (k, v) in extra { env[k] = v }
        return env.filter { !isForbiddenVariable($0.key) }
    }

    /// Variablen, die fremden Code in die CLI oder ihren Interpreter laden können.
    public static func isForbiddenVariable(_ key: String) -> Bool {
        ["DYLD_", "LD_", "NODE_"].contains { key.hasPrefix($0) }
    }

    /// Erste ausführbare reguläre Datei: eigener Pfad (wenn gesetzt), sonst die Standardorte.
    /// Symlinks werden aufgelöst, Rückgabe ist der aufgelöste Pfad (Verzeichnisse zählen nie).
    public static func locate(custom: String, candidates: [String]) -> String? {
        let own = (custom.trimmingCharacters(in: .whitespaces) as NSString).expandingTildeInPath
        if !own.isEmpty { return resolve(own) }
        return candidates.lazy.compactMap(resolve).first
    }

    static func resolve(_ path: String) -> String? {
        let fm = FileManager.default
        let r = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        guard (try? fm.attributesOfItem(atPath: r))?[.type] as? FileAttributeType == .typeRegular,
              fm.isExecutableFile(atPath: r) else { return nil }
        return r
    }

    /// Vertrauenswürdige CLI (F07, N6): reguläre Datei, `isTrustedPath` für die Datei, ihr Symlink-Ziel und alle Elternordner.
    /// Skripte: der Interpreter aus der Shebang-Zeile (bei `env` auch das Programm, aufgelöst über `searchPath`) wird genauso
    /// geprüft und darf selbst kein Skript sein.
    public static func isTrusted(_ path: String, uid: uid_t = getuid()) -> Bool {
        guard isTrustedFile(path, uid: uid),
              let tools = interpreters(of: path, searchPath: searchPath(for: path, uid: uid)) else { return false }
        return tools.allSatisfy { isTrustedFile($0, uid: uid) && interpreters(of: $0, searchPath: [])?.isEmpty == true }
    }

    static func isTrustedFile(_ path: String, uid: uid_t) -> Bool {
        var st = stat()
        return stat(path, &st) == 0 && st.st_mode & S_IFMT == S_IFREG && isTrustedPath(path, uid: uid)
    }

    /// Absoluter Pfad, bei dem jedes Teilstück (aufgelöst) samt aller Elternordner bis `/` root oder `uid` gehört, nie für alle
    /// beschreibbar ist (keine Ausnahme für Sticky-Ordner wie /tmp) und für die Gruppe nur bei `admin` oder `wheel`.
    public static func isTrustedPath(_ path: String, uid: uid_t = getuid()) -> Bool {
        guard path.hasPrefix("/") else { return false }
        var prefixes = ["/"], q = ""
        for part in path.split(separator: "/") { q += "/" + part; prefixes.append(q) }
        return prefixes.allSatisfy { p in
            guard let c = realpath(p, nil) else { return false }
            var d = String(cString: c)
            free(c)
            while true {
                var st = stat()
                // Gruppe admin (80) oder wheel (0) darf schreiben: Admins sind per sudo ohnehin root-gleich (Homebrew: 0775 admin)
                guard lstat(d, &st) == 0, st.st_mode & S_IFMT != S_IFLNK, st.st_uid == 0 || st.st_uid == uid, st.st_mode & S_IWOTH == 0,
                      st.st_mode & S_IWGRP == 0 || st.st_gid == 0 || st.st_gid == 80 else { return false }
                if d == "/" { return true }
                d = (d as NSString).deletingLastPathComponent
            }
        }
    }

    /// Interpreter aus der Shebang-Zeile: [] ohne Shebang, [Interpreter] oder bei `env` [env, Programm]; nil, wenn nicht
    /// lesbar oder nicht auflösbar. `env` nur mit einem Programmnamen (keine Optionen, keine Zuweisungen), aufgelöst über
    /// `searchPath` (derselbe PATH, den `environment` setzt).
    public static func interpreters(of path: String, searchPath: [String]) -> [String]? {
        guard let h = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? h.close() }
        let head = [UInt8]((try? h.read(upToCount: 512)) ?? Data())
        guard head.starts(with: [0x23, 0x21]) else { return [] }
        guard let nl = head.firstIndex(of: 0x0A) else { return nil }
        let parts = String(decoding: head[2..<nl], as: UTF8.self).split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\r" }).map(String.init)
        guard let tool = parts.first, tool.hasPrefix("/") else { return nil }
        guard (tool as NSString).lastPathComponent == "env" else { return [tool] }
        guard parts.count >= 2 else { return nil }
        let name = parts[1]
        guard !name.hasPrefix("-"), !name.contains("/"), !name.contains("=") else { return nil }
        return searchPath.lazy.map { $0 + "/" + name }.first { resolve($0) != nil }.map { [tool, $0] }
    }

    /// Team-ID von AgileBits (1Password). Quelle: `codesign -dv` auf die installierte `op` (Developer ID Application:
    /// AgileBits Inc.).
    public static let onePasswordTeamID = "2BUA8C4S2C"

    /// Gültige Signatur mit Apple-Anker und dieser Team-ID (Developer ID). Bei jedem Aufruf neu geprüft, kein Cache (N5).
    public static func hasTeamSignature(_ path: String, teamID: String) -> Bool {
        var code: SecStaticCode?, req: SecRequirement?
        let text = "anchor apple generic and certificate leaf[subject.OU] = \"\(teamID)\""
        return SecStaticCodeCreateWithPath(URL(fileURLWithPath: path) as CFURL, [], &code) == errSecSuccess && code != nil
            && SecRequirementCreateWithString(text as CFString, [], &req) == errSecSuccess && req != nil
            && SecStaticCodeCheckValidity(code!, SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckAllArchitectures), req) == errSecSuccess
    }

    /// Prüfung der App vor jedem Aufruf: Rechte für beide CLIs, bei `op` zusätzlich die Team-ID.
    public static func trustPolicy(_ p: PasswordProviderID) -> @Sendable (String) -> Bool {
        switch p {
        case .onePassword: { isTrusted($0) && hasTeamSignature($0, teamID: onePasswordTeamID) }
        case .bitwarden: { isTrusted($0) }
        }
    }

    /// Standardorte je CLI.
    public static func candidates(_ p: PasswordProviderID) -> [String] {
        ["/opt/homebrew/bin/", "/usr/local/bin/"].map { $0 + p.command }
    }

    /// stderr einer CLI als kurzer Text: ohne `[ERROR] <Datum> <Zeit>`, erste Zeile, höchstens 200 Zeichen.
    static func message(_ stderr: String) -> String {
        var t = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        if let line = t.split(whereSeparator: \.isNewline).first(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) {
            t = String(line)
        }
        if t.hasPrefix("[ERROR]") {
            t = String(t.dropFirst(7)).trimmingCharacters(in: .whitespaces)
            // Datum und Uhrzeit (2026/12/03 10:00:00) entfernen
            let parts = t.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
            if parts.count == 3, parts[0].contains("/"), parts[1].contains(":") { t = String(parts[2]) }
        }
        return String(t.prefix(200))
    }
}

/// 1Password über `op` (Desktop-Integration: 1Password fragt selbst nach Touch ID).
public final class OnePasswordCLI: PasswordProvider, @unchecked Sendable {
    public let id = PasswordProviderID.onePassword
    private let path: @Sendable () -> String?
    private let timeout: TimeInterval
    private let verify: @Sendable (String) -> Bool

    /// `path`: aktueller Pfad der CLI (Einstellung oder Standardort), nil = nicht installiert.
    /// `verify`: Prüfung vor jedem Aufruf (die App setzt `CommandRunner.trustPolicy(.onePassword)`).
    public init(path: @escaping @Sendable () -> String?, timeout: TimeInterval = 30,
                verify: @escaping @Sendable (String) -> Bool = { _ in true }) {
        self.path = path
        self.timeout = timeout
        self.verify = verify
    }

    public var executable: String? { path() }

    private func run(_ args: [String]) -> Result<String, PasswordError> {
        guard let exe = path() else { return .failure(.notInstalled) }
        guard verify(exe) else { return .failure(.failed(L10n.t("item.pass.untrusted", ["name": "1Password"]))) }
        let r = CommandRunner.run(exe, args, environment: CommandRunner.environment(for: exe), timeout: timeout)
        if r.timedOut { return .failure(.timedOut) }
        guard r.status == 0 else { return .failure(Self.error(r.error)) }
        return .success(r.output)
    }

    /// Fehlende Anmeldung bzw. ausgeschaltete Desktop-Integration: Hinweis, wo man sie einschaltet.
    static func error(_ stderr: String) -> PasswordError {
        let lower = stderr.lowercased()
        if lower.contains("not currently signed in") || lower.contains("no accounts configured")
            || lower.contains("account is not signed in") || lower.contains("connecting to desktop app") {
            return .failed(L10n.t("item.pass.op.integration"))
        }
        let m = CommandRunner.message(stderr)
        return .failed(m.isEmpty ? L10n.t("item.pass.failed", ["name": "1Password"]) : "1Password: " + m)
    }

    /// Text der Statuszeile zu stderr von `op`.
    public static func errorText(_ stderr: String) -> String { error(stderr).text }

    /// Ohne Anmeldung: `op account list` ist leer (Desktop-Integration aus).
    public func status() -> PasswordStatus {
        switch run(["account", "list", "--format", "json"]) {
        case .failure(.notInstalled): return .notInstalled
        case .failure(let e): return .error(e.text)
        case .success(let out):
            let accounts = (try? JSONSerialization.jsonObject(with: Data(out.utf8))) as? [Any]
            return (accounts?.isEmpty ?? true) ? .error(L10n.t("item.pass.op.integration")) : .unlocked
        }
    }

    public func list() -> Result<[PasswordItem], PasswordError> {
        run(["item", "list", "--format", "json", "--categories", "Login,Password"]).flatMap { out in
            PasswordParser.onePassword(Data(out.utf8)).map { .success($0) } ?? .failure(.failed(L10n.t("item.pass.parse", ["name": "1Password"])))
        }
    }

    /// Passwort und Benutzername als JSON (`value` exakt, auch mit Leerzeichen oder Zeilenumbruch am Ende), Einmalcode als Text.
    public func value(_ field: PasswordField, id: String) -> Result<String, PasswordError> {
        let args: [String] = switch field {
        case .password: ["item", "get", id, "--fields", "label=password", "--reveal", "--format", "json"]
        case .username: ["item", "get", id, "--fields", "label=username", "--format", "json"]
        case .totp: ["item", "get", id, "--otp"]
        }
        return run(args).flatMap { out in
            let v: String
            if field == .totp { v = out } else {
                guard let parsed = PasswordParser.onePasswordField(Data(out.utf8)) else {
                    return .failure(.failed(L10n.t("item.pass.parse", ["name": "1Password"])))
                }
                v = parsed
            }
            return v.isEmpty ? .failure(.noValue) : .success(v)
        }
    }
}

/// Bitwarden/Vaultwarden über `bw`. Server und Anmeldung richtet der Nutzer in `bw` ein.
/// Sitzung (`BW_SESSION`) nur im Speicher, gebunden an den Pfad der CLI; das Master-Passwort geht nur über eine Pipe
/// (`--passwordfile /dev/stdin`) an `bw unlock`, nie als Datei, in argv oder in der Umgebung. Entsperren und `bw lock` laufen nacheinander auf einer Queue; ein Sperren während
/// des Entsperrens verwirft dessen Ergebnis (Sperrzähler).
public final class BitwardenCLI: PasswordProvider, @unchecked Sendable {
    public let id = PasswordProviderID.bitwarden
    private let path: @Sendable () -> String?
    private let timeout: TimeInterval
    private struct Session: Sendable {
        var key: String?
        var exe: String?
        var locks = 0
        var unlocking = false
    }
    private let session = OSAllocatedUnfairLock(initialState: Session())
    private let serial = DispatchQueue(label: "gibby.bitwarden.session")
    private let verify: @Sendable (String) -> Bool

    /// `verify`: Prüfung vor jedem Aufruf (die App setzt `CommandRunner.trustPolicy(.bitwarden)`).
    public init(path: @escaping @Sendable () -> String?, timeout: TimeInterval = 30,
                verify: @escaping @Sendable (String) -> Bool = { _ in true }) {
        self.path = path
        self.timeout = timeout
        self.verify = verify
    }

    public var executable: String? { path() }
    public var isUnlocked: Bool { path().map { key(for: $0) != nil } ?? false }
    public var holdsSession: Bool { isUnlocked }
    public var syncs: Bool { true }

    /// Sitzung für diese CLI; anderer Pfad als beim Entsperren: Sitzung verwerfen.
    private func key(for exe: String) -> String? {
        session.withLock { s in
            if s.key != nil, s.exe != exe { s.key = nil; s.exe = nil }
            return s.key
        }
    }

    private func run(_ args: [String], input: Data? = nil) -> Result<String, PasswordError> {
        guard let exe = path() else { return .failure(.notInstalled) }
        guard verify(exe) else { return .failure(.failed(L10n.t("item.pass.untrusted", ["name": "Bitwarden"]))) }
        var env = ["BW_NOINTERACTION": "true"]
        if let s = key(for: exe) { env["BW_SESSION"] = s }
        let r = CommandRunner.run(exe, args, environment: CommandRunner.environment(for: exe, extra: env), input: input,
                                  timeout: timeout)
        if r.timedOut { return .failure(.timedOut) }
        guard r.status == 0 else {
            let lower = (r.error + r.output).lowercased()
            if lower.contains("vault is locked") { return .failure(.locked) }
            if lower.contains("not found") { return .failure(.noValue) }
            let m = CommandRunner.message(r.error.isEmpty ? r.output : r.error)
            return .failure(.failed(m.isEmpty ? L10n.t("item.pass.failed", ["name": "Bitwarden"]) : "Bitwarden: " + m))
        }
        return .success(r.output)
    }

    public func status() -> PasswordStatus {
        switch run(["status"]) {
        case .failure(.notInstalled): return .notInstalled
        case .failure(let e): return .error(e.text)
        case .success(let out):
            let s = PasswordParser.bitwardenStatus(out)
            // Ohne eigene Sitzung gilt der Tresor für gibby als gesperrt
            return s == .unlocked && !isUnlocked ? .locked : s
        }
    }

    public func list() -> Result<[PasswordItem], PasswordError> {
        guard isUnlocked else { return .failure(.locked) }
        return run(["list", "items"]).flatMap { out in
            PasswordParser.bitwarden(Data(out.utf8)).map { .success($0) } ?? .failure(.failed(L10n.t("item.pass.parse", ["name": "Bitwarden"])))
        }
    }

    public func value(_ field: PasswordField, id: String) -> Result<String, PasswordError> {
        guard isUnlocked else { return .failure(.locked) }
        return run(["get", field.rawValue, id]).flatMap { $0.isEmpty ? .failure(.noValue) : .success($0) }
    }

    /// `bw sync` (Server bzw. Vaultwarden). Fehler nur zum Anzeigen.
    public func sync() -> PasswordError? {
        guard isUnlocked else { return .locked }
        if case .failure(let e) = run(["sync"]) { return e }
        return nil
    }

    /// `bw unlock --raw --passwordfile /dev/stdin`, Passwort über die Pipe; der Puffer wird danach überschrieben.
    public func unlock(_ secret: String) -> Result<Void, PasswordError> {
        guard !secret.isEmpty else { return .failure(.locked) }
        return serial.sync {
            let locks = session.withLock { s -> Int in
                s.key = nil
                s.exe = nil
                s.unlocking = true
                return s.locks
            }
            defer { session.withLock { $0.unlocking = false } }
            guard let exe = path() else { return .failure(.notInstalled) }
            var input = Data(secret.utf8)
            let result = run(["unlock", "--raw", "--passwordfile", "/dev/stdin"], input: input)
            input.resetBytes(in: 0..<input.count)
            switch result {
            case .failure(.failed(let m)) where m.lowercased().contains("invalid master password"):
                return .failure(.failed(L10n.t("item.pass.bw.wrong")))
            case .failure(let e):
                return .failure(e)
            case .success(let key):
                let k = key.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !k.isEmpty, !k.contains(" ") else { return .failure(.failed(L10n.t("item.pass.bw.wrong"))) }
                // Inzwischen gesperrt (Bildschirmsperre, „Jetzt sperren“): Ergebnis verwerfen
                let kept = session.withLock { s -> Bool in
                    guard s.locks == locks else { return false }
                    s.key = k
                    s.exe = exe
                    return true
                }
                return kept ? .success(()) : .failure(.locked)
            }
        }
    }

    /// Sitzung sofort vergessen, `bw lock` danach auf der Queue (nach einem laufenden Entsperren).
    public func lock() {
        let needed = session.withLock { s -> Bool in
            defer { s.key = nil; s.exe = nil; s.locks += 1 }
            return s.key != nil || s.unlocking
        }
        guard needed, let exe = path() else { return }
        let t = timeout
        serial.async {
            _ = CommandRunner.run(exe, ["lock"], environment: CommandRunner.environment(for: exe, extra: ["BW_NOINTERACTION": "true"]),
                                  timeout: min(t, 10))
        }
    }
}

// MARK: Suche

/// Geladene Liste eines Anbieters mit vorberechneten Suchnamen.
struct PasswordIndex: Sendable {
    struct Entry: Sendable {
        let item: PasswordItem
        let title: NormalizedName
        let others: [NormalizedName]   // Benutzername und Hosts
    }

    let entries: [Entry]
    let loadedAt: Date

    init(_ items: [PasswordItem], loadedAt: Date) {
        entries = items.map { i in
            var names = [i.title]
            if let u = NormalizedName.umlautSpelling(i.title) { names.append(u) }
            let others = ([i.username] + i.hosts).filter { !$0.isEmpty }.map(NormalizedName.init)
            return Entry(item: i, title: NormalizedName(names[0]), others: names.dropFirst().map(NormalizedName.init) + others)
        }.sorted { $0.item.title.localizedStandardCompare($1.item.title) == .orderedAscending }
        self.loadedAt = loadedAt
    }

    /// Titel (auch Subsequenz), Benutzername und Host (Präfix, Wortpräfix).
    func search(_ text: String) -> [(item: PasswordItem, quality: Double)] {
        let q = Query(text)
        return entries.compactMap { e in
            let v = Matcher.cheap(q, e.title) ?? e.others.lazy.compactMap { Matcher.cheap(q, $0).map { $0 * 0.9 } }.max()
                ?? Matcher.subsequence(q, e.title).map { $0 * 0.8 }
            return v.map { (e.item, $0) }
        }
    }
}
