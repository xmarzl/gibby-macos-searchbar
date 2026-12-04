import Foundation
import os

/// Zwischenablage-Verlauf in `config.json` (`clipboard`). Ohne Hotkey: `hotkeyEnabled = false`.
/// Standardmäßig aus: aufgezeichnet wird erst nach dem Einschalten (Übersicht oder Seite Zwischenablage).
public struct ClipboardConfig: Codable, Sendable, Hashable {
    /// Schlüsselbundverwaltung und Passwörter-App.
    public static let defaultExcludedApps = ["com.apple.keychainaccess", "com.apple.Passwords"]

    public var enabled = false
    public var keyword = "clip"
    public var hotkey = "option+cmd+v"
    public var hotkeyEnabled = true
    /// Ältere Einträge fallen weg (mindestens 1).
    public var retentionDays = 30
    /// Höchstens so viele Einträge, älteste fallen zuerst weg (mindestens 1).
    public var maxEntries = 500
    public var text = true
    public var images = true
    public var files = true
    /// Bundle-IDs, deren Kopien nie gespeichert werden.
    public var excludedApps = ClipboardConfig.defaultExcludedApps

    public init() {}

    enum CodingKeys: String, CodingKey {
        case enabled, keyword, hotkey, hotkeyEnabled, retentionDays, maxEntries, text, images, files, excludedApps
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = ClipboardConfig()
        enabled = try c.value(.enabled, d.enabled)
        keyword = try c.value(.keyword, d.keyword)
        hotkey = try c.value(.hotkey, d.hotkey)
        hotkeyEnabled = try c.value(.hotkeyEnabled, d.hotkeyEnabled)
        retentionDays = try c.value(.retentionDays, d.retentionDays)
        maxEntries = try c.value(.maxEntries, d.maxEntries)
        text = try c.value(.text, d.text)
        images = try c.value(.images, d.images)
        files = try c.value(.files, d.files)
        excludedApps = try c.value(.excludedApps, d.excludedApps)
    }

    /// Ältester erlaubter Zeitpunkt.
    func cutoff(_ now: Date) -> Date { now.addingTimeInterval(-Double(max(1, retentionDays)) * 24 * 3600) }
}

/// Eintrag des Verlaufs. Bild-Inhalt liegt als `images/<hash>.png` neben `history.json`, Texte über
/// `ClipboardStore.inlineTextBytes` als `texts/<hash>.txt` (im Eintrag nur der Anfang, `truncated`).
public struct ClipboardEntry: Codable, Sendable, Hashable, Identifiable {
    public enum Kind: String, Codable, Sendable { case text, image, files }

    public let id: String
    public let kind: Kind
    /// Text (bei `truncated` nur der Anfang); bei Dateien die Pfade zeilenweise; bei Bildern leer.
    public let text: String
    /// Voller Text liegt in `texts/<hash>.txt` (`ClipboardStore.text(_:)`).
    public let truncated: Bool
    /// Pixelgröße, nur bei Bildern.
    public let width: Int
    public let height: Int
    /// FNV-1a 64 des Inhalts: Dedupe und Name der Bilddatei.
    public let hash: String
    public var date: Date
    /// Bundle-ID der Quell-App, falls bekannt.
    public var app: String?

    public init(id: String = UUID().uuidString, kind: Kind, text: String, truncated: Bool = false, width: Int = 0,
                height: Int = 0, hash: String, date: Date, app: String?) {
        self.id = id
        self.kind = kind
        self.text = text
        self.truncated = truncated
        self.width = width
        self.height = height
        self.hash = hash
        self.date = date
        self.app = app
    }

    enum CodingKeys: String, CodingKey { case id, kind, text, truncated, width, height, hash, date, app }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        kind = try c.decode(Kind.self, forKey: .kind)
        text = try c.value(.text, "")
        truncated = try c.value(.truncated, false)
        width = try c.value(.width, 0)
        height = try c.value(.height, 0)
        hash = try c.decode(String.self, forKey: .hash)
        date = try c.decode(Date.self, forKey: .date)
        app = try c.decodeIfPresent(String.self, forKey: .app)
    }

    public var files: [String] { kind == .files ? text.split(separator: "\n").map(String.init) : [] }

    /// Relative Zeit („vor 5 Min.“, unter einer Minute „gerade eben“) in der Sprache von L10n.
    public func age(now: Date = Date()) -> String {
        Router.age(date, now: now, Router.relativeFormatter())
    }

    /// Einzeilige Vorschau: Text oder Dateinamen. Bilder: leer (Titel setzt der Aufrufer).
    public var preview: String {
        switch kind {
        case .text: Snippet.preview(text)
        case .files: files.map { ($0 as NSString).lastPathComponent }.joined(separator: ", ")
        case .image: ""
        }
    }
}

