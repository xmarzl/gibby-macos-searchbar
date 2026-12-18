import Foundation

/// Regeln für das Selbst-Update (die App lädt, prüft und installiert, siehe `Updater`).
public enum UpdatePolicy {
    /// Signatur-Identifier der App.
    public static let identifier = "local.gibby"
    /// Wartezeit nach dem Schließen der Leiste, bevor ein geladenes Update eingespielt wird.
    public static let installDelay: TimeInterval = 3

    /// Code-Requirement, das ein neues Bundle erfüllen muss: gleicher Identifier und gleiches Signatur-Zertifikat
    /// (SHA-1 des Leaf-Zertifikats) wie die laufende App. nil = kein Update (fremder Identifier oder kein Zertifikat).
    /// Ad-hoc signiert (kein Zertifikat zum Festnageln): nur der Identifier. Das Update läuft dann nie von selbst,
    /// sondern nur nach Klick auf „Jetzt installieren“ (`autoInstallAllowed`).
    public static func requirement(identifier: String?, leafSHA1: [UInt8]?, adhoc: Bool) -> String? {
        guard identifier == Self.identifier else { return nil }
        if adhoc { return "identifier \"\(Self.identifier)\"" }
        guard let leaf = leafSHA1, leaf.count == 20 else { return nil }
        let hex = leaf.map { String(format: "%02x", $0) }.joined()
        return "identifier \"\(Self.identifier)\" and certificate leaf = H\"\(hex)\""
    }

    /// Automatisches Einspielen (Schalter „ohne Nachfrage“) gilt nur mit Zertifikat; ad-hoc immer erst nach Klick.
    public static func autoInstallAllowed(switchOn: Bool, adhoc: Bool) -> Bool { switchOn && !adhoc }

    /// Einspielen beendet die App: nur bei geschlossener Leiste und wenn nichts läuft (Einfügen, Workflow,
    /// Passwortabruf, Geheimnis in der Zwischenablage).
    public static func mayInstall(panelOpen: Bool, busy: Bool) -> Bool { !panelOpen && !busy }

    /// So lange bleibt ein geladenes, nicht bestätigtes Update im Arbeitsordner; danach verwerfen, die nächste Prüfung lädt neu.
    public static let pendingLifetime: TimeInterval = 24 * 3600

    /// Geladenes und vollständig geprüftes Update (Prüfsumme, Zip, Signatur), das auf die Installation wartet.
    /// `approved` setzt nur der Nutzer (Suchleiste, Einstellungen, Menü), nie die Config.
    public struct Pending: Equatable, Sendable {
        public var version: String
        public var loadedAt: Date
        public var approved: Bool
        public init(version: String, loadedAt: Date, approved: Bool = false) {
            self.version = version
            self.loadedAt = loadedAt
            self.approved = approved
        }
    }

    /// Nächster Schritt für ein wartendes Update.
    public enum Step: Equatable, Sendable {
        /// Einspielen, sobald die Leiste zu ist und nichts läuft (`mayInstall`).
        case install
        /// Hinweis zeigen und auf Zustimmung warten.
        case ask
        /// Bundle verwerfen (zu lange unbestätigt).
        case discard
    }

    /// Zustimmung oder Schalter „Updates ohne Nachfrage installieren“ -> einspielen; sonst nachfragen, nach
    /// `pendingLifetime` ohne Zustimmung verwerfen.
    public static func step(_ p: Pending, autoInstall: Bool, now: Date) -> Step {
        if p.approved || autoInstall { return .install }
        return now.timeIntervalSince(p.loadedAt) >= pendingLifetime ? .discard : .ask
    }

    /// Gefundene Version laden? Ja, wenn nichts wartet oder sie neuer ist als das wartende Update (das dann ersetzt wird).
    /// Ein bestätigtes Update wird nicht mehr ersetzt (es wird gleich eingespielt).
    public static func shouldLoad(_ latest: String, pending: Pending?) -> Bool {
        guard let p = pending else { return true }
        return !p.approved && isNewer(latest, than: p.version)
    }

    /// Return in der Suchleiste installiert das bereite Update nur bei leerer Eingabe, ohne Pfeiltasten-Auswahl,
    /// ohne Aktionsliste und Rückfrage; sonst wirkt Return wie bisher.
    public static func returnInstalls(ready: Bool, queryEmpty: Bool, browsing: Bool) -> Bool {
        ready && queryEmpty && !browsing
    }

    /// Versionsvergleich Punkt für Punkt numerisch (fehlende Stellen = 0).
    public static func isNewer(_ a: String, than b: String) -> Bool {
        let x = a.split(separator: ".").map { Int($0) ?? 0 }, y = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(x.count, y.count) {
            let l = i < x.count ? x[i] : 0, r = i < y.count ? y[i] : 0
            if l != r { return l > r }
        }
        return false
    }

