import CoreServices
import Foundation

/// Mail aus Apple Mail, nur die Felder, die gibby anzeigt und für Aktionen braucht. Lebt nur im Speicher.
public struct MailMessage: Sendable, Hashable {
    public let path: String            // emlx-Datei
    public let subject: String
    public let senderName: String
    public let senderAddress: String
    public let date: Date?
    public let messageID: String       // Message-ID ohne spitze Klammern, leer wenn unbekannt

    public init(path: String, subject: String, senderName: String = "", senderAddress: String = "", date: Date? = nil,
                messageID: String = "") {
        self.path = path
        self.subject = subject
        self.senderName = senderName
        self.senderAddress = senderAddress
        self.date = date
        self.messageID = messageID
    }

    /// Anzeigename des Absenders: Name, sonst Adresse.
    public var sender: String { senderName.isEmpty ? senderAddress : senderName }

    /// Absender zum Kopieren: `Name <adresse>`, sonst was vorhanden ist.
    public var senderLine: String {
        senderName.isEmpty || senderAddress.isEmpty || senderName == senderAddress ? sender : "\(senderName) <\(senderAddress)>"
    }

    /// `message://%3C<id>%3E` öffnet die Mail in Apple Mail, nil ohne Message-ID.
    public var url: String? { Self.url(messageID: messageID) }

    /// Zeichen der Message-ID, die unverändert bleiben; alles andere (auch `%`, `/`, `?`, `#`, `<`, `>`) wird kodiert.
    static let idAllowed = CharacterSet(charactersIn:
        "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~!$&'()*+,;=:@")

    public static func url(messageID: String) -> String? {
        let id = bare(messageID)
        guard !id.isEmpty, let encoded = id.addingPercentEncoding(withAllowedCharacters: idAllowed) else { return nil }
        return "message://%3C" + encoded + "%3E"
    }

    /// Message-ID ohne Leerraum und ohne umschließende spitze Klammern.
    static func bare(_ messageID: String) -> String {
        let id = messageID.trimmingCharacters(in: .whitespacesAndNewlines)
        return id.hasPrefix("<") && id.hasSuffix(">") && id.count >= 2 ? String(id.dropFirst().dropLast()) : id
    }
}

/// Ergebnis einer Mail-Abfrage.
public enum MailLookup: Sendable, Equatable {
    case found([MailMessage])
    /// Keine passt, Spotlight kennt aber `indexed` Mails (nil: Zählung nicht rechtzeitig fertig).
    case noMatch(indexed: Int?)
    /// Spotlight liefert keine einzige Mail (Postfächer nicht indexiert, Spotlight für Mail aus oder nicht erreichbar).
    case notIndexed
    /// Zeitlimit: nicht gemerkt, gleiche Eingabe fragt erneut.
    case timedOut

    /// Kurzform der Tests und der alten Schnittstelle: Treffer, nil = Zeitlimit.
    public init(_ hits: [MailMessage]?) { self = hits.map { .found($0) } ?? .timedOut }

    /// Treffer, nil = Zeitlimit (`notIndexed`: leer).
    public var hits: [MailMessage]? {
        switch self {
        case .found(let h): h
        case .notIndexed, .noMatch: []
        case .timedOut: nil
        }
    }

    /// Nur ein echtes Ergebnis wird gemerkt; Zeitlimit und leerer Index nicht (das Recht oder der Index ändern sich).
    public var cacheable: Bool {
        switch self {
        case .found, .noMatch: true
        case .notIndexed, .timedOut: false
        }
    }
}

/// Was der Launcher nach `mail <text>` zeigt. nil (noch nicht geprüft): nichts.
public enum MailStatus: Sendable, Equatable {
    case searching
    /// Kein Festplattenvollzugriff für den laufenden Prozess.
    case denied
    case done(MailLookup)
}

/// Diagnose der Einstellungsseite: Mails im Spotlight-Index.
public enum MailIndexState: Sendable, Equatable {
    case denied, timedOut
    case count(Int)
}

