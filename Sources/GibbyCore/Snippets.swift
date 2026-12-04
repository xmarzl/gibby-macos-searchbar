import Foundation

/// Snippets in `config.json` (`snippets.items`), nicht in einer eigenen Datei: gleiche atomare Speicherung,
/// Live-Reload bei Änderung von außen und Bindung an die Einstellungen wie alle anderen Listen, kein zweiter Store.
public struct SnippetsConfig: Codable, Sendable, Hashable {
    public var enabled = true
    public var keyword = "snip"
    public var items: [Snippet] = []

    public init(enabled: Bool = true, keyword: String = "snip", items: [Snippet] = []) {
        self.enabled = enabled
        self.keyword = keyword
        self.items = items
    }

    enum CodingKeys: String, CodingKey { case enabled, keyword, items }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.value(.enabled, true)
        keyword = try c.value(.keyword, "snip")
        items = try c.value(.items, [])
    }
}

/// Textbaustein. Leeres `keyword` = nur über `snip` erreichbar, leere `collection` = ohne Sammlung.
public struct Snippet: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var name: String
    public var keyword: String
    public var text: String
    public var collection: String

    public init(id: String = UUID().uuidString, name: String, keyword: String = "", text: String, collection: String = "") {
        self.id = id
        self.name = name
        self.keyword = keyword
        self.text = text
        self.collection = collection
    }

    enum CodingKeys: String, CodingKey { case id, name, keyword, text, collection }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.value(.name, "")
        id = try c.value(.id, UUID().uuidString)
        keyword = try c.value(.keyword, "")
        text = try c.value(.text, "")
        collection = try c.value(.collection, "")
    }

    /// Platzhalter: `{date}` `{time}` `{datetime}` `{clipboard}` `{cursor}`.
    public static let placeholders = ["{date}", "{time}", "{datetime}", "{clipboard}", "{cursor}"]

    /// Text mit eingesetzten Platzhaltern. `cursorLeft`: so oft Pfeil-links nach dem Einfügen, damit der Cursor
    /// an der ersten `{cursor}`-Stelle steht (Zeichen = Graphem-Cluster). Weitere `{cursor}` entfallen.
    public static func expand(_ text: String, now: Date = Date(), clipboard: String? = nil,
                              locale: Locale = .current) -> (text: String, cursorLeft: Int) {
        func format(_ date: DateFormatter.Style, _ time: DateFormatter.Style) -> String {
            let f = DateFormatter()
            f.locale = locale
            f.dateStyle = date
            f.timeStyle = time
            return f.string(from: now)
        }
        var out = text
        let dates: [(String, () -> String)] = [
            ("{datetime}", { format(.medium, .short) }), ("{date}", { format(.medium, .none) }), ("{time}", { format(.none, .short) }),
        ]
        for (key, value) in dates where out.contains(key) { out = out.replacingOccurrences(of: key, with: value()) }
        // Cursor vor der Zwischenablage auflösen: `{cursor}` im eingefügten Inhalt bleibt Text.
        var head = out, tail = ""
        if let r = out.range(of: "{cursor}") {
            head = String(out[..<r.lowerBound])
            tail = out[r.upperBound...].replacingOccurrences(of: "{cursor}", with: "")
        }
        let clip = clipboard ?? ""
        head = head.replacingOccurrences(of: "{clipboard}", with: clip)
        tail = tail.replacingOccurrences(of: "{clipboard}", with: clip)
        return (head + tail, tail.count)
    }

    /// Erste nicht leere Zeile, Leerraum zusammengefasst, höchstens `max` Zeichen.
    public static func preview(_ text: String, max: Int = 200) -> String {
        let line = text.prefix(max * 20).split(whereSeparator: \.isNewline).lazy
            .map { $0.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
            .first { !$0.isEmpty } ?? ""
        return line.count > max ? String(line.prefix(max)) + "…" : line
    }
}
