import Darwin
import Foundation

/// Mail aus Apple Mail, nur die Felder, die gibby anzeigt und für Aktionen braucht. Lebt nur im Speicher, nie mit Textkörper.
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

/// Ergebnis eines Suchlaufs.
public enum MailLookup: Sendable, Equatable {
    /// Suchlauf läuft noch: Treffer bis jetzt (neueste zuerst).
    case partial([MailMessage])
    /// Fertig: Treffer (höchstens das Limit). Leer nur ohne Suchwörter oder aus Tests.
    case found([MailMessage])
    /// Fertig, alle `scanned` Mails geprüft, keine passt.
    case noMatch(scanned: Int)
    /// Zeitbudget vorbei: Treffer bis dahin, `scanned` geprüfte Mails, `until` = Datum der ältesten geprüften Mail.
    case stopped([MailMessage], scanned: Int, until: Date?)
    /// Kein Ordner `~/Library/Mail/V<n>`.
    case noFolder
    /// Mail-Ordner nicht lesbar (Festplattenvollzugriff fehlt).
    case noAccess

    /// Kurzform der Tests: fertige Treffer; nil = unvollständig (Zeitbudget vorbei, nichts geprüft).
    public init(_ hits: [MailMessage]?) { self = hits.map { .found($0) } ?? .stopped([], scanned: 0, until: nil) }

    public var hits: [MailMessage] {
        switch self {
        case .partial(let h), .found(let h), .stopped(let h, _, _): h
        case .noMatch, .noFolder, .noAccess: []
        }
    }

