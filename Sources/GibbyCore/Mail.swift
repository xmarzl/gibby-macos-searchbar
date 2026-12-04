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
    /// (`anna@` soll passen). nil ohne Wörter.
    public static func query(_ text: String) -> String? {
        let words = text.split(whereSeparator: \.isWhitespace).map { FileSearch.escape(String($0)) }
        guard !words.isEmpty else { return nil }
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

    /// Neueste `limit` (Spotlight sortiert nach Empfangsdatum). Asynchrone MDQuery, der aufrufende (Hintergrund-)Thread treibt seinen Runloop,
    /// bis Spotlight fertig ist, die Zeit abläuft oder `isCancelled` greift. Fehler oder Abbruch: leere Liste.
    /// Zeitlimit: nil (unvollständig, die Engine merkt es sich nicht).
    public static func search(_ text: String, limit: Int = limit, isCancelled: () -> Bool = { false }) -> [MailMessage]? {
        guard limit > 0, let q = query(text),
              let query = MDQueryCreate(kCFAllocatorDefault, q as CFString, nil, [receivedKey] as CFArray) else { return [] }
        MDQuerySetSortOptionFlagsForAttribute(query, receivedKey as CFString, UInt32(kMDQueryReverseSortOrderFlag.rawValue))
        guard MDQueryExecute(query, 0) else { return [] }
        let start = Date()
        while !MDQueryIsGatheringComplete(query), !isCancelled(), Date().timeIntervalSince(start) < timeout {
            CFRunLoopRunInMode(.defaultMode, 0.005, false)
        }
        let complete = MDQueryIsGatheringComplete(query)
        MDQueryStop(query)
        if isCancelled() { return [] }
        guard complete else { return nil }
        let keys = [subjectKey, displayNameKey, authorsKey, addressesKey, receivedKey, createdKey, messageIDKey] as CFArray
        var out: [MailMessage] = []
        for i in 0..<MDQueryGetResultCount(query) where out.count < limit {
            guard let raw = MDQueryGetResultAtIndex(query, i) else { continue }
            let md = Unmanaged<MDItem>.fromOpaque(raw).takeUnretainedValue()
            guard let path = MDItemCopyAttribute(md, kMDItemPath) as? String else { continue }
            let attrs = (MDItemCopyAttributes(md, keys) as? [String: Any]) ?? [:]
            out.append(message(path: path, attributes: attrs))
        }
        return out
    }

    /// Neueste zuerst; ohne Datum ans Ende.
    static func sorted(_ list: [MailMessage]) -> [MailMessage] {
        list.enumerated().sorted { a, b in
            let x = a.element.date ?? .distantPast, y = b.element.date ?? .distantPast
            return x != y ? x > y : a.offset < b.offset
        }.map(\.element)
    }
}
