import Foundation
import os

/// Suchverlauf: zuletzt ausgeführte Eingaben, neueste zuerst, höchstens `limit`, ohne Dubletten in Folge.
/// Liegt in `<dataDirectory>/history.json` (Datei 0600). Was hinein darf, entscheidet `SearchEngine.recordHistory`.
public final class SearchHistory: Sendable {
    public static let limit = 100

    public let url: URL
    private let entries: OSAllocatedUnfairLock<[String]>
    private let saveQueue = DispatchQueue(label: "gibby.history.save")

    public init(url: URL) {
        self.url = url
        let loaded = (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode([String].self, from: $0) } ?? []
        entries = OSAllocatedUnfairLock(initialState: Array(loaded.prefix(Self.limit)))
    }

    /// Alle Einträge, neueste zuerst.
    public var items: [String] { entries.withLock { $0 } }

    /// Neueste Eingabe vorn; gleiche Eingabe wie zuletzt zählt nicht.
    func add(_ query: String) {
        let list = entries.withLock { e -> [String]? in
            guard e.first != query else { return nil }
            e.insert(query, at: 0)
            if e.count > Self.limit { e.removeLast(e.count - Self.limit) }
            return e
        }
        if let list { save(list) }
    }

    /// Löscht den Verlauf und die Datei.
    public func clear() {
        entries.withLock { $0 = [] }
        let url = self.url
        saveQueue.async { try? FileManager.default.removeItem(at: url) }
    }

    /// Wartet, bis ausstehende Schreibvorgänge erledigt sind (für Tests und Beenden).
    public func flush() { saveQueue.sync {} }

    private func save(_ list: [String]) {
        let url = self.url
        saveQueue.async {
            guard let data = try? JSONEncoder().encode(list) else { return }
            try? PrivateFile.ensureDirectory(url.deletingLastPathComponent())
            try? PrivateFile.write(data, to: url)
        }
    }
}
