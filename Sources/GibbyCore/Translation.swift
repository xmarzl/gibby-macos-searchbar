import Foundation

/// Abschnitt einer gegliederten Wörterbuchantwort, z. B. „Verben“: jump, bounce, leap.
public struct TranslationSection: Sendable, Hashable {
    public let title: String
    public let items: [String]

    public init(title: String, items: [String]) {
        self.title = title
        self.items = items
    }

    /// Grenzen der Workflow-Ausgabe „Abschnitte (JSON)“.
    public static let maxBytes = 64 * 1024
    public static let maxSections = 20
    public static let maxItems = 50

    public enum ParseError: Error, Sendable, Hashable {
        case invalid, tooLarge, tooManySections, tooManyItems

        public var message: String {
            switch self {
            case .invalid: L10n.t("item.sections.invalid")
            case .tooLarge: L10n.t("item.sections.tooLarge", ["kb": String(TranslationSection.maxBytes / 1024)])
            case .tooManySections: L10n.t("item.sections.tooMany", ["count": String(TranslationSection.maxSections)])
            case .tooManyItems: L10n.t("item.sections.tooManyItems", ["count": String(TranslationSection.maxItems)])
            }
        }
    }

    /// Workflow-Ausgabe `{"sections":[{"title":"Verben","items":["jump","bounce"]}, …], "url":"https://…"}`.
    /// `url` ist optional (nur http/https, sonst ignoriert). Leere Einträge und Doppelte entfallen, Abschnitte ohne
    /// Einträge auch. Über 64 KB, mehr als 20 Abschnitte oder mehr als 50 Einträge je Abschnitt: Fehler.
    public static func parse(_ text: String) -> Result<(sections: [TranslationSection], url: String?), ParseError> {
        let data = Data(text.utf8)
        guard data.count <= maxBytes else { return .failure(.tooLarge) }
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let raw = root["sections"] as? [Any] else { return .failure(.invalid) }
        guard raw.count <= maxSections else { return .failure(.tooManySections) }
        var out: [TranslationSection] = []
        for s in raw {
            guard let d = s as? [String: Any], let title = d["title"] as? String, let list = d["items"] as? [Any] else {
                return .failure(.invalid)
            }
            guard list.count <= maxItems else { return .failure(.tooManyItems) }
            var items: [String] = []
            for i in list {
                guard let t = i as? String else { return .failure(.invalid) }
                let v = t.trimmingCharacters(in: .whitespacesAndNewlines)
                if !v.isEmpty, !items.contains(v) { items.append(v) }
            }
            if !items.isEmpty { out.append(TranslationSection(title: title.trimmingCharacters(in: .whitespacesAndNewlines), items: items)) }
        }
        let url = (root["url"] as? String).flatMap { u -> String? in
            let l = u.lowercased()
            return (l.hasPrefix("https://") || l.hasPrefix("http://")) && URL(string: u) != nil ? u : nil
        }
        return .success((out, url))
    }
}

/// Trefferzeile einer Wortart-Gruppe: `text` = Übersetzungen kommagetrennt (Titel, Return kopiert),
/// `items` einzeln für die Aktionsliste, `url` = Seite des Dienstes („Im Browser öffnen“).
public struct TranslationRow: Sendable, Hashable {
    public let text: String
    public let items: [String]
    public let url: String?

    public init(items: [String], url: String?) {
        self.text = items.joined(separator: ", ")
        self.items = items
        self.url = url
    }
}

/// Antwort eines Übersetzungsdienstes: ein übersetzter Text (DeepL) oder Abschnitte nach Wortart (Wörterbuchdienst).
public enum TranslationAnswer: Sendable, Hashable {
    case text(String, source: String, target: String)
    case sections([TranslationSection], url: String?)
}

/// Fehler eines Übersetzungsdienstes, nur zum Anzeigen (nie gespeichert).
public enum TranslationError: Error, Sendable, Hashable {
    case noKey, invalidKey, quota, rateLimited, network, tooLong, invalidResponse
    case server(Int)