    /// Nur ein vollständiges Ergebnis gilt für dieselbe Eingabe weiter; alles andere sucht beim nächsten Mal neu.
    public var cacheable: Bool {
        switch self {
        case .found, .noMatch: true
        case .partial, .stopped, .noFolder, .noAccess: false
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

// MARK: Mail-Ordner

/// Mail-Ordner `~/Library/Mail/V<n>`: nur Dateinamen gezählt, nie Inhalte gelesen.
public struct MailFolder: Sendable, Equatable {
    /// Ordner `V<n>` (höchste Version); nil: Mail nicht eingerichtet.
    public var path: String?
    /// Kein Leserecht (Festplattenvollzugriff fehlt).
    public var denied: Bool
    /// Anzahl `.emlx`-Dateien; `more`: Grenze (Einträge oder Zeit) erreicht, also „mehr als `count`“.
    public var count: Int
    public var more: Bool

    public init(path: String? = nil, denied: Bool = false, count: Int = 0, more: Bool = false) {
        self.path = path
        self.denied = denied
        self.count = count
        self.more = more
    }
}

/// Dateien von Apple Mail: Ordner finden und durchgehen. Nur lesen, nie schreiben.
public enum MailIndex {
    /// Grenzen der Dateizählung (Einstellungen).
    public static let scanLimit = 500_000
    public static let scanTimeout: TimeInterval = 5

    /// `<home>/Library/Mail/V<n>` (höchstes n). path nil: nicht da; denied: kein Leserecht.
    static func root(home: String) -> (path: String?, denied: Bool) {
        let fm = FileManager.default
        let mail = (home as NSString).appendingPathComponent("Library/Mail")
        let names: [String]
        do { names = try fm.contentsOfDirectory(atPath: mail) } catch { return (nil, isPermission(error)) }
        guard let v = names.compactMap({ $0.first == "V" ? Int($0.dropFirst()) : nil }).max() else { return (nil, false) }
        let root = (mail as NSString).appendingPathComponent("V\(v)")
        do { _ = try fm.contentsOfDirectory(atPath: root) } catch { return (root, isPermission(error)) }
        return (root, false)
    }

    /// Zählt `.emlx` unter `<home>/Library/Mail/V<n>` (höchstes n), nur Namen. Grenze `limit` Einträge oder `timeout`.
    public static func scan(home: String, limit: Int = scanLimit, timeout: TimeInterval = scanTimeout) -> MailFolder {
        let (path, denied) = root(home: home)
        guard let path, !denied else { return MailFolder(path: path, denied: denied) }
        var out = MailFolder(path: path)
        let deadline = Date().addingTimeInterval(timeout)
        let r = walk(path, limit: limit, stop: { Date() >= deadline }) { _, _ in out.count += 1 }
        out.more = r.more
        out.denied = r.denied && out.count == 0
        return out
    }

    /// Geht `root` physisch durch (fts, Symlinks werden nie verfolgt), ohne versteckte Einträge, und meldet jede
    /// reguläre Datei `*.emlx` (auch `*.partial.emlx`, nicht `*.emlxpart`) mit Änderungszeit. Grenzen: `limit`
    /// Einträge, `stop` (alle 512 Einträge gefragt). `denied`: ein Ordner war nicht lesbar.
    static func walk(_ root: String, limit: Int, stop: () -> Bool, file: (_ path: String, _ mtime: Int) -> Void)
        -> (more: Bool, denied: Bool) {
        guard let dup = strdup(root) else { return (false, false) }
        defer { free(dup) }
        var paths: [UnsafeMutablePointer<CChar>?] = [dup, nil]
        guard let fts = fts_open(&paths, FTS_PHYSICAL | FTS_NOCHDIR, nil) else { return (false, false) }
        defer { fts_close(fts) }
        var visited = 0, more = false, denied = false
        while let e = fts_read(fts) {
            let info = Int32(e.pointee.fts_info)
            if info == FTS_DP { continue }
            visited += 1
            if visited > limit || (visited % 512 == 0 && stop()) { more = true; break }
            let name = e.pointee.fts_path + Int(e.pointee.fts_pathlen) - Int(e.pointee.fts_namelen)
            if e.pointee.fts_level > 0, name.pointee == 0x2E {          // versteckt: „.“ am Namensanfang
                if info == FTS_D { fts_set(fts, e, FTS_SKIP) }
                continue
            }
            switch info {
            case FTS_F:
                let path = String(cString: e.pointee.fts_path)
                if path.hasSuffix(".emlx") { file(path, Int(e.pointee.fts_statp.pointee.st_mtimespec.tv_sec)) }
            case FTS_DNR, FTS_ERR:
                if [EPERM, EACCES].contains(e.pointee.fts_errno) { denied = true }
            default: break
            }
        }
        return (more, denied)
    }

    static func isPermission(_ error: Error) -> Bool {
        let e = error as NSError
        if e.domain == NSCocoaErrorDomain, e.code == NSFileReadNoPermissionError { return true }
        let posix = (e.domain == NSPOSIXErrorDomain ? e : e.userInfo[NSUnderlyingErrorKey] as? NSError)
        return posix?.domain == NSPOSIXErrorDomain && [Int(EPERM), Int(EACCES)].contains(posix?.code ?? 0)
    }

    /// Liest höchstens `max` Bytes: nie über einen Symlink (O_NOFOLLOW), nur reguläre Dateien, echter Pfad (F_GETPATH)
    /// unter `realRoot`. nil: nicht lesbar oder außerhalb.
    static func read(_ path: String, realRoot: String, max: Int) -> [UInt8]? {
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG else { return nil }
        var real = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard fcntl(fd, F_GETPATH, &real) != -1, real.withUnsafeBufferPointer({ String(cString: $0.baseAddress!) }).hasPrefix(realRoot + "/")
        else { return nil }
        let n = Swift.min(max, Int(st.st_size))
        var out = [UInt8](repeating: 0, count: n)
        var got = 0
        while got < n {
            let r = out.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress! + got, n - got) }
            if r <= 0 { break }
            got += r
        }
        if got < n { out.removeLast(n - got) }
        return out
    }
}

// MARK: Suche

/// Mail-Suche direkt in den Dateien von Apple Mail (`~/Library/Mail/V<n>/**/*.emlx`), unabhängig von Spotlight.
/// Je Suchlauf: Dateien auflisten, Kopfzeilen lesen, nach Datum sortieren, der Reihe nach prüfen. Nichts wird kopiert,
/// gespeichert, gecacht oder geloggt; Dateiliste und Kopfdaten leben nur im laufenden Suchlauf.
public enum MailSearch {
    public static let appBundleID = "com.apple.mail"
    /// Standards für `MailConfig` (Einstellungen > Mail): Trefferlimit und Zeitbudget je Suchlauf (Auflisten, Kopfzeilen,
    /// Textkörper). Ganze Sekunden, weil das Zahlfeld der Einstellungen keine Nachkommastellen kennt.
    public static let limit = 20
    public static let budget: TimeInterval = 3
    /// Kopfzeilen: höchstens so viele Bytes je Datei; Textkörper: höchstens so viele Bytes je Datei.
    public static let headerBytes = 32 << 10
    public static let bodyBytes = 512 << 10
    /// Höchstens so viele Einträge im Mail-Ordner werden angesehen.
    static let fileLimit = 500_000

