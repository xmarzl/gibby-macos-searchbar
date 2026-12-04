import Darwin
import Foundation
import GibbyCore

/// Phase 19 (P35): Review-Funde N5 (kein Signatur-Cache), N6 (Pfadkette, Shebang, Minimal-Umgebung), N7 (Zip vollständig).
@MainActor func runCorePhase19() {
    print("== core (Phase 19)")
    runZipLocalHeaders()
    runTrustedChain()
    runShebang()
    runMinimalEnvironment()
    runSignatureNoCache()
}

private var repoDir: URL {
    URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
}

private func trustedTemp() -> URL {
    let dir = tempDir()
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
    chmod(dir.path, 0o755)
    return dir
}

// MARK: N7

private struct ZipEntry {
    var name: String
    var local: String? = nil
    var mode = 0o100644
    var data = Data("x".utf8)
    var size: Int? = nil
}

private func le16(_ v: Int) -> [UInt8] { [UInt8(v & 0xFF), UInt8(v >> 8 & 0xFF)] }
private func le32(_ v: Int) -> [UInt8] { le16(v & 0xFFFF) + le16(v >> 16 & 0xFFFF) }

/// Kleines „stored“-Zip (CRC 0, wird nicht geprüft) mit Fehlern nach Wunsch.
private func makeZip(_ entries: [ZipEntry], prefix: [UInt8] = [], gap: [UInt8] = [], suffix: [UInt8] = []) -> Data {
    var out = prefix, central: [UInt8] = []
    for (i, e) in entries.enumerated() {
        let offset = out.count, name = Array(e.name.utf8), local = Array((e.local ?? e.name).utf8)
        let size = e.size ?? e.data.count
        out += le32(0x0403_4b50) + le16(20) + le16(0) + le16(0) + le32(0) + le32(0) + le32(size) + le32(e.data.count)
            + le16(local.count) + le16(0) + local + Array(e.data)
        if i == 0 { out += gap }
        central += le32(0x0201_4b50) + le16(0x0314) + le16(20) + le16(0) + le16(0) + le32(0) + le32(0) + le32(size) + le32(e.data.count)
            + le16(name.count) + le16(0) + le16(0) + le16(0) + le16(0) + le32(e.mode << 16) + le32(offset) + name
    }
    let cd = out.count
    out += central + le32(0x0605_4b50) + le16(0) + le16(0) + le16(entries.count) + le16(entries.count)
        + le32(central.count) + le32(cd) + le16(0) + suffix
    return Data(out)
}