/// Inhalt einer Änderung der Zwischenablage, von der App gelesen. Bilder als PNG.
public enum ClipboardContent: Sendable {
    case text(String)
    case files([String])
    case image(png: Data, width: Int, height: Int)
}

/// Verlauf der Zwischenablage. Dateien unter `<directory>` (Ordner 0700, Dateien 0600): `history.json`, `images/`,
/// `texts/`. Thread-sicher. Laden, Schreiben und Aufräumen laufen auf einer eigenen seriellen Queue; `history.json`
/// wird höchstens alle 0,5 s geschrieben und bleibt klein (lange Texte und Bilder liegen in eigenen Dateien).
public final class ClipboardStore: @unchecked Sendable {
    /// Verlauf geändert (Aufnahme, Löschen, Kürzen). Auf dem Main-Thread gepostet.
    public static let didChange = Notification.Name("GibbyClipboardDidChange")

    /// Pasteboard-Typen, deren Inhalt nie gespeichert wird (Passwort-Manager, flüchtige und erzeugte Inhalte).
    public static let ignoredTypes: Set<String> = [
        "org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType", "org.nspasteboard.AutoGeneratedType",
        "com.agilebits.onepassword",
    ]
    /// Größere Inhalte werden nicht gespeichert.
    public static let maxTextBytes = 1_000_000
    public static let maxImageBytes = 20_000_000
    /// Zeichen je Eintrag, die die Suche berücksichtigt.
    static let searchPrefix = 1000
    /// Längere Texte (UTF-8-Bytes) liegen in eigener Datei; im Eintrag bleiben `searchPrefix` Zeichen.
    public static let inlineTextBytes = 4096
    /// Verzögerung, mit der Änderungen gebündelt in `history.json` landen.
    static let saveDelay = 0.5

    private struct Item: Sendable {
        var entry: ClipboardEntry
        let name: NormalizedName
    }

    private struct State: Sendable {
        var items: [Item] = []          // neueste zuerst
        var saveScheduled = false
        var lastConfig: ClipboardConfig?
        var loaded = false
        /// Vor Ende des Ladens geleert: Geladenes verwerfen.
        var discardLoad = false
    }

    public let directory: URL
    private var historyURL: URL { directory.appendingPathComponent("history.json") }
    private var imagesURL: URL { directory.appendingPathComponent("images", isDirectory: true) }
    private var textsURL: URL { directory.appendingPathComponent("texts", isDirectory: true) }
    private let state = OSAllocatedUnfairLock(initialState: State())
    private let saveQueue = DispatchQueue(label: "gibby.clipboard.save", qos: .utility)

    /// Lädt `history.json` im Hintergrund (blockiert den Aufrufer nicht). Bis dahin Aufgenommenes bleibt vorn,
    /// danach greifen Aufbewahrung und das Aufräumen verwaister Dateien. `flush()` wartet darauf.
    public init(directory: URL) {
        self.directory = directory
        saveQueue.async { [self] in load() }
    }

    private func load() {
        let loaded = (try? Data(contentsOf: historyURL))
            .flatMap { try? JSONDecoder().decode([ClipboardEntry].self, from: $0) } ?? []
        let items = loaded.map(Self.item)
        let config = state.withLock { s -> ClipboardConfig? in
            defer { s.loaded = true }
            guard !s.discardLoad else { return s.lastConfig }
            let fresh = s.items
            s.items = fresh + items.filter { old in !fresh.contains { Self.same($0.entry, old.entry) } }
            return s.lastConfig
        }
        if let config { prune(config, force: true) } else if !items.isEmpty { notify() }
        sweep()
    }

    /// Gleicher Inhalt (Dedupe).
    private static func same(_ a: ClipboardEntry, _ b: ClipboardEntry) -> Bool {
        a.kind == b.kind && a.hash == b.hash && a.text == b.text
    }

    private static func item(_ e: ClipboardEntry) -> Item {
        let source = e.kind == .files ? e.preview : String(e.text.prefix(searchPrefix))
        return Item(entry: e, name: NormalizedName(source))
    }

    /// Alle Einträge, neueste zuerst.
    public var entries: [ClipboardEntry] { state.withLock { $0.items.map(\.entry) } }

    public func entry(id: String) -> ClipboardEntry? { state.withLock { $0.items.first { $0.entry.id == id }?.entry } }

    /// Pfad der Bilddatei eines Bild-Eintrags.
    public func imageURL(_ e: ClipboardEntry) -> URL? {
        e.kind == .image ? imagesURL.appendingPathComponent(e.hash + ".png") : nil
    }

