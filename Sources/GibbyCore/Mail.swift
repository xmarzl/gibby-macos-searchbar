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

// MARK: Mail-Index: Diagnose und Reparatur (Einstellungen > Mail)

/// Mail-Ordner `~/Library/Mail/V<n>`: nur Dateinamen gezählt, nie Inhalte gelesen.
public struct MailFolder: Sendable, Equatable {
    /// Ordner `V<n>` (höchste Version); nil: Mail nicht eingerichtet.
    public var path: String?
    /// Kein Leserecht (Festplattenvollzugriff fehlt).
    public var denied: Bool
    /// Anzahl `.emlx`-Dateien; `more`: Grenze (Einträge oder Zeit) erreicht, also „mehr als `count`“.
    public var count: Int
    public var more: Bool
    /// Eine `.emlx`-Datei für die Stichprobe per `mdls` (nur ihr Inhaltstyp wird abgefragt).
    public var sample: String?

    public init(path: String? = nil, denied: Bool = false, count: Int = 0, more: Bool = false, sample: String? = nil) {
        self.path = path
        self.denied = denied
        self.count = count
        self.more = more
        self.sample = sample
    }
}

/// Indexierung des Datenträgers laut `mdutil -s`.
public enum SpotlightIndexing: Sendable, Equatable { case on, off, unknown }

/// Zustand des Mail-Index: nur Zahlen und Zustände.
public enum MailIndexHealth: Sendable, Equatable {
    case notSetUp
    case denied
    case spotlightOff(volume: String)
    case notIndexed(files: Int, more: Bool)
    case partial(indexed: Int, files: Int, more: Bool)
    case complete(Int)
    case unknown
}

/// Ergebnis von „Mail neu indexieren“.
public enum MailReindexResult: Sendable, Equatable {
    case done, timedOut, cancelled
    /// Rückgabecode und gekürzte Fehlermeldung (ohne Pfade, nur die erste Zeile).
    case failed(status: Int32, message: String)
}

/// Diagnose und Reparatur des Mail-Index. Alles blockierend: nur im Hintergrund aufrufen.
/// `mdutil`, `mdls` und `mdimport` laufen über `Run` (Tests: Fakes), ohne Shell, ohne Root.
public enum MailIndex {
    /// Programm, Argumente, Zeitlimit, Abbruch.
    public typealias Run = @Sendable (_ executable: String, _ arguments: [String], _ timeout: TimeInterval,
                                      _ isCancelled: () -> Bool) -> CommandRunner.Output
    public static let system: Run = { CommandRunner.run($0, $1, timeout: $2, maxOutput: 64 << 10, isCancelled: $3) }

    public static let mdutil = "/usr/bin/mdutil", mdls = "/usr/bin/mdls", mdimport = "/usr/bin/mdimport"
    /// Grenzen der Dateizählung.
    public static let scanLimit = 500_000
    public static let scanTimeout: TimeInterval = 5
    /// Zeitlimit für `mdutil -s` und `mdls`.
    static let probeTimeout: TimeInterval = 10
    /// Zeitlimit für `mdimport` (große Postfächer).
    public static let reindexTimeout: TimeInterval = 15 * 60

    /// Systemeinstellungen > Spotlight („Suchergebnisse“ und Knopf „Datenschutz der Suchfunktion …“ auf derselben Seite).
    /// Kennung = `CFBundleIdentifier` von /System/Library/ExtensionKit/Extensions/SpotlightPreferenceExtension.appex.
    /// Nicht die alte `com.apple.preference.spotlight`: die führen ab macOS 27 die Siri- und die Spotlight-Erweiterung
    /// beide als `legacyBundleIdentifier`, das System öffnet damit Siri. Kein Anker: die Seite hat keine Unterseiten.
    public static let settingsURL = "x-apple.systempreferences:com.apple.Spotlight-Settings.extension"