@MainActor private func runZipLocalHeaders() {
    let dir = ZipEntry(name: "gibby.app/", mode: 0o040755, data: Data())
    let plist = ZipEntry(name: "gibby.app/Contents/Info.plist")
    check(UpdatePolicy.zipIsSafe(makeZip([dir, plist])), "N7: sauberes Test-Zip -> ok")
    var renamed = plist
    renamed.local = "gibby.app/Contents/Info.plisx"
    let cases: [(String, Data)] = [
        ("lokaler Name weicht ab", makeZip([dir, renamed])),
        ("Lücke zwischen Einträgen", makeZip([dir, plist], gap: [0, 0, 0, 0])),
        ("Daten vor dem ersten Eintrag", makeZip([dir, plist], prefix: Array("XXXX".utf8))),
        ("Daten nach dem Ende", makeZip([dir, plist], suffix: [1, 2, 3])),
        ("Symlink-Modus", makeZip([dir, ZipEntry(name: "gibby.app/link", mode: 0o120755, data: Data("/etc".utf8))])),
        ("Name mit ..", makeZip([dir, ZipEntry(name: "gibby.app/../x")])),
        ("absoluter Pfad", makeZip([dir, ZipEntry(name: "/gibby.app/x")])),
        ("doppelter Name", makeZip([dir, plist, plist])),
        ("Name doppelt bis auf Groß-/Kleinschreibung", makeZip([dir, ZipEntry(name: "gibby.app/A"), ZipEntry(name: "gibby.app/a")])),
        ("Zip64-Größe", makeZip([dir, ZipEntry(name: "gibby.app/x", size: 0xFFFF_FFFF)])),
    ]
    for (label, data) in cases { check(!UpdatePolicy.zipIsSafe(data), "N7: \(label) -> abgelehnt") }

    // Echtes Release-Zip (ditto, Data-Descriptor) besteht; Fälschungen davon nicht
    // Version aus VERSION; fehlt das Zip (z. B. vor release.sh), wird übersprungen
    let version = ((try? String(contentsOf: repoDir.appendingPathComponent("VERSION"), encoding: .utf8)) ?? "")
        .trimmingCharacters(in: .whitespacesAndNewlines)
    let zipPath = "releases/\(version)/gibby-\(version).zip"
    guard !version.isEmpty, let real = try? Data(contentsOf: repoDir.appendingPathComponent(zipPath)) else {
        print("skip N7: \(zipPath) fehlt, Prüfung des echten Release-Zips übersprungen")
        return
    }
    check(UpdatePolicy.zipIsSafe(real), "N7: echtes Release-Zip \(version) besteht")
    var bytes = [UInt8](real)
    let sig: [UInt8] = [0x50, 0x4B, 0x03, 0x04]
    let locals = Array((0..<(bytes.count - 4)).lazy.filter { Array(bytes[$0..<($0 + 4)]) == sig }.prefix(2))
    if locals.count == 2 {
        bytes[locals[1] + 30 + 10] ^= 0x01   // Zeichen nach „gibby.app/“ im zweiten lokalen Namen
        check(!UpdatePolicy.zipIsSafe(Data(bytes)), "N7: Release-Zip mit verändertem lokalem Namen -> abgelehnt")
    } else { check(false, "N7: lokale Header im Release-Zip gefunden") }
    check(!UpdatePolicy.zipIsSafe(real + Data([0])) && !UpdatePolicy.zipIsSafe(Data([0]) + real),
          "N7: Release-Zip mit Daten davor/danach -> abgelehnt")
}

// MARK: N6 Pfadkette