    /// Eigene Datei eines Eintrags (Bild oder langer Text), sonst nil.
    private func fileURL(_ e: ClipboardEntry) -> URL? {
        if e.truncated { return textsURL.appendingPathComponent(e.hash + ".txt") }
        return imageURL(e)
    }

    /// Voller Text eines Text- oder Datei-Eintrags (lange Texte aus der eigenen Datei).
    public func text(_ e: ClipboardEntry) -> String? {
        guard e.truncated else { return e.text }
        return fileURL(e).flatMap { try? String(contentsOf: $0, encoding: .utf8) }
    }

    /// Nicht speichern: Passwort-Manager-Typen oder ausgeschlossene App.
    public static func shouldIgnore(types: [String], app: String?, config: ClipboardConfig) -> Bool {
        if types.contains(where: ignoredTypes.contains) { return true }
        guard let app else { return false }
        return config.excludedApps.contains { $0.caseInsensitiveCompare(app) == .orderedSame }
    }

    /// Nimmt eine Änderung auf. Gleicher Inhalt rückt mit neuer Zeit nach oben. Nil = nicht gespeichert
    /// (Typ oder App ausgeschlossen, Art abgeschaltet, leer oder zu groß).
    @discardableResult
    public func record(_ content: ClipboardContent, types: [String] = [], app: String?, config: ClipboardConfig,
                       now: Date = Date()) -> ClipboardEntry? {
        guard config.enabled, !Self.shouldIgnore(types: types, app: app, config: config) else { return nil }
        let kind: ClipboardEntry.Kind, text: String, hash: String
        var size = (0, 0)
        var file: Data?
        var truncated = false
        switch content {
        case .text(let s):
            let bytes = s.utf8.count
            guard config.text, bytes <= Self.maxTextBytes,
                  !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            truncated = bytes > Self.inlineTextBytes
            (kind, text, hash) = (.text, truncated ? String(s.prefix(Self.searchPrefix)) : s, Self.fnv(Data(s.utf8)))
            if truncated { file = Data(s.utf8) }
        case .files(let paths):
            guard config.files, !paths.isEmpty else { return nil }
            let joined = paths.joined(separator: "\n")
            (kind, text, hash) = (.files, joined, Self.fnv(Data(joined.utf8)))
        case .image(let data, let w, let h):
            guard config.images, !data.isEmpty, data.count <= Self.maxImageBytes else { return nil }
            (kind, text, hash) = (.image, "", Self.fnv(data))
            size = (w, h)
            file = data
        }
        let (w, h) = size
        let isTruncated = truncated
        let entry = state.withLock { s -> ClipboardEntry in
            if let i = s.items.firstIndex(where: { $0.entry.kind == kind && $0.entry.hash == hash && $0.entry.text == text }) {
                var old = s.items.remove(at: i)
                old.entry.date = now
                if app != nil { old.entry.app = app }
                s.items.insert(old, at: 0)
                return old.entry
            }
            let e = ClipboardEntry(kind: kind, text: text, truncated: isTruncated, width: w, height: h, hash: hash,
                                   date: now, app: app)
            s.items.insert(Self.item(e), at: 0)
            return e
        }
        if let file, let url = fileURL(entry) {
            saveQueue.async { [self] in
                ensureDirectories()
                if !FileManager.default.fileExists(atPath: url.path) { Self.writePrivate(file, to: url) }
            }
        }
        prune(config, now: now, force: true)
        return entry
    }

    /// Eintrag mit neuer Zeit nach oben (erneut gewählt).
    public func touch(id: String, now: Date = Date()) {
        let changed = state.withLock { s -> Bool in
            guard let i = s.items.firstIndex(where: { $0.entry.id == id }) else { return false }
            var item = s.items.remove(at: i)
            item.entry.date = now
            s.items.insert(item, at: 0)
            return true
        }
        if changed { changedAndSave(removed: []) }
    }

    public func remove(id: String) {
        let removed = state.withLock { s -> [ClipboardEntry] in
            let gone = s.items.filter { $0.entry.id == id }.map(\.entry)
            s.items.removeAll { $0.entry.id == id }
            return gone
        }
        if !removed.isEmpty { changedAndSave(removed: removed) }
    }

    /// „Verlauf leeren“: alle Einträge weg, `images/` und `texts/` werden vollständig geleert (auch Reste `*.tmp`).
    public func clear() {
        state.withLock { s in
            s.items = []
            if !s.loaded { s.discardLoad = true }
        }
        changedAndSave(removed: [])
        saveQueue.async { [self] in sweep() }
    }

