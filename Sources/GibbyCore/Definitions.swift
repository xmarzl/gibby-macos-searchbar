import CoreServices
import Foundation

/// Wörterbuch (`define <wort>`): Definition aus den lokalen macOS-Wörterbüchern über Dictionary Services, kein Netz.
public enum Definitions {
    public static let appBundleID = "com.apple.Dictionary"
    /// Längere Eingaben werden nicht nachgeschlagen.
    static let maxLength = 100
    /// Höchstens so viele Zeichen Definition im Speicher (Untertitel, Kopieren, große Schrift).
    static let maxDefinition = 4000

    /// Definition des ganzen Texts, nil ohne Eintrag. Blockiert kurz: nie auf dem Hauptthread aufrufen.
    public static func lookup(_ word: String) -> String? {
        let w = word.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !w.isEmpty, w.count <= maxLength else { return nil }
        let range = CFRange(location: 0, length: (w as NSString).length)
        guard let raw = DCSCopyTextDefinition(nil, w as CFString, range)?.takeRetainedValue() as String? else { return nil }
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return nil }
        return t.count > maxDefinition ? String(t.prefix(maxDefinition)) + "…" : t
    }

    /// `dict://<wort>` für die Wörterbuch-App. Alles außer ASCII-Buchstaben, Ziffern und `-._~` wird prozentkodiert.
    public static func url(_ word: String) -> String {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        return "dict://" + (word.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")
    }

    /// Einzeilige Kurzfassung für den Untertitel.
    public static func summary(_ definition: String, max: Int = 160) -> String {
        let flat = definition.prefix(max * 4).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return flat.count > max ? String(flat.prefix(max)) + "…" : flat
    }
}