    /// Suchwörter: an Leerraum getrennt, ohne Groß/Klein und Akzente (`MailParse.fold`).
    public static func words(_ text: String) -> [String] {
        text.split(whereSeparator: \.isWhitespace).map { MailParse.fold(String($0)) }.filter { !$0.isEmpty }
    }

    /// Suchlauf mit Trefferlimit und Zeitbudget aus den Einstellungen.
    public static func lookup(_ text: String, config: MailConfig, home: String = NSHomeDirectory(),
                              clock: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
                              isCancelled: () -> Bool = { false }, progress: ([MailMessage]) -> Void = { _ in }) -> MailLookup {
        lookup(text, limit: config.limit, home: home, budget: config.budget, clock: clock, isCancelled: isCancelled, progress: progress)
    }

    /// Ein Suchlauf. Jedes Wort (UND) muss als Teilstring in Betreff, Absender (Name, Adresse) oder Textkörper stehen.
    /// Neueste zuerst; Ende bei `limit` Treffern, nach `budget` Sekunden (laut `clock`) oder bei `isCancelled`
    /// (dann `found([])`). `progress` bekommt nach jedem Block mit neuen Treffern die Treffer bis dahin.
    /// Läuft blockierend: nur im Hintergrund aufrufen.
    public static func lookup(_ text: String, limit: Int = limit, home: String = NSHomeDirectory(), budget: TimeInterval = budget,
                              clock: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
                              isCancelled: () -> Bool = { false }, progress: ([MailMessage]) -> Void = { _ in }) -> MailLookup {
        let words = words(text)
        guard limit > 0, !words.isEmpty else { return .found([]) }
        let start = clock()
        func over() -> Bool { clock() - start >= budget }
        let (folder, denied) = MailIndex.root(home: home)
        guard let folder, !denied else { return denied ? .noAccess : .noFolder }
        guard let resolved = realpath(folder, nil) else { return .noAccess }
        let realRoot = String(cString: resolved)
        free(resolved)

        // a) Auflisten (nur Metadaten), neueste Dateien zuerst; Kopfzeilen parallel in Blöcken
        var files: [(path: String, mtime: Int)] = []
        let listed = MailIndex.walk(folder, limit: fileLimit, stop: { isCancelled() || over() }) { files.append(($0, $1)) }
        if isCancelled() { return .found([]) }
        if listed.denied && files.isEmpty { return .noAccess }
        var cut = listed.more
        files.sort { $0.mtime > $1.mtime }
        var heads: [MailMessage] = []
        heads.reserveCapacity(files.count)
        var i = 0
        while i < files.count {
            if isCancelled() { return .found([]) }
            if over() { cut = true; break }
            let block = files[i..<Swift.min(i + 512, files.count)]
            heads += parallel(block.count) { k in
                let f = block[block.startIndex + k]
                return MailIndex.read(f.path, realRoot: realRoot, max: headerBytes).flatMap { MailParse.header($0, path: f.path) }
            }.compactMap { $0 }
            i += block.count
        }
        files = []

        // b) nach Datum, der Reihe nach prüfen; Textkörper nur, wenn die Kopfzeilen nicht alle Wörter haben
        let sorted = sorted(heads)
        heads = []
        let size = Swift.min(64, Swift.max(8, ProcessInfo.processInfo.activeProcessorCount * 4))
        var hits: [MailMessage] = [], scanned = 0, until: Date?
        var j = 0
        while j < sorted.count {
            if isCancelled() { return .found([]) }
            if over() { return .stopped(hits, scanned: scanned, until: until) }
            let block = sorted[j..<Swift.min(j + size, sorted.count)]
            let ok = parallel(block.count) { k -> Bool in
                let m = block[block.startIndex + k]
                let head = MailParse.fold(m.subject + "\n" + m.senderName + "\n" + m.senderAddress)
                let rest = words.filter { !head.contains($0) }
                guard !rest.isEmpty else { return true }
                guard let raw = MailIndex.read(m.path, realRoot: realRoot, max: bodyBytes),
                      let msg = MailParse.emlxMessage(raw) else { return false }
                let body = MailParse.fold(MailParse.bodyText(msg))
                return rest.allSatisfy { body.contains($0) }
            }
            let before = hits.count
            for (k, m) in block.enumerated() {
                scanned += 1
                until = m.date
                guard ok[k] == true else { continue }
                hits.append(m)
                if hits.count >= limit { progress(hits); return .found(hits) }
            }
            if hits.count > before { progress(hits) }
            j += block.count
        }
        if cut { return .stopped(hits, scanned: scanned, until: until) }
        return hits.isEmpty ? .noMatch(scanned: scanned) : .found(hits)
    }