    /// Verständliche Zeile in der Sprache der App.
    public func message(_ name: String) -> String {
        switch self {
        case .noKey: L10n.t("item.translate.noKey", ["name": name])
        case .invalidKey: L10n.t("item.translate.invalidKey", ["name": name])
        case .quota: L10n.t("item.translate.quota", ["name": name])
        case .rateLimited: L10n.t("item.translate.rateLimited", ["name": name])
        case .network: L10n.t("item.translate.network", ["name": name])
        case .tooLong: L10n.t("item.translate.tooLong", ["name": name])
        case .invalidResponse: L10n.t("item.translate.invalidResponse", ["name": name])
        case .server(let code): L10n.t("item.translate.server", ["name": name, "code": String(code)])
        }
    }

    /// Schlüssel fehlt oder ist ungültig: Enter öffnet die Einstellungen statt eines neuen Versuchs.
    public var needsSettings: Bool { self == .noKey || self == .invalidKey }
}

/// Übersetzungsdienst. `translate` blockiert (Netz), läuft nur auf der Übersetzungs-Queue der Suche, nie auf dem
/// Hauptthread, und bricht ab, sobald `isCancelled` true liefert. Speichert und protokolliert nichts.
public protocol TranslationProvider: Sendable {
    /// Feature- und Routen-ID, z. B. `deepl`.
    var id: String { get }
    /// Name in Untertiteln und Fehlerzeilen, z. B. „DeepL“.
    var title: String { get }
    func translate(_ text: String, target: String, isCancelled: @escaping @Sendable () -> Bool) -> Result<TranslationAnswer, TranslationError>
}

/// Eingabe nach dem Keyword, aufgelöst: Text und Zielsprache.
public struct TranslationRequest: Sendable, Hashable {
    public let provider: String
    public let text: String
    public let target: String
}

public enum Translation {
    /// Höchstens so viele Zeilen je Dienst.
    public static let maxRows = 10
    /// Mindestlänge des Texts (ohne Sprachpräfix).
    public static let minLength = 2
    public static let debounce: TimeInterval = 0.4

    /// Dienste mit Keyword, wenn eingeschaltet (Reihenfolge = Router). Nie das Keyword der Passwörter oder der
    /// Zwischenablage (auch wenn diese aus sind): solche Eingaben gehen nie an einen Dienst.
    static func keywords(_ cfg: GibbyConfig) -> [(id: String, keyword: String)] {
        let blocked = [cfg.passwords.keyword, cfg.clipboard.keyword].map { $0.lowercased() }
        var out: [(String, String)] = []
        if cfg.deepl.enabled, !cfg.deepl.keyword.isEmpty { out.append((DeepL.id, cfg.deepl.keyword)) }
        return out.filter { !blocked.contains($0.1.lowercased()) }
    }

    /// Text und Zielsprache zur Eingabe nach dem Keyword; nil unter `minLength` Zeichen.
    public static func request(_ provider: String, _ rest: String, _ cfg: GibbyConfig) -> TranslationRequest? {
        let (text, target) = provider == DeepL.id ? DeepL.parse(rest, defaultTarget: cfg.deepl.targetLanguage) : (rest, "")
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.count >= minLength else { return nil }
        return TranslationRequest(provider: provider, text: t, target: target)
    }

    /// Zeilen einer gegliederten Antwort in der Reihenfolge des Dienstes, höchstens `limit`:
    /// Titel = Einträge kommagetrennt, Untertitel = Gruppenname, Return kopiert den Titel.
    public static func sectionRows(_ sections: [TranslationSection], url: String?, idPrefix: String, limit: Int) -> [SearchItem] {
        sections.prefix(max(0, limit)).enumerated().map { i, s in
            let row = TranslationRow(items: s.items, url: url)
            return SearchItem(id: "\(idPrefix):\(i)", kind: .translation, title: row.text, subtitle: s.title, path: nil,
                              argument: row.text, action: .translation(row), icon: .symbol("translate"))
        }
    }
}
