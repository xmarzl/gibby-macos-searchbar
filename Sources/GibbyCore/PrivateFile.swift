import Darwin
import Foundation

/// Private Dateien im Datenordner: Ordner 0700, Dateien 0600, nie kurz für andere lesbar.
public enum PrivateFile {
    public struct Failure: Error, CustomStringConvertible {
        public let description: String
    }

    /// Dateien mit Nutzerdaten im Datenordner (relativ), beim Start auf 0600 gesetzt.
    public static let dataFiles = ["config.json", "config.json.bak", "knowledge.json", "history.json", "clipboard/history.json"]

    /// Legt den Ordner mit 0700 an bzw. entzieht Gruppe und anderen alle Rechte. Fremder Besitzer oder Symlink: Fehler.
    public static func ensureDirectory(_ dir: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var st = stat()
        guard lstat(dir.path, &st) == 0, st.st_mode & S_IFMT == S_IFDIR, st.st_uid == getuid() else {
            throw Failure(description: "\(dir.path): not a private directory")
        }
        // Nur Rechte für Gruppe und andere entfernen (ein schreibgeschützter Ordner bleibt schreibgeschützt)
        if st.st_mode & 0o077 != 0, chmod(dir.path, st.st_mode & 0o700) != 0 {
            throw Failure(description: "\(dir.path): chmod failed")
        }
    }

    /// Datenordner 0700, bekannte Dateien 0600 (auch Altbestand).
    public static func secureDataDirectory(_ dir: URL) {
        try? ensureDirectory(dir)
        for name in dataFiles {
            let p = dir.appendingPathComponent(name).path
            var st = stat()
            if lstat(p, &st) == 0, st.st_mode & S_IFMT == S_IFREG, st.st_mode & 0o777 != 0o600 { chmod(p, 0o600) }
        }
    }

    /// Schreibt mit 0600 in eine neue temporäre Datei (O_EXCL, kein Symlink) und benennt sie atomar um.
    public static func write(_ data: Data, to url: URL) throws {
        let tmp = url.deletingLastPathComponent()
            .appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString.prefix(8)).tmp").path
        let fd = open(tmp, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw CocoaError(.fileWriteNoPermission, userInfo: [NSFilePathErrorKey: url.path]) }
        _ = fchmod(fd, 0o600)
        let ok = data.withUnsafeBytes { buf -> Bool in
            var off = 0
            while off < buf.count {
                let n = Darwin.write(fd, buf.baseAddress! + off, buf.count - off)
                if n <= 0 { return false }
                off += n
            }
            return true
        }
        close(fd)
        guard ok, rename(tmp, url.path) == 0 else {
            unlink(tmp)
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: url.path])
        }
    }
}