    /// `work(k)` für k in 0..<n parallel (höchstens so viele gleichzeitig wie Kerne), Ergebnisse in Reihenfolge.
    static func parallel<T: Sendable>(_ n: Int, _ work: @Sendable (Int) -> T?) -> [T?] {
        let out = UnsafeMutableBufferPointer<T?>.allocate(capacity: n)
        out.initialize(repeating: nil)
        defer { out.deinitialize(); out.deallocate() }
        nonisolated(unsafe) let slots = out   // jede Iteration schreibt nur ihren eigenen Platz
        DispatchQueue.concurrentPerform(iterations: n) { slots[$0] = work($0) }
        return Array(out)
    }

    /// Neueste zuerst; ohne Datum ans Ende.
    static func sorted(_ list: [MailMessage]) -> [MailMessage] {
        list.enumerated().sorted { a, b in
            let x = a.element.date ?? .distantPast, y = b.element.date ?? .distantPast
            return x != y ? x > y : a.offset < b.offset
        }.map(\.element)
    }
}

// MARK: Parser

/// emlx und RFC 822/2045/2047, nur so weit, wie die Suche es braucht. Rein, ohne Ein- und Ausgabe.
public enum MailParse {
    /// Text zum Vergleichen: ohne Groß/Klein, Akzente und Breite (`Grüße` -> `grusse`, `Straße` -> `strasse`).
    public static func fold(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }

    /// emlx: erste Zeile = Byteanzahl der Nachricht, danach die Nachricht, dahinter ein Plist-Trailer (ignoriert).
    /// Abgeschnittene Datei: so viel wie da ist. nil: erste Zeile ist keine Zahl.
    public static func emlxMessage(_ b: [UInt8]) -> ArraySlice<UInt8>? {
        guard let nl = b.prefix(32).firstIndex(of: 10),
              let n = Int(String(decoding: b[..<nl], as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)),
              n >= 0 else { return nil }
        return b[(nl + 1)..<Swift.min(b.count, nl + 1 + n)]
    }

    /// Kopfdaten einer emlx-Datei (Betreff, Absender, Datum, Message-ID). nil: kein emlx.
    public static func header(_ raw: [UInt8], path: String) -> MailMessage? {
        guard let msg = emlxMessage(raw) else { return nil }
        let h = headers(latin1(msg[..<(bodyStart(msg) ?? msg.endIndex)]))
        let from = sender(value(h["from"] ?? ""))
        return MailMessage(path: path, subject: value(h["subject"] ?? ""), senderName: from.name, senderAddress: from.address,
                           date: h["date"].flatMap(date), messageID: messageID(h["message-id"] ?? ""))
    }