@MainActor private func runTrustedChain() {
    let fm = FileManager.default
    let root = trustedTemp()
    defer { try? fm.removeItem(at: root) }
    let a = root.appendingPathComponent("a"), b = a.appendingPathComponent("b")
    try? fm.createDirectory(at: b, withIntermediateDirectories: true)
    chmod(a.path, 0o755); chmod(b.path, 0o755)
    let cli = b.appendingPathComponent("cli").path
    fm.createFile(atPath: cli, contents: Data("#!/bin/sh\n".utf8), attributes: [.posixPermissions: 0o755])
    check(CommandRunner.isTrusted(cli), "N6: Kette aus eigenen 0755-Ordnern -> vertrauenswürdig")
    for (m, label) in [(0o777, "weltbeschreibbar"), (0o775, "gruppenbeschreibbar"), (0o1777, "Sticky wie /tmp")] {
        chmod(a.path, mode_t(m))
        check(!CommandRunner.isTrusted(cli) && !CommandRunner.isTrustedPath(b.path), "N6: Großelternordner \(label) -> abgelehnt")
    }
    // Gruppe admin (80) darf schreiben, eine Gruppe mit weiteren Mitgliedern (everyone, 12) nicht, für alle nie
    if chown(a.path, uid_t.max, 80) == 0 {
        chmod(a.path, 0o775)
        check(CommandRunner.isTrusted(cli), "N6: Ordner 0775 mit Gruppe admin -> ok")
        chmod(a.path, 0o777)
        check(!CommandRunner.isTrusted(cli), "N6: Ordner 0777 mit Gruppe admin -> abgelehnt")
    } else { print("  (N6: Benutzer nicht in admin, Test 0775 admin übersprungen)") }
    if chown(a.path, uid_t.max, 12) == 0 {
        chmod(a.path, 0o775)
        check(!CommandRunner.isTrusted(cli), "N6: Ordner 0775 mit Gruppe everyone -> abgelehnt")
    } else { check(false, "N6: Gruppe everyone setzbar") }
    chmod(a.path, 0o755)
    check(!CommandRunner.isTrustedPath(b.path, uid: getuid() + 1), "N6: Ordnerkette mit fremdem Besitzer -> abgelehnt")
    if let op = CommandRunner.locate(custom: "", candidates: CommandRunner.candidates(.onePassword)) {
        check(CommandRunner.isTrusted(op), "N6: installierte op (Homebrew, 0775 admin) -> vertrauenswürdig")   // nur lesend
    }
    check(!CommandRunner.isTrustedPath("relativ/pfad") && CommandRunner.isTrustedPath("/usr/bin"), "N6: relativer Pfad abgelehnt, /usr/bin ok")

    let tmpFile = "/tmp/gibby-p19-\(UUID().uuidString)"
    fm.createFile(atPath: tmpFile, contents: Data("#!/bin/sh\n".utf8), attributes: [.posixPermissions: 0o755])
    check(!CommandRunner.isTrusted(tmpFile), "N6: CLI unter /tmp -> abgelehnt")
    try? fm.removeItem(atPath: tmpFile)

    // Symlinks: Ordner des Links und Ziel zählen
    let open = root.appendingPathComponent("offen")
    try? fm.createDirectory(at: open, withIntermediateDirectories: true)
    let goodLink = root.appendingPathComponent("gut").path, badLink = open.appendingPathComponent("link").path
    try? fm.createSymbolicLink(atPath: goodLink, withDestinationPath: cli)
    try? fm.createSymbolicLink(atPath: badLink, withDestinationPath: cli)
    let target = open.appendingPathComponent("ziel").path
    fm.createFile(atPath: target, contents: Data("#!/bin/sh\n".utf8), attributes: [.posixPermissions: 0o755])
    let toOpen = root.appendingPathComponent("zuoffen").path
    try? fm.createSymbolicLink(atPath: toOpen, withDestinationPath: target)
    chmod(open.path, 0o777)
    check(CommandRunner.isTrusted(goodLink), "N6: Symlink im geprüften Ordner auf geprüftes Ziel -> ok")
    check(!CommandRunner.isTrusted(badLink), "N6: Symlink in weltbeschreibbarem Ordner -> abgelehnt")
    check(!CommandRunner.isTrusted(toOpen), "N6: Symlink-Ziel in weltbeschreibbarem Ordner -> abgelehnt")
    chmod(open.path, 0o755)
}

// MARK: N6 Shebang