/// Mail-Suche über den Spotlight-Index (Inhaltstyp `com.apple.mail.emlx`). Kein Lesen von ~/Library/Mail.
/// Ohne Festplattenvollzugriff liefert Spotlight keine Mails; die Engine fragt dann gar nicht erst.
public enum MailSearch {
    public static let contentType = "com.apple.mail.emlx"
    public static let appBundleID = "com.apple.mail"
    public static let limit = 20
    static let timeout: TimeInterval = 3

    static let subjectKey = "kMDItemSubject"
    static let authorsKey = "kMDItemAuthors"
    static let addressesKey = "kMDItemAuthorEmailAddresses"
    static let contentKey = "kMDItemTextContent"
    static let receivedKey = "com_apple_mail_dateReceived"
    static let createdKey = "kMDItemContentCreationDate"
    static let messageIDKey = "com_apple_mail_messageID"
    static let displayNameKey = "kMDItemDisplayName"

    /// Spotlight-Abfrage zur Eingabe: jedes Wort (UND) muss in Betreff, Absender-Name, Absender-Adresse oder Inhalt
    /// vorkommen, ohne Groß/Klein und Akzente. Betreff, Name, Inhalt per Wortanfang, Adresse als Teilstring
    /// (`anna@` soll passen). Ein Wort `*` passt auf jede Mail (`mail *`: neueste Mails, Probe ob Spotlight Mails liefert).
    /// nil ohne Wörter.
    public static func query(_ text: String) -> String? {
        let raw = text.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !raw.isEmpty else { return nil }
        let words = raw.filter { $0 != "*" }.map(FileSearch.escape)
        guard !words.isEmpty else { return allQuery }
        let terms = words.map { w in
            "(\(subjectKey) == \"\(w)*\"cdw || \(authorsKey) == \"\(w)*\"cdw || \(addressesKey) == \"*\(w)*\"cd"
                + " || \(contentKey) == \"\(w)*\"cdw)"
        }
        return "kMDItemContentType == \"\(contentType)\" && " + terms.joined(separator: " && ")
    }