    /// Index nach der Leerzeile, die Kopf und Körper trennt.
    static func bodyStart(_ b: ArraySlice<UInt8>) -> Int? {
        var i = b.startIndex
        if b.first == 10 { return i + 1 }
        while i < b.endIndex - 1 {
            if b[i] == 10 {
                if b[i + 1] == 10 { return i + 2 }
                if b[i + 1] == 13, i + 2 < b.endIndex, b[i + 2] == 10 { return i + 3 }
            }
            i += 1
        }
        return nil
    }

    /// Bytes 1:1 als Zeichen (ISO 8859-1): verlustfrei, für die Struktur (Kopfzeilen, Grenzen).
    static func latin1<C: Collection>(_ b: C) -> String where C.Element == UInt8 {
        String(bytes: b, encoding: .isoLatin1) ?? ""
    }

    static func bytes(_ latin1: String) -> [UInt8] { [UInt8](latin1.data(using: .isoLatin1) ?? Data()) }

    /// Kopfzeilen: entfaltet (Folgezeilen mit Leerraum gehören zur vorigen), Name klein, erster Eintrag je Name gilt.
    public static func headers(_ text: String) -> [String: String] {
        var out: [String: String] = [:]
        var name: String?, value = ""
        func flush() { if let name, out[name] == nil { out[name] = value } }
        // „\r\n“ ist in Swift ein Zeichen: an jedem Zeilenende trennen
        for line in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            if line.isEmpty { break }
            if line.first == " " || line.first == "\t" {
                if name != nil { value += line }
                continue
            }
            flush()
            guard let colon = line.firstIndex(of: ":") else { name = nil; continue }
            name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            value = String(line[line.index(after: colon)...])
        }
        flush()
        return out
    }