    /// Zip vor dem Entpacken vollständig prüfen (F06, N7). Zentralverzeichnis: jeder Name unter `root/`, kein absoluter Pfad,
    /// kein `..`, kein Backslash, keine doppelten Namen (ohne Groß-/Kleinschreibung), nur Dateien und Ordner (kein Symlink),
    /// nur „stored“/„deflate“, unverschlüsselt. Jeder lokale Header steht genau dort, wo der vorige Eintrag endet (ab Offset 0,
    /// in Reihenfolge des Zentralverzeichnisses), mit identischem Namen, Flags, Methode und Größen; Data-Descriptor (mit oder
    /// ohne Signatur) muss zum Zentralverzeichnis passen. Keine Daten vor, zwischen oder nach den Einträgen. Zip64 wird abgelehnt.
    public static func zipIsSafe(_ zip: Data, root: String = "gibby.app") -> Bool {
        let b = [UInt8](zip)
        func has(_ o: Int, _ n: Int) -> Bool { o >= 0 && n >= 0 && o <= b.count - n }
        func u16(_ o: Int) -> Int { Int(b[o]) | Int(b[o + 1]) << 8 }
        func u32(_ o: Int) -> Int { u16(o) | u16(o + 2) << 16 }
        // Extrafelder lückenlos lesbar, kein Zip64-Feld (0x0001)
        func extraIsSafe(_ o: Int, _ n: Int) -> Bool {
            var q = o
            while q < o + n {
                guard q + 4 <= o + n, u16(q) != 0x0001 else { return false }
                q += 4 + u16(q + 2)
            }
            return q == o + n
        }
        guard b.count >= 22 else { return false }
        // Ende des Zentralverzeichnisses: Kommentar reicht genau bis zum Dateiende
        guard let eocd = stride(from: b.count - 22, through: max(0, b.count - 22 - 65535), by: -1)
            .first(where: { u32($0) == 0x0605_4b50 && $0 + 22 + u16($0 + 20) == b.count }) else { return false }
        let count = u16(eocd + 10), size = u32(eocd + 12), cd = u32(eocd + 16)
        guard u16(eocd + 4) == 0, u16(eocd + 6) == 0, u16(eocd + 8) == count, count > 0, count != 0xFFFF,
              size != 0xFFFF_FFFF, cd != 0xFFFF_FFFF, cd + size == eocd else { return false }
        var p = cd, next = 0
        var names = Set<String>()
        for _ in 0..<count {
            guard p + 46 <= eocd, u32(p) == 0x0201_4b50 else { return false }
            let flags = u16(p + 8), method = u16(p + 10), crc = u32(p + 16), csize = u32(p + 20), usize = u32(p + 24)
            let nameLen = u16(p + 28), extraLen = u16(p + 30), commentLen = u16(p + 32), local = u32(p + 42)
            let type = u32(p + 38) >> 16 & 0o170000
            guard flags & ~0x080E == 0, method == 0 || method == 8, u16(p + 34) == 0,
                  csize != 0xFFFF_FFFF, usize != 0xFFFF_FFFF, local != 0xFFFF_FFFF,
                  type == 0 || type == 0o100000 || type == 0o040000,
                  p + 46 + nameLen + extraLen + commentLen <= eocd, extraIsSafe(p + 46 + nameLen, extraLen) else { return false }
            let nameBytes = b[(p + 46)..<(p + 46 + nameLen)]
            guard let name = String(bytes: nameBytes, encoding: .utf8), zipNameIsSafe(name, root: root),
                  !name.hasSuffix("/") || usize == 0 else { return false }
            let key = (name.hasSuffix("/") ? String(name.dropLast()) : name).precomposedStringWithCanonicalMapping.lowercased()
            guard names.insert(key).inserted else { return false }
            // Lokaler Header genau am Ende des vorigen Eintrags, Inhalt wie im Zentralverzeichnis
            guard local == next, has(local, 30), u32(local) == 0x0403_4b50, u16(local + 6) == flags, u16(local + 8) == method
            else { return false }
            let lNameLen = u16(local + 26), lExtraLen = u16(local + 28)
            let sizes = [u32(local + 14), u32(local + 18), u32(local + 22)]
            guard lNameLen == nameLen, has(local + 30, lNameLen + lExtraLen),
                  b[(local + 30)..<(local + 30 + lNameLen)].elementsEqual(nameBytes),
                  extraIsSafe(local + 30 + lNameLen, lExtraLen),
                  sizes == [crc, csize, usize] || (flags & 0x0008 != 0 && sizes == [0, 0, 0]) else { return false }
            var end = local + 30 + lNameLen + lExtraLen + csize
            guard has(end, 0) else { return false }
            if flags & 0x0008 != 0 {
                if has(end, 16), u32(end) == 0x0807_4b50, [u32(end + 4), u32(end + 8), u32(end + 12)] == [crc, csize, usize] {
                    end += 16
                } else if has(end, 12), [u32(end), u32(end + 4), u32(end + 8)] == [crc, csize, usize] {
                    end += 12
                } else { return false }
            }
            next = end
            p += 46 + nameLen + extraLen + commentLen
        }
        return p == eocd && next == cd
    }

    /// Name eines Zip-Eintrags: relativ, unter `root`, ohne `..`, `\\` und Steuerzeichen.
    public static func zipNameIsSafe(_ name: String, root: String) -> Bool {
        guard !name.hasPrefix("/"), !name.contains("\\"), !name.unicodeScalars.contains(where: { $0.value < 0x20 }) else { return false }
        let parts = name.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.first.map(String.init) == root else { return false }
        return !parts.contains("..") && !parts.dropLast().contains("") && !parts.dropLast().contains(".")
    }
}
