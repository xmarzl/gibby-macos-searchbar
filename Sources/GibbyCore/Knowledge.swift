import Foundation

/// Frecency (Zerfall, Halbwertszeit 14 Tage) und Latching (Eingabe -> zuletzt gewähltes Ergebnis).
struct Knowledge: Codable, Sendable {
    struct Usage: Codable, Sendable {
        var value: Double
        var updated: Double   // Sekunden seit 1970
        var count = 1         // Anzahl Auswahlen
        var queries: [String] = []   // zuletzt getippte Eingaben, neueste zuerst

        init(value: Double, updated: Double, count: Int = 1, queries: [String] = []) {
            self.value = value
            self.updated = updated
            self.count = count
            self.queries = queries
        }

        /// Tolerant: Dateien vor 0.4.0 haben weder `count` noch `queries`.
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            value = try c.decode(Double.self, forKey: .value)
            updated = try c.decode(Double.self, forKey: .updated)
            count = try c.decodeIfPresent(Int.self, forKey: .count) ?? 1
            queries = try c.decodeIfPresent([String].self, forKey: .queries) ?? []
        }
    }

    struct Latch: Codable, Sendable {
        var id: String
        var updated: Double
    }

    static let halfLife: Double = 14 * 24 * 3600
    static let maxFrecency = 2000
    static let maxLatch = 500
    static let maxQueries = 5

    var frecency: [String: Usage] = [:]
    var latch: [String: Latch] = [:]

    init() {}

    /// Tolerant: fehlende Felder ergeben leere Tabellen.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        frecency = try c.decodeIfPresent([String: Usage].self, forKey: .frecency) ?? [:]
        latch = try c.decodeIfPresent([String: Latch].self, forKey: .latch) ?? [:]
    }

    func latched(_ key: String) -> String? { latch[key]?.id }

    func frecencyBonus(_ id: String, now: Double) -> Double {
        guard let u = frecency[id] else { return 0 }
        let v = u.value * pow(0.5, (now - u.updated) / Knowledge.halfLife)
        return min(0.3, 0.1 * log2(1 + v))
    }

    /// Alle gelernten IDs, höchster Frecency-Wert (mit Zerfall) zuerst.
    func ranked(now: Double) -> [String] {
        frecency.map { ($0.key, $0.value.value * pow(0.5, (now - $0.value.updated) / Knowledge.halfLife)) }
            .sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0 < $1.0 }
            .map(\.0)
    }

    /// Meistgenutzte Dateien und Ordner (Pfad-IDs ohne Apps), höchster Frecency-Wert zuerst.
    func topFiles(now: Double) -> [String] {
        ranked(now: now).filter { $0.hasPrefix("/") && !$0.hasSuffix(".app") }
    }

    mutating func record(query: String, itemID: String, now: Double) {
        let old = frecency[itemID]
        let decayed = old.map { $0.value * pow(0.5, (now - $0.updated) / Knowledge.halfLife) } ?? 0
        let q = query.trimmingCharacters(in: .whitespaces)
        var queries = old?.queries ?? []
        if !q.isEmpty { queries.removeAll { $0 == q }; queries.insert(q, at: 0) }
        frecency[itemID] = Usage(value: decayed + 1, updated: now, count: (old?.count ?? 0) + 1,
                                 queries: Array(queries.prefix(Knowledge.maxQueries)))
        let key = Knowledge.latchKey(query)
        if !key.isEmpty { latch[key] = Latch(id: itemID, updated: now) }
        Knowledge.cap(&frecency, Knowledge.maxFrecency, \.updated)
        Knowledge.cap(&latch, Knowledge.maxLatch, \.updated)
    }

    /// Vergisst einen Treffer samt seiner Latches.
    mutating func forget(_ itemID: String) {
        frecency[itemID] = nil
        latch = latch.filter { $0.value.id != itemID }
    }

    /// Speicherdauer und Maximalgröße anwenden (0 = ohne Grenze). Zu groß: älteste Einträge zuerst raus.
    mutating func prune(now: Double, _ cfg: LearningConfig) {
        if cfg.retentionDays > 0 {
            let cutoff = now - Double(cfg.retentionDays) * 24 * 3600
            frecency = frecency.filter { $0.value.updated >= cutoff }
            latch = latch.filter { $0.value.updated >= cutoff }
        }
        guard cfg.maxSizeMB > 0 else { return }
        let maxBytes = cfg.maxSizeMB * 1_000_000
        guard sizeBound() > maxBytes else { return }   // spart das Kodieren im Normalfall
        while let size = encoded()?.count, size > maxBytes, !(frecency.isEmpty && latch.isEmpty) {
            // Anteilig kürzen, mindestens ein Eintrag je Runde
            let keepF = frecency.count * maxBytes / size, keepL = latch.count * maxBytes / size
            Knowledge.cap(&frecency, min(keepF, max(0, frecency.count - 1)), \.updated)
            Knowledge.cap(&latch, min(keepL, max(0, latch.count - 1)), \.updated)
        }
    }

    /// Obergrenze der JSON-Größe in Bytes (Escaping höchstens 6-fach, Zahlen und Syntax pauschal).
    func sizeBound() -> Int {
        let f = frecency.reduce(0) { $0 + 6 * ($1.key.utf8.count + $1.value.queries.reduce(0) { $0 + $1.utf8.count + 3 }) + 120 }
        let l = latch.reduce(0) { $0 + 6 * ($1.key.utf8.count + $1.value.id.utf8.count) + 60 }
        return f + l + 40
    }

    func encoded() -> Data? {
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        return try? enc.encode(self)
    }

    /// Älteste Einträge entfernen, bis höchstens `max` übrig sind.
    static func cap<V>(_ d: inout [String: V], _ max: Int, _ time: KeyPath<V, Double>) {
        guard d.count > max else { return }
        let old = d.sorted { $0.value[keyPath: time] < $1.value[keyPath: time] }.prefix(d.count - max)
        for (k, _) in old { d[k] = nil }
    }

    static func latchKey(_ query: String) -> String {
        String(decoding: NormalizedName.query(query), as: UTF8.self)
    }

    /// Lädt knowledge.json. Bei Decode-Fehler wird die Datei nach knowledge.json.bak gesichert.
    static func load(from url: URL) -> Knowledge {
        guard let data = try? Data(contentsOf: url) else { return Knowledge() }
        if let k = try? JSONDecoder().decode(Knowledge.self, from: data) { return k }
        let bak = url.appendingPathExtension("bak")
        try? FileManager.default.removeItem(at: bak)
        try? FileManager.default.copyItem(at: url, to: bak)
        return Knowledge()
    }

    func save(to url: URL) {
        try? PrivateFile.ensureDirectory(url.deletingLastPathComponent())
        if let data = encoded() { try? PrivateFile.write(data, to: url) }
    }
}
