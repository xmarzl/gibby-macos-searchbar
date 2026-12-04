import Foundation

/// Große Schrift (Cmd+L, Universal Action „Groß anzeigen“): welcher Text bildschirmfüllend erscheint.
public enum LargeType {
    /// Längere Texte werden gekürzt, die Schrift wäre sonst zu klein.
    public static let maxLength = 1500

    /// Rechenergebnis wie angezeigt, Text von Snippet, Verlauf und Wörterbuch, Kontakt mit Telefonnummern, sonst der Titel.
    /// Nie für Passwort-Treffer (auch nicht für Entsperr- und Statuszeilen).
    public static func text(for item: SearchItem, subject: ActionSubject?) -> String? {
        if item.kind == .password { return nil }
        switch item.action {
        case .password, .passwordUnlock: return nil
        default: break
        }
        let raw: String
        switch subject {
        case .password: return nil
        case .text(let t) where item.kind != .calculator: raw = t
        case .contact(let c): raw = ([c.title] + c.phones).joined(separator: "\n")
        default: raw = item.title
        }
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return nil }
        return t.count > maxLength ? String(t.prefix(maxLength)) + "…" : t
    }
}