@MainActor private func runShebang() {
    let fm = FileManager.default
    let dir = trustedTemp()
    defer { try? fm.removeItem(at: dir) }
    func script(_ name: String, _ text: String) -> String {
        let p = dir.appendingPathComponent(name).path
        fm.createFile(atPath: p, contents: Data(text.utf8), attributes: [.posixPermissions: 0o755])
        return p
    }
    let tool = "gibby-p19-node"
    let node = dir.appendingPathComponent(tool).path
    try? fm.copyItem(atPath: "/usr/bin/true", toPath: node)   // Mach-O, nur kopiert, nie ausgeführt
    chmod(node, 0o755)
    let sh = script("sh-cli", "#!/bin/sh\necho\n"), envCLI = script("env-cli", "#!/usr/bin/env \(tool)\n")
    let search = CommandRunner.searchPath(for: envCLI)
    check(CommandRunner.interpreters(of: node, searchPath: search) == [], "N6: Programm ohne Shebang -> kein Interpreter")
    check(CommandRunner.interpreters(of: sh, searchPath: search) == ["/bin/sh"], "N6: #!/bin/sh -> /bin/sh")
    check(CommandRunner.interpreters(of: envCLI, searchPath: search) == ["/usr/bin/env", node], "N6: #!/usr/bin/env node -> über feste Suchliste")
    check(CommandRunner.isTrusted(envCLI), "N6: env-Skript mit geprüftem Interpreter -> ok")
    chmod(node, 0o775)
    check(!CommandRunner.isTrusted(envCLI), "N6: gruppenbeschreibbarer Interpreter -> abgelehnt")
    chmod(node, 0o755)
    for (name, text) in [("opt", "#!/usr/bin/env -S \(tool)\n"), ("assign", "#!/usr/bin/env NODE_OPTIONS=x \(tool)\n"),
                         ("missing", "#!/usr/bin/env gibby-p19-nichtda\n"), ("relative", "#!sh\n"), ("noline", "#!/bin/sh")] {
        let p = script(name, text)
        check(CommandRunner.interpreters(of: p, searchPath: search) == nil && !CommandRunner.isTrusted(p), "N6: Shebang \(name) -> abgelehnt")
    }
    // Interpreter darf kein Skript sein, und nicht in einem offenen Ordner liegen
    check(!CommandRunner.isTrusted(script("nested", "#!\(sh)\n")), "N6: Skript als Interpreter -> abgelehnt")
    let open = dir.appendingPathComponent("offen")
    try? fm.createDirectory(at: open, withIntermediateDirectories: true)
    try? fm.copyItem(atPath: "/usr/bin/true", toPath: open.appendingPathComponent("interp").path)
    chmod(open.path, 0o777)
    check(!CommandRunner.isTrusted(script("openinterp", "#!\(open.path)/interp\n")), "N6: Interpreter in weltbeschreibbarem Ordner -> abgelehnt")
    chmod(open.path, 0o755)

    // Geerbter PATH zählt nie
    let other = trustedTemp()
    defer { try? fm.removeItem(at: other) }
    let only = "gibby-p19-only"
    try? fm.copyItem(atPath: "/usr/bin/true", toPath: other.appendingPathComponent(only).path)
    let saved = getenv("PATH").map { String(cString: $0) }
    setenv("PATH", other.path, 1)
    let viaPath = script("viapath", "#!/usr/bin/env \(only)\n")
    check(CommandRunner.interpreters(of: viaPath, searchPath: CommandRunner.searchPath(for: viaPath)) == nil && !CommandRunner.isTrusted(viaPath),
          "N6: env-Programm nur im geerbten PATH -> nicht gefunden")
    if let saved { setenv("PATH", saved, 1) } else { unsetenv("PATH") }
}

// MARK: N6 Minimal-Umgebung