    /// Zählt `.emlx` unter `<home>/Library/Mail/V<n>` (höchstes n), nur Namen. Grenze `limit` Einträge oder `timeout`.
    public static func scan(home: String, limit: Int = scanLimit, timeout: TimeInterval = scanTimeout) -> MailFolder {
        let fm = FileManager.default
        let mail = (home as NSString).appendingPathComponent("Library/Mail")
        let names: [String]
        do { names = try fm.contentsOfDirectory(atPath: mail) } catch { return MailFolder(denied: isPermission(error)) }
        guard let v = names.compactMap({ $0.first == "V" ? Int($0.dropFirst()) : nil }).max() else { return MailFolder() }
        let root = (mail as NSString).appendingPathComponent("V\(v)")
        var denied = false
        do { _ = try fm.contentsOfDirectory(atPath: root) } catch { return MailFolder(path: root, denied: isPermission(error)) }
        guard let e = fm.enumerator(at: URL(fileURLWithPath: root), includingPropertiesForKeys: nil, options: [.skipsHiddenFiles],
                                    errorHandler: { _, error in if isPermission(error) { denied = true }; return true }) else {
            return MailFolder(path: root)
        }
        var out = MailFolder(path: root)
        let deadline = Date().addingTimeInterval(timeout)
        var visited = 0
        while let url = e.nextObject() as? URL {
            visited += 1
            if visited > limit || (visited % 1000 == 0 && Date() >= deadline) { out.more = true; break }
            guard url.lastPathComponent.hasSuffix(".emlx") else { continue }
            out.count += 1
            if out.sample == nil { out.sample = url.path }
        }
        out.denied = denied && out.count == 0
        return out
    }

    static func isPermission(_ error: Error) -> Bool {
        let e = error as NSError
        if e.domain == NSCocoaErrorDomain, e.code == NSFileReadNoPermissionError { return true }
        let posix = (e.domain == NSPOSIXErrorDomain ? e : e.userInfo[NSUnderlyingErrorKey] as? NSError)
        return posix?.domain == NSPOSIXErrorDomain && [Int(EPERM), Int(EACCES)].contains(posix?.code ?? 0)
    }

    /// Datenträger eines Pfads (z. B. `/System/Volumes/Data`), sonst `/`.
    public static func volume(of path: String) -> String {
        (try? URL(fileURLWithPath: path).resourceValues(forKeys: [.volumeURLKey]).volume?.path) ?? "/"
    }

    /// `mdutil -s <Datenträger>` (nur lesen).
    public static func spotlight(volume: String, run: Run = system) -> SpotlightIndexing {
        let r = run(mdutil, ["-s", volume], probeTimeout, { false })
        return r.status == 0 ? parseStatus(r.output) : .unknown
    }

    /// „Indexing enabled.“ = an; „… disabled.“ = aus; sonst unbekannt.
    public static func parseStatus(_ text: String) -> SpotlightIndexing {
        let t = text.lowercased()
        if t.contains("indexing enabled") { return .on }
        return t.contains("disabled") ? .off : .unknown
    }

    /// Stichprobe: Inhaltstyp einer emlx laut `mdls` (nur dieses Attribut). true: im Index, false: nicht, nil: unklar.
    public static func sampleIndexed(_ path: String, run: Run = system) -> Bool? {
        let r = run(mdls, ["-name", "kMDItemContentType", "-raw", path], probeTimeout, { false })
        guard r.status == 0 else { return nil }
        let value = r.output.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\0")))
        if value == MailSearch.contentType { return true }
        return value == "(null)" || value.isEmpty ? false : nil
    }

    /// Zustandsmaschine (rein): Recht, Dateizahl, Datenträger, Indexzahl (nil: unbekannt), Stichprobe.
    public static func health(folder: MailFolder, indexed: Int?, spotlight: SpotlightIndexing, authorized: Bool,
                              sampleIndexed: Bool? = nil, volume: String = "/") -> MailIndexHealth {
        guard authorized, !folder.denied else { return .denied }
        guard folder.path != nil, folder.count > 0 else { return .notSetUp }
        if spotlight == .off { return .spotlightOff(volume: volume) }
        let n = folder.count
        guard let indexed else { return sampleIndexed == false ? .notIndexed(files: n, more: folder.more) : .unknown }
        if indexed == 0 { return .notIndexed(files: n, more: folder.more) }
        return indexed >= n ? .complete(indexed) : .partial(indexed: indexed, files: n, more: folder.more)
    }