    /// Treffer aus Spotlight-Attributen. Datum: Empfang, sonst Erstellung. Betreff fehlt: Anzeigename.
    public static func message(path: String, attributes a: [String: Any]) -> MailMessage {
        func text(_ key: String) -> String { ((a[key] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
        func first(_ key: String) -> String {
            ((a[key] as? [String])?.first { !$0.isEmpty } ?? (a[key] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let subject = text(subjectKey)
        return MailMessage(path: path, subject: subject.isEmpty ? text(displayNameKey) : subject,
                           senderName: first(authorsKey), senderAddress: first(addressesKey),
                           date: (a[receivedKey] as? Date) ?? (a[createdKey] as? Date), messageID: MailMessage.bare(text(messageIDKey)))
    }

    /// Abfrage nach allen Mails ohne Suchtext (nur zum Zählen, liest keine Attribute).
    static let allQuery = "kMDItemContentType == \"\(contentType)\""
    /// Zeitlimit der Zählung für die Einstellungen (große Postfächer brauchen länger als die Suche).
    public static let countTimeout: TimeInterval = 10

    /// Asynchrone MDQuery: der aufrufende (Hintergrund-)Thread treibt seinen Runloop, bis Spotlight fertig ist,
    /// die Zeit abläuft oder `isCancelled` greift. `max` > 0 begrenzt die Treffer. nil: Abfrage nicht gestartet.
    static func gather(_ q: String, sortBy: String? = nil, max: Int = 0, timeout: TimeInterval,
                       isCancelled: () -> Bool) -> (query: MDQuery, complete: Bool)? {
        guard let query = MDQueryCreate(kCFAllocatorDefault, q as CFString, nil, sortBy.map { [$0] as CFArray }) else { return nil }
        if let sortBy { MDQuerySetSortOptionFlagsForAttribute(query, sortBy as CFString, UInt32(kMDQueryReverseSortOrderFlag.rawValue)) }
        if max > 0 { MDQuerySetMaxCount(query, max) }
        guard MDQueryExecute(query, 0) else { return nil }
        let start = Date()
        while !MDQueryIsGatheringComplete(query), !isCancelled(), Date().timeIntervalSince(start) < timeout {
            CFRunLoopRunInMode(.defaultMode, 0.005, false)
        }
        let complete = MDQueryIsGatheringComplete(query)
        MDQueryStop(query)
        return (query, complete)
    }

    /// Neueste `limit` (Spotlight sortiert nach Empfangsdatum). Abbruch: `found([])`. Zeitlimit: `timedOut`
    /// (die Engine merkt es sich nicht). Kein Treffer: zählt alle Mails im Index (ohne Inhalte), 0 = `notIndexed`,
    /// sonst `noMatch` mit der Zahl.
    public static func lookup(_ text: String, limit: Int = limit, isCancelled: () -> Bool = { false }) -> MailLookup {
        guard limit > 0, let q = query(text) else { return .found([]) }
        guard let (query, complete) = gather(q, sortBy: receivedKey, timeout: timeout, isCancelled: isCancelled) else { return .notIndexed }
        if isCancelled() { return .found([]) }
        guard complete else { return .timedOut }
        let keys = [subjectKey, displayNameKey, authorsKey, addressesKey, receivedKey, createdKey, messageIDKey] as CFArray
        var out: [MailMessage] = []
        for i in 0..<MDQueryGetResultCount(query) where out.count < limit {
            guard let raw = MDQueryGetResultAtIndex(query, i) else { continue }
            let md = Unmanaged<MDItem>.fromOpaque(raw).takeUnretainedValue()
            guard let path = MDItemCopyAttribute(md, kMDItemPath) as? String else { continue }
            let attrs = (MDItemCopyAttributes(md, keys) as? [String: Any]) ?? [:]
            out.append(message(path: path, attributes: attrs))
        }
        guard out.isEmpty else { return .found(out) }
        let indexed = indexedCount(timeout: timeout, isCancelled: isCancelled)
        return indexed == 0 ? .notIndexed : .noMatch(indexed: indexed)
    }

    /// Anzahl der Mails im Spotlight-Index, nur gezählt (keine Attribute, keine Inhalte). `max` > 0: höchstens so viele.
    /// nil: Zeitlimit, Abbruch oder Spotlight nicht erreichbar.
    public static func indexedCount(max: Int = 0, timeout: TimeInterval = countTimeout,
                                    isCancelled: () -> Bool = { false }) -> Int? {
        guard let (query, complete) = gather(allQuery, max: max, timeout: timeout, isCancelled: isCancelled),
              complete, !isCancelled() else { return nil }
        return MDQueryGetResultCount(query)
    }

    /// Diagnose für die Einstellungen: ohne Recht keine Zählung. Läuft im Hintergrund.
    public static func indexState(authorized: Bool) -> MailIndexState {
        guard authorized else { return .denied }
        return indexedCount().map { .count($0) } ?? .timedOut
    }

    /// Text der Diagnosezeile (Sprache der App).
    public static func diagnosis(_ state: MailIndexState) -> String {
        switch state {
        case .denied: L10n.t("mail.diag.denied")
        case .timedOut: L10n.t("mail.diag.timeout")
        case .count(0): L10n.t("mail.diag.none")
        case .count(let n): L10n.t("mail.diag.count", ["count": n.formatted(.number.locale(Locale(identifier: L10n.language)))])
        }
    }

    /// Neueste zuerst; ohne Datum ans Ende.
    static func sorted(_ list: [MailMessage]) -> [MailMessage] {
        list.enumerated().sorted { a, b in
            let x = a.element.date ?? .distantPast, y = b.element.date ?? .distantPast
            return x != y ? x > y : a.offset < b.offset
        }.map(\.element)
    }
}
