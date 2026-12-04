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

    /// Platzhalter: `{date}` `{time}` `{datetime}` `{clipboard}` `{cursor}`, dazu `{workflow:<keyword>}`.
    public static let placeholders = ["{date}", "{time}", "{datetime}", "{clipboard}", "{cursor}"]

    /// Text mit eingesetzten Platzhaltern, in einem Durchgang: eingesetzte Werte (Zwischenablage, Workflow-Ausgaben)
    /// werden nie weiter ausgewertet (Tiefe 1). `workflows`: Ausgabe je Keyword (klein), siehe `SnippetWorkflows.resolve`;
    /// fehlt eine, entfällt der Platzhalter. `cursorLeft`: so oft Pfeil-links nach dem Einfügen, damit der Cursor
    /// an der ersten `{cursor}`-Stelle steht (Zeichen = Graphem-Cluster). Weitere `{cursor}` entfallen.
    public static func expand(_ text: String, now: Date = Date(), clipboard: String? = nil, workflows: [String: String] = [:],
                              locale: Locale = .current) -> (text: String, cursorLeft: Int) {
        func format(_ date: DateFormatter.Style, _ time: DateFormatter.Style) -> String {
            let f = DateFormatter()
            f.locale = locale
            f.dateStyle = date
            f.timeStyle = time
            return f.string(from: now)
        }
        // Ausgabe bis zum ersten `{cursor}` in `head`, danach in `tail`
        var head = "", tail = "", cursor = false
        var i = text.startIndex
        while i < text.endIndex {
            if text[i] == "{", let close = text[i...].prefix(SnippetWorkflows.maxToken).firstIndex(of: "}") {
                let token = String(text[i...close])
                var value: String?
                switch token {
                case "{date}": value = format(.medium, .none)
                case "{time}": value = format(.none, .short)
                case "{datetime}": value = format(.medium, .short)
                case "{clipboard}": value = clipboard ?? ""
                case "{cursor}": value = ""; cursor = true
                default: value = SnippetWorkflows.keyword(token).map { workflows[$0] ?? "" }
                }
                if let value {
                    if cursor { tail += value } else { head += value }
                    i = text.index(after: close)
                    continue
                }
            }
            if cursor { tail.append(text[i]) } else { head.append(text[i]) }
            i = text.index(after: i)
        }
        return (head + tail, tail.count)
    }

    /// Fügt `token` an der Auswahl `selection` (UTF-16, wie im Textfeld) in `text` ein; eine Markierung wird ersetzt.
    /// Ergebnis: neuer Text und Cursor direkt hinter dem Eingefügten. Ungültige Auswahl gilt als Ende des Texts.
    public static func insert(_ token: String, into text: String, selection: NSRange) -> (text: String, selection: NSRange) {
        let ns = text as NSString
        var r = selection
        if r.location == NSNotFound || r.location > ns.length { r = NSRange(location: ns.length, length: 0) }
        r.length = min(max(0, r.length), ns.length - r.location)
        let out = ns.replacingCharacters(in: r, with: token)
        return (out, NSRange(location: r.location + (token as NSString).length, length: 0))
    }

    /// Erste nicht leere Zeile, Leerraum zusammengefasst, höchstens `max` Zeichen.
    public static func preview(_ text: String, max: Int = 200) -> String {
        let line = text.prefix(max * 20).split(whereSeparator: \.isNewline).lazy
            .map { $0.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
            .first { !$0.isEmpty } ?? ""
        return line.count > max ? String(line.prefix(max)) + "…" : line
    }
}

/// Platzhalter `{workflow:<keyword>}` in Snippets: beim Einfügen läuft der (aktivierte) Workflow, seine Ausgabe ohne
/// Zeilenumbruch am Ende ersetzt den Platzhalter. Tiefe 1: Ausgaben werden nicht weiter ausgewertet, ein Workflow startet
/// keine Snippets. Anzeige und Suche werten nie aus (Vorschau zeigt den Platzhalter).
public enum SnippetWorkflows {
    /// Zeitlimit (s) und Ausgabegrenze (Bytes) je Platzhalter, strenger als beim normalen Lauf.
    public static let maxSeconds = 5
    public static let maxOutput = 10 * 1024
    /// Höchstlänge eines Platzhalters samt Klammern.
    static let maxToken = 80
    static let prefix = "{workflow:"

    public struct Failure: Error, Sendable, Equatable {
        public let message: String

        public init(message: String) { self.message = message }
    }

    /// Platzhalter für ein Keyword.
    public static func token(_ keyword: String) -> String { prefix + keyword + "}" }

    /// Keyword (klein) aus `{workflow:<keyword>}`, sonst nil.
    static func keyword(_ token: String) -> String? {
        guard token.hasPrefix(prefix), token.hasSuffix("}"), token.count <= maxToken else { return nil }
        let kw = token.dropFirst(prefix.count).dropLast()
        guard !kw.isEmpty, !kw.contains(where: { $0.isWhitespace || $0 == "{" || $0 == "}" }) else { return nil }
        return kw.lowercased()
    }

    /// Keywords der Platzhalter in `text` (klein, ohne Doppelte, in Reihenfolge).
    public static func keywords(in text: String) -> [String] {
        var out: [String] = []
        var rest = text[...]
        while let r = rest.range(of: prefix) {
            let tail = rest[r.lowerBound...]
            if let close = tail.prefix(maxToken).firstIndex(of: "}"), let kw = keyword(String(tail[...close])) {
                if !out.contains(kw) { out.append(kw) }
                rest = rest[rest.index(after: close)...]
            } else {
                rest = rest[r.upperBound...]
            }
        }
        return out
    }

    /// Führt jeden genannten Workflow einmal aus und liefert seine Ausgabe je Keyword.
    /// Nur aktivierte Workflows bei eingeschalteter Funktion (`featureOn`); ein deaktivierter oder unbekannter ergibt einen
    /// Fehler, dann fügt der Aufrufer nichts ein. Eingabe: Zwischenablage beim Einfügen, „Eingabe in gibby“ und Markierung
    /// leer, keine. `run` startet das Skript (Zeitlimit höchstens `maxSeconds`, Ausgabe höchstens `maxOutput`), in Tests
    /// ein Fake. Blockiert, also nie auf dem Hauptthread aufrufen.
    public static func resolve(_ text: String, workflows: [Workflow], featureOn: Bool, clipboard: String?,
                               run: (Workflow, String?) -> WorkflowRun) -> Result<[String: String], Failure> {
        var outputs: [String: String] = [:]
        for kw in keywords(in: text) {
            guard featureOn, var w = workflows.first(where: { $0.enabled && $0.keyword.lowercased() == kw }) else {
                return .failure(Failure(message: L10n.t("item.snippet.workflowOff", ["keyword": kw])))
            }
            w.timeout = min(w.timeout, maxSeconds)
            let arg: String? = switch w.input {
            case .clipboard: clipboard ?? ""
            case .query, .selection: ""
            case .none: nil
            }
            let r = run(w, arg)
            var output = r.output
            while output.hasSuffix("\n") || output.hasSuffix("\r") { output.removeLast() }
            if r.status == .tooLarge || (r.status == .ok && output.utf8.count > maxOutput) {
                return .failure(Failure(message: L10n.t("item.snippet.workflowTooLarge", ["name": w.name, "kb": String(maxOutput / 1024)])))
            }
            guard r.status == .ok else {
                return .failure(Failure(message: r.failureText(w) ?? L10n.t("item.workflow.exit", ["code": String(r.exitCode)])))
            }
            outputs[kw] = output
        }
        return .success(outputs)
    }
}