    /// Aufbewahrung anwenden: älter als `retentionDays` und über `maxEntries` fallen weg, speichert bei Änderung.
    /// Ohne `force` nur, wenn sich die Einstellungen seit dem letzten Aufruf geändert haben.
    public func prune(_ config: ClipboardConfig, now: Date = Date(), force: Bool = false) {
        let cutoff = config.cutoff(now), maxEntries = max(1, config.maxEntries)
        let (removed, run) = state.withLock { s -> ([ClipboardEntry], Bool) in
            guard force || s.lastConfig != config else { return ([], false) }
            s.lastConfig = config
            var gone: [ClipboardEntry] = []
            var keep: [Item] = []
            keep.reserveCapacity(min(s.items.count, maxEntries))
            for item in s.items {
                if item.entry.date >= cutoff && keep.count < maxEntries { keep.append(item) } else { gone.append(item.entry) }
            }
            s.items = keep
            return (gone, true)
        }
        if run && (force || !removed.isEmpty) { changedAndSave(removed: removed) }
    }

    /// Treffer nach dem Matcher (exakt, Präfix, Wortpräfix, Akronym), neueste zuerst. Leere Anfrage = alle.
    /// Einträge außerhalb der Aufbewahrung zählen nicht, auch wenn sie noch nicht gelöscht sind.
    public func search(_ query: String, config: ClipboardConfig, now: Date = Date(), limit: Int = .max) -> [ClipboardEntry] {
        let q = Query(query)
        let cutoff = config.cutoff(now)
        let items = state.withLock { $0.items }
        var out: [ClipboardEntry] = []
        for item in items where item.entry.date >= cutoff {
            if !q.compact.isEmpty, Matcher.cheap(q, item.name) == nil { continue }
            out.append(item.entry)
            if out.count >= limit { break }
        }
        return out
    }

    /// Wartet auf Laden und ausstehende Schreibvorgänge und schreibt `history.json` sofort (Tests, Beenden).
    public func flush() { saveQueue.sync { saveIfScheduled() } }

    // MARK: Speichern

    /// Meldet die Änderung, löscht Dateien entfernter Einträge und speichert verzögert und gebündelt.
    private func changedAndSave(removed: [ClipboardEntry]) {
        let files = removed.compactMap(fileURL)
        let schedule = state.withLock { s -> Bool in
            defer { s.saveScheduled = true }
            return !s.saveScheduled
        }
        if !files.isEmpty {
            saveQueue.async { [self] in
                let used = Set(entries.compactMap(fileURL))
                for url in files where !used.contains(url) { try? FileManager.default.removeItem(at: url) }
            }
        }
        if schedule {
            saveQueue.asyncAfter(deadline: .now() + Self.saveDelay) { [self] in saveIfScheduled() }
        }
        notify()
    }

    private func notify() {
        DispatchQueue.main.async { NotificationCenter.default.post(name: Self.didChange, object: self) }
    }

    /// Auf `saveQueue`: schreibt `history.json`, falls eine Änderung aussteht.
    private func saveIfScheduled() {
        let list = state.withLock { s -> [ClipboardEntry]? in
            guard s.saveScheduled else { return nil }
            s.saveScheduled = false
            return s.items.map(\.entry)
        }
        guard let list else { return }
        ensureDirectories()
        if let data = try? JSONEncoder().encode(list) { Self.writePrivate(data, to: historyURL) }
    }

    /// Auf `saveQueue`: löscht in `images/` und `texts/` alles, worauf kein Eintrag verweist (auch `*.tmp`,
    /// auch wenn `history.json` fehlt oder unlesbar ist).
    private func sweep() {
        let used = Set(entries.compactMap { fileURL($0)?.lastPathComponent })
        let fm = FileManager.default
        for dir in [imagesURL, textsURL] {
            for name in (try? fm.contentsOfDirectory(atPath: dir.path)) ?? [] where !used.contains(name) {
                try? fm.removeItem(at: dir.appendingPathComponent(name))
            }
        }
    }

    /// Ordner mit 0700 anlegen bzw. korrigieren.
    private func ensureDirectories() {
        let fm = FileManager.default
        for dir in [directory, imagesURL, textsURL] {
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
        }
    }

    /// Schreibt mit 0600 (siehe `PrivateFile.write`).
    static func writePrivate(_ data: Data, to url: URL) {
        try? PrivateFile.write(data, to: url)
    }

    /// FNV-1a 64 als Hex.
    static func fnv(_ data: Data) -> String {
        var h: UInt64 = 0xcbf2_9ce4_8422_2325
        data.withUnsafeBytes { buf in
            for b in buf { h = (h ^ UInt64(b)) &* 0x0000_0100_0000_01B3 }
        }
        return String(h, radix: 16)
    }
}