    /// Wert einer Kopfzeile (Latin-1 gelesen): 8-Bit-Text als UTF-8 (sonst Windows-1252), Encoded Words dekodiert,
    /// Leerraum zusammengefasst.
    public static func value(_ raw: String) -> String {
        let text = string(bytes(raw), charset: nil)
        return decodeWords(text).split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// RFC 2047: `=?charset?B|Q?text?=`; Leerraum zwischen zwei Encoded Words entfällt.
    public static func decodeWords(_ s: String) -> String {
        var out = "", rest = Substring(s), lastWasWord = false
        while let r = rest.range(of: "=?") {
            let before = rest[..<r.lowerBound]
            if let (text, end) = encodedWord(rest[r.lowerBound...]) {
                if !(lastWasWord && before.allSatisfy(\.isWhitespace)) { out += before }
                out += text
                rest = rest[end...]
                lastWasWord = true
            } else {
                out += rest[..<r.upperBound]
                rest = rest[r.upperBound...]
                lastWasWord = false
            }
        }
        return out + rest
    }

    /// Ein Encoded Word am Anfang von `s` (beginnt mit `=?`): Text und Ende.
    static func encodedWord(_ s: Substring) -> (String, Substring.Index)? {
        let parts = s.dropFirst(2)
        guard let q1 = parts.firstIndex(of: "?") else { return nil }
        let charset = parts[..<q1]
        let afterCharset = parts[parts.index(after: q1)...]
        guard !charset.isEmpty, charset.count < 40, !charset.contains(where: \.isWhitespace),
              afterCharset.count >= 2, let mode = afterCharset.first?.uppercased(), mode == "B" || mode == "Q",
              afterCharset[afterCharset.index(after: afterCharset.startIndex)] == "?" else { return nil }
        let payload = afterCharset.dropFirst(2)
        guard let end = payload.range(of: "?="), !payload[..<end.lowerBound].contains(where: \.isWhitespace) else { return nil }
        let data = payload[..<end.lowerBound]
        let raw: [UInt8]
        if mode == "B" {
            raw = base64(Array(data.utf8))
        } else {
            raw = quotedPrintable(Array(data.utf8.map { $0 == UInt8(ascii: "_") ? UInt8(ascii: " ") : $0 }), soft: false)
        }
        let name = charset.split(separator: "*").first.map(String.init) ?? String(charset)
        return (string(raw, charset: name), end.upperBound)
    }

    /// Bytes in Text: angegebener Zeichensatz (IANA-Name), sonst UTF-8; was nicht passt, als Windows-1252.
    public static func string(_ b: [UInt8], charset: String?) -> String {
        let name = (charset ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "\"' ")).lowercased()
        if !name.isEmpty, !["utf-8", "utf8", "us-ascii", "ascii"].contains(name) {
            let cf = CFStringConvertIANACharSetNameToEncoding(name as CFString)
            if cf != kCFStringEncodingInvalidId,
               let s = String(bytes: b, encoding: String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cf))) {
                return s
            }
        }
        return String(bytes: b, encoding: .utf8) ?? String(bytes: b, encoding: .windowsCP1252) ?? latin1(b)
    }

    /// Base64 ohne Zeilenumbrüche und fremde Zeichen; fehlendes Padding wird ergänzt, ein Rest ohne ganze Gruppe entfällt.
    static func base64(_ b: [UInt8]) -> [UInt8] {
        var clean = b.filter { ($0 >= 65 && $0 <= 90) || ($0 >= 97 && $0 <= 122) || ($0 >= 48 && $0 <= 57) || $0 == 43 || $0 == 47 }
        clean.removeLast(clean.count % 4 == 1 ? 1 : 0)
        while clean.count % 4 != 0 { clean.append(61) }
        return Data(base64Encoded: Data(clean)).map { [UInt8]($0) } ?? []
    }

    /// Quoted-Printable: `=XX` als Byte, `=` am Zeilenende (weicher Umbruch) entfällt.
    static func quotedPrintable(_ b: [UInt8], soft: Bool = true) -> [UInt8] {
        func hex(_ c: UInt8) -> UInt8? {
            switch c {
            case 48...57: c - 48
            case 65...70: c - 55
            case 97...102: c - 87
            default: nil
            }
        }
        var out: [UInt8] = []
        out.reserveCapacity(b.count)
        var i = 0
        while i < b.count {
            let c = b[i]
            if c == 61 {
                if soft, i + 1 < b.count, b[i + 1] == 10 { i += 2; continue }
                if soft, i + 2 < b.count, b[i + 1] == 13, b[i + 2] == 10 { i += 3; continue }
                if i + 2 < b.count, let h = hex(b[i + 1]), let l = hex(b[i + 2]) { out.append(h << 4 | l); i += 3; continue }
            }
            out.append(c)
            i += 1
        }
        return out
    }

    /// Absender: `Name <adresse>`, `adresse (Name)` oder nur Adresse; der erste von mehreren.
    public static func sender(_ v: String) -> (name: String, address: String) {
        let trim = CharacterSet.whitespaces.union(CharacterSet(charactersIn: "\"'"))
        if let lt = v.firstIndex(of: "<"), let gt = v[lt...].firstIndex(of: ">") {
            let name = v[..<lt].replacingOccurrences(of: "\\\"", with: "\"").trimmingCharacters(in: trim)
            return (name, v[v.index(after: lt)..<gt].trimmingCharacters(in: .whitespaces))
        }
        let first = v.split(separator: ",").first.map(String.init) ?? v
        if let open = first.firstIndex(of: "("), let close = first.lastIndex(of: ")"), open < close {
            return (first[first.index(after: open)..<close].trimmingCharacters(in: trim),
                    first[..<open].trimmingCharacters(in: .whitespaces))
        }
        return ("", first.trimmingCharacters(in: .whitespaces))
    }

    /// Message-ID ohne spitze Klammern (erste `<…>`), sonst der getrimmte Wert.
    public static func messageID(_ v: String) -> String {
        if let lt = v.firstIndex(of: "<"), let gt = v[lt...].firstIndex(of: ">") {
            return v[v.index(after: lt)..<gt].trimmingCharacters(in: .whitespaces)
        }
        return v.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static let months = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]
    static let zones: [String: Int] = ["UT": 0, "UTC": 0, "GMT": 0, "Z": 0, "EST": -5, "EDT": -4, "CST": -6, "CDT": -5,
                                       "MST": -7, "MDT": -6, "PST": -8, "PDT": -7]

    /// RFC 2822 (auch zweistellige Jahre, Zonennamen, Kommentare, asctime-Reihenfolge). nil: nicht lesbar.
    public static func date(_ raw: String) -> Date? {
        var s = raw
        while let open = s.firstIndex(of: "("), let close = s[open...].firstIndex(of: ")") { s.removeSubrange(open...close) }
        var day: Int?, month: Int?, year: Int?, time: [Int]?, offset = 0
        for t in s.split(whereSeparator: { $0.isWhitespace || $0 == "," }).map(String.init) {
            if time == nil, t.contains(":") {
                let p = t.split(separator: ":").map { Int($0) }
                guard p.count >= 2, p.count <= 3, p.allSatisfy({ $0 != nil }) else { return nil }
                time = p.map { $0! } + (p.count == 2 ? [0] : [])
            } else if let n = Int(t), t.first?.isNumber == true {
                if day == nil { day = n } else if year == nil { year = n }
            } else if (t.first == "+" || t.first == "-"), t.count == 5, let v = Int(t.dropFirst()) {
                offset = (t.first == "-" ? -1 : 1) * (v / 100 * 3600 + v % 100 * 60)
            } else if month == nil, t.count >= 3, let m = months.firstIndex(of: t.prefix(3).lowercased()) {
                month = m + 1
            } else if let z = zones[t.uppercased()] {
                offset = z * 3600
            }
        }
        guard let d = day, let m = month, var y = year, let tm = time, (1...31).contains(d), tm[0] < 24, tm[1] < 60, tm[2] <= 60
        else { return nil }
        if y < 50 { y += 2000 } else if y < 1000 { y += 1900 }
        // Tage seit 1970-01-01 (proleptisch gregorianisch)
        let yy = m <= 2 ? y - 1 : y
        let era = (yy >= 0 ? yy : yy - 399) / 400
        let yoe = yy - era * 400
        let doy = (153 * (m > 2 ? m - 3 : m + 9) + 2) / 5 + d - 1
        let days = era * 146_097 + yoe * 365 + yoe / 4 - yoe / 100 + doy - 719_468
        return Date(timeIntervalSince1970: TimeInterval(days * 86400 + tm[0] * 3600 + tm[1] * 60 + tm[2] - offset))
    }

    // MARK: Textkörper

    /// Lesbarer Text der Nachricht: text/plain bevorzugt, sonst text/html grob als Text. Anhänge und Binärteile
    /// werden übersprungen, Transfer-Kodierung und Zeichensatz dekodiert.
    public static func bodyText(_ msg: ArraySlice<UInt8>) -> String {
        var plain: [String] = [], html: [String] = []
        entity(latin1(msg).replacingOccurrences(of: "\r\n", with: "\n"), depth: 0, plain: &plain, html: &html)
        return plain.isEmpty ? html.map(htmlText).joined(separator: "\n") : plain.joined(separator: "\n")
    }

    /// Ein MIME-Teil (Kopf, Leerzeile, Körper; Latin-1-Text).
    static func entity(_ s: String, depth: Int, plain: inout [String], html: inout [String]) {
        guard depth < 8 else { return }
        let split = s.hasPrefix("\n") ? s.startIndex..<s.index(after: s.startIndex) : s.range(of: "\n\n")
        let h = headers(split.map { String(s[..<$0.lowerBound]) } ?? s)
        let body = split.map { s[$0.upperBound...] } ?? ""
        let (type, params) = contentType(h["content-type"] ?? "")
        if (h["content-disposition"] ?? "").trimmingCharacters(in: .whitespaces).lowercased().hasPrefix("attachment") { return }
        if type.hasPrefix("multipart/") {
            guard let boundary = params["boundary"], !boundary.isEmpty else { return }
            for part in body.components(separatedBy: "--" + boundary).dropFirst() {
                if part.hasPrefix("--") { break }
                guard let nl = part.firstIndex(of: "\n") else { continue }
                entity(String(part[part.index(after: nl)...]), depth: depth + 1, plain: &plain, html: &html)
            }
            return
        }
        if type == "message/rfc822" { entity(String(body), depth: depth + 1, plain: &plain, html: &html); return }
        guard type == "text/plain" || type == "text/html" else { return }
        var raw = bytes(String(body))
        switch (h["content-transfer-encoding"] ?? "").trimmingCharacters(in: .whitespaces).lowercased() {
        case "quoted-printable": raw = quotedPrintable(raw)
        case "base64": raw = base64(raw)
        default: break
        }
        let text = string(raw, charset: params["charset"])
        if type == "text/plain" { plain.append(text) } else { html.append(text) }
    }

    /// `type/subtype; key=value; …` -> Typ klein (Standard text/plain), Parameter mit kleinen Namen ohne Anführungszeichen.
    static func contentType(_ v: String) -> (String, [String: String]) {
        let parts = v.split(separator: ";")
        let type = parts.first?.trimmingCharacters(in: .whitespaces).lowercased() ?? ""
        var params: [String: String] = [:]
        for p in parts.dropFirst() {
            guard let eq = p.firstIndex(of: "=") else { continue }
            let key = p[..<eq].trimmingCharacters(in: .whitespaces).lowercased()
            params[key] = p[p.index(after: eq)...].trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "\"")))
        }
        return (type.isEmpty ? "text/plain" : type, params)
    }

    static let entities: [String: String] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": " ", "auml": "ä", "ouml": "ö", "uuml": "ü",
        "Auml": "Ä", "Ouml": "Ö", "Uuml": "Ü", "szlig": "ß", "eacute": "é", "egrave": "è", "agrave": "à", "ccedil": "ç",
        "euro": "€", "hellip": "…", "ndash": "–", "mdash": "—", "laquo": "«", "raquo": "»", "bdquo": "„", "ldquo": "“",
        "rdquo": "”", "lsquo": "‘", "rsquo": "’", "copy": "©", "reg": "®",
    ]

    /// HTML grob als Text: style/script/head weg, Tags zu Leerzeichen, gängige Entitäten aufgelöst.
    public static func htmlText(_ html: String) -> String {
        var s = html.replacingOccurrences(of: "(?s)<(style|script|head)\\b[^>]*>.*?</\\1\\s*>", with: " ",
                                          options: [.regularExpression, .caseInsensitive])
        s = s.replacingOccurrences(of: "(?s)<!--.*?-->", with: " ", options: .regularExpression)
        s = s.replacingOccurrences(of: "<[^>]*>", with: " ", options: .regularExpression)
        guard s.contains("&") else { return s }
        var out = "", rest = Substring(s)
        while let amp = rest.firstIndex(of: "&") {
            out += rest[..<amp]
            let tail = rest[rest.index(after: amp)...]
            if let semi = tail.prefix(10).firstIndex(of: ";") {
                let name = tail[..<semi]
                var rep: String?
                if name.hasPrefix("#x") || name.hasPrefix("#X") {
                    rep = UInt32(name.dropFirst(2), radix: 16).flatMap(Unicode.Scalar.init).map { String(Character($0)) }
                } else if name.hasPrefix("#") {
                    rep = UInt32(name.dropFirst()).flatMap(Unicode.Scalar.init).map { String(Character($0)) }
                } else {
                    rep = entities[String(name)]
                }
                if let rep { out += rep; rest = tail[tail.index(after: semi)...]; continue }
            }
            out += "&"
            rest = tail
        }
        return out + rest
    }
}