@MainActor private func runMinimalEnvironment() {
    let planted = ["NODE_OPTIONS": "--require /tmp/x.js", "NODE_PATH": "/tmp", "DYLD_INSERT_LIBRARIES": "/tmp/x.dylib",
                   "LD_PRELOAD": "/tmp/x.so", "BW_SESSION": "geerbt", "GIBBY_BW_PW": "geerbt", "P19_FREMD": "1",
                   "PATH": "/tmp:/usr/bin", "HOME": "/tmp",
                   "BITWARDENCLI_APPDATA_DIR": "/x/bw", "OP_ACCOUNT": "acc", "OP_BIOMETRIC_UNLOCK_ENABLED": "true", "OP_FREMD": "1"]
    var saved: [String: String?] = [:]
    for (k, v) in planted { saved[k] = getenv(k).map { String(cString: $0) }; setenv(k, v, 1) }
    defer { for (k, v) in saved { if let v { setenv(k, v, 1) } else { unsetenv(k) } } }

    let env = CommandRunner.environment(for: "/usr/bin/true", extra: ["BW_SESSION": "S", "BW_NOINTERACTION": "true",
                                                                      "NODE_OPTIONS": "x", "DYLD_X": "y", "LD_X": "z"])
    let allowed: Set<String> = ["HOME", "USER", "LOGNAME", "TMPDIR", "PATH", "LANG", "BW_SESSION", "BW_NOINTERACTION",
                                "BITWARDENCLI_APPDATA_DIR", "OP_ACCOUNT", "OP_BIOMETRIC_UNLOCK_ENABLED"]
    check(env.keys.allSatisfy { allowed.contains($0) || $0.hasPrefix("LC_") }, "N6: Umgebung nur feste Variablen (\(env.keys.sorted()))")
    check(!env.keys.contains { CommandRunner.isForbiddenVariable($0) } && env["BW_SESSION"] == "S" && env["GIBBY_BW_PW"] == nil,
          "N6: kein NODE_*/DYLD_*/LD_*, BW_SESSION nur gezielt")
    check(env["BITWARDENCLI_APPDATA_DIR"] == "/x/bw" && env["OP_ACCOUNT"] == "acc" && env["OP_BIOMETRIC_UNLOCK_ENABLED"] == "true"
          && env["OP_FREMD"] == nil, "N6: nur die drei dokumentierten op/bw-Variablen durchgereicht")
    let path = (env["PATH"] ?? "").split(separator: ":").map(String.init)
    check(env["HOME"] == NSHomeDirectory() && env["HOME"] != "/tmp" && path.contains("/usr/bin") && !path.contains("/tmp")
          && path.allSatisfy { CommandRunner.isTrustedPath($0) }, "N6: HOME aus der Benutzerdatenbank, PATH nur geprüfte Ordner (\(path))")
    if CommandRunner.isTrustedPath("/opt/homebrew/bin") {
        check(CommandRunner.searchPath(for: "/usr/bin/true").contains("/opt/homebrew/bin"), "N6: geprüftes /opt/homebrew/bin im PATH")
    }
    // Kindprozess sieht genau diese Umgebung
    let r = CommandRunner.run("/usr/bin/env", [], environment: env, timeout: 10)
    let names = r.output.split(separator: "\n").compactMap { $0.split(separator: "=").first.map(String.init) }
    check(r.status == 0 && !names.isEmpty && names.allSatisfy { env[$0] != nil || $0 == "__CF_USER_TEXT_ENCODING" }
          && !names.contains { CommandRunner.isForbiddenVariable($0) }, "N6: Kindprozess ohne geerbte Variablen (\(names))")
}

// MARK: N5

@MainActor private func runSignatureNoCache() {
    guard let real = CommandRunner.locate(custom: "", candidates: CommandRunner.candidates(.onePassword)) else {
        print("  (N5: keine installierte op, Signatur-Test übersprungen)")
        return
    }
    let dir = trustedTemp()
    defer { try? FileManager.default.removeItem(at: dir) }
    let copy = dir.appendingPathComponent("op").path
    try? FileManager.default.copyItem(atPath: real, toPath: copy)   // nur kopiert, nie ausgeführt
    let t = Date()
    let before = CommandRunner.hasTeamSignature(copy, teamID: CommandRunner.onePasswordTeamID)
    let ms = Int(Date().timeIntervalSince(t) * 1000)
    check(before && ms < 1000, "N5: Kopie der op trägt die Team-ID, Prüfung ohne Cache \(ms) ms")
    // In-place überschreiben, Inode, Größe und mtime bleiben gleich
    var st = stat()
    stat(copy, &st)
    let fd = Darwin.open(copy, O_WRONLY)
    var byte: UInt8 = 0x5A
    _ = pwrite(fd, &byte, 1, off_t(st.st_size / 2))
    var times = [st.st_atimespec, st.st_mtimespec]
    futimens(fd, &times)
    close(fd)
    var after = stat()
    stat(copy, &after)
    check(after.st_ino == st.st_ino && after.st_size == st.st_size && after.st_mtimespec.tv_sec == st.st_mtimespec.tv_sec
          && after.st_mtimespec.tv_nsec == st.st_mtimespec.tv_nsec
          && !CommandRunner.hasTeamSignature(copy, teamID: CommandRunner.onePasswordTeamID),
          "N5: in-place veränderte Datei (gleiche Inode/Größe/mtime) -> Signatur ungültig")
}