    /// Ganze Diagnose: ohne Recht nichts anfassen; dann Dateien zählen, `mdutil`, Indexzahl, bei unklarer Zahl `mdls`.
    public static func diagnose(home: String = NSHomeDirectory(), authorized: Bool, run: Run = system,
                                indexed: () -> Int? = { MailSearch.indexedCount() }) -> (health: MailIndexHealth, folder: String?) {
        guard authorized else { return (.denied, nil) }
        let folder = scan(home: home)
        guard let path = folder.path, !folder.denied, folder.count > 0 else {
            return (health(folder: folder, indexed: nil, spotlight: .unknown, authorized: true), folder.path)
        }
        let vol = volume(of: path)
        let state = spotlight(volume: vol, run: run)
        guard state != .off else { return (.spotlightOff(volume: vol), path) }
        let count = indexed()
        let sample = count == nil ? folder.sample.flatMap { sampleIndexed($0, run: run) } : nil
        return (health(folder: folder, indexed: count, spotlight: state, authorized: true, sampleIndexed: sample, volume: vol), path)
    }

    /// `mdimport -i <Mail-Ordner>` mit Benutzerrechten, Zeitlimit und Abbruch.
    public static func reindex(folder: String, run: Run = system, timeout: TimeInterval = reindexTimeout,
                               isCancelled: @escaping @Sendable () -> Bool = { false }) -> MailReindexResult {
        guard folder.hasPrefix("/") else { return .failed(status: -1, message: "") }
        let r = run(mdimport, ["-i", folder], timeout, isCancelled)
        if isCancelled() { return .cancelled }
        if r.timedOut { return .timedOut }
        return r.status == 0 ? .done : .failed(status: r.status, message: errorSummary(r.error))
    }

    /// Erste nichtleere Zeile, Wörter mit `/` (Pfade) durch „…“ ersetzt, höchstens `limit` Zeichen.
    public static func errorSummary(_ text: String, limit: Int = 120) -> String {
        let line = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty } ?? ""
        let clean = line.split(separator: " ").map { $0.contains("/") ? "…" : String($0) }.joined(separator: " ")
        return clean.count > limit ? String(clean.prefix(limit - 1)) + "…" : clean
    }

    /// Text der Diagnosezeile (Sprache der App).
    public static func text(_ h: MailIndexHealth) -> String {
        func num(_ n: Int) -> String { n.formatted(.number.locale(Locale(identifier: L10n.language))) }
        func files(_ n: Int, _ more: Bool) -> String { more ? L10n.t("mail.diag.more", ["count": num(n)]) : num(n) }
        return switch h {
        case .notSetUp: L10n.t("mail.diag.notSetUp")
        case .denied: L10n.t("mail.diag.denied")
        case .spotlightOff(let v): L10n.t("mail.diag.spotlightOff", ["volume": v])
        case .notIndexed(let n, let more): L10n.t("mail.diag.notIndexed", ["files": files(n, more)])
        case .partial(let i, let n, let more): L10n.t("mail.diag.partial", ["indexed": num(i), "files": files(n, more)])
        case .complete(let n): L10n.t("mail.diag.complete", ["count": num(n)])
        case .unknown: L10n.t("mail.diag.unknown")
        }
    }

    /// Text zum Ergebnis von „Mail neu indexieren“; nil bei Erfolg (dann zählt die neue Diagnose).
    public static func text(_ r: MailReindexResult) -> String? {
        switch r {
        case .done: nil
        case .timedOut: L10n.t("mail.reindex.timeout")
        case .cancelled: L10n.t("mail.reindex.cancelled")
        case .failed(let status, let message):
            L10n.t("mail.reindex.failed", ["code": String(status), "error": message.isEmpty ? "-" : message])
        }
    }
}
