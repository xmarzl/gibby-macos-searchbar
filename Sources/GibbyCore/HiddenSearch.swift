import Foundation

/// Versteckte Dateien und Ordner (Punkt-Namen, auch darin). Spotlight indexiert sie nicht.
/// gibby läuft den Ordner im Hintergrund ab (`HiddenIndex`) und filtert danach nur den Speicher: Suche in Mikrosekunden.
public enum HiddenSearch {
    static let maxDepth = 6
    static let maxHits = 200
    /// Ordner, in die gibby nie hinabsteigt (riesig oder ohne Nutzen).
    static let skip: Set<String> = ["Library", "node_modules", ".git", ".Trash", ".cache", ".npm", ".cargo", ".rustup",
                                    ".gradle", ".m2", ".venv", "venv", "__pycache__", ".build", "Pods", ".docker", ".pnpm-store"]

    /// Alle Wörter müssen Präfix des Namens (ohne führende Punkte) oder eines Namensteils sein.
    public static func matches(_ name: String, _ words: [String]) -> Bool {
        let n = String(name.lowercased().drop { $0 == "." })
        guard !n.isEmpty else { return false }
        return words.allSatisfy { w in
            let w = String(w.lowercased().drop { $0 == "." })
            return w.isEmpty || n.hasPrefix(w) || [" ", "-", "_", "."].contains { n.contains($0 + w) }
        }
    }

    /// Alle versteckten Pfade unter `root` (mit Punkt-Namen im Pfad), begrenzt durch Tiefe und Zeit.
    public static func scan(root: String, timeout: TimeInterval = 5) -> [String] {
        let rootURL = URL(fileURLWithPath: root, isDirectory: true)
        let base = rootURL.pathComponents.count
        guard let e = FileManager.default.enumerator(at: rootURL, includingPropertiesForKeys: nil, options: [.skipsPackageDescendants])
        else { return [] }
        let start = Date()
        var out: [String] = []
        var n = 0
        while let u = e.nextObject() as? URL {
            n += 1
            if n % 512 == 0, Date().timeIntervalSince(start) > timeout { break }
            let comps = u.pathComponents.dropFirst(base)
            let name = u.lastPathComponent
            if comps.count >= maxDepth || skip.contains(name) { e.skipDescendants() }
            if comps.contains(where: { $0.hasPrefix(".") }) { out.append(u.path) }
        }
        return out
    }

    /// Treffer aus dem Speicher, kürzeste Pfade zuerst.
    static func search(_ words: [String], root: String, exclusions: Exclusions) -> [String] {
        var out: [String] = []
        for p in HiddenIndex.shared.paths(root: root) where matches((p as NSString).lastPathComponent, words) && !exclusions.excludes(path: p) {
            out.append(p)
            if out.count >= maxHits { break }
        }
        return out.sorted { $0.utf8.count < $1.utf8.count }
    }
}

/// Speicher-Index der versteckten Pfade. Erster Zugriff startet den Scan im Hintergrund (bis dahin keine Treffer),
/// ein veralteter Stand (> 5 Minuten) wird weiter genutzt und im Hintergrund erneuert.
public final class HiddenIndex: @unchecked Sendable {
    static let shared = HiddenIndex()
    static let maxAge: TimeInterval = 300

    private let lock = NSLock()
    private var cache: [String: (paths: [String], at: Date)] = [:]
    private var scanning: Set<String> = []

    func paths(root: String) -> [String] {
        lock.lock()
        let entry = cache[root]
        let stale = entry.map { Date().timeIntervalSince($0.at) > Self.maxAge } ?? true
        let start = stale && scanning.insert(root).inserted
        lock.unlock()
        if start { scan(root) }
        return entry?.paths ?? []
    }

    /// Scan jetzt starten, ohne Ergebnis abzuholen (beim Start der App).
    func warmUp(root: String) { _ = paths(root: root) }

    /// Neuen Scan des Home-Ordners starten, der alte Stand bleibt bis dahin nutzbar (beim Öffnen des Panels).
    public static func refreshHome() { shared.refresh(root: FileManager.default.homeDirectoryForCurrentUser.path) }

    func refresh(root: String) {
        lock.lock()
        let start = scanning.insert(root).inserted
        lock.unlock()
        if start { scan(root) }
    }

    /// Aufrufer hat `root` bereits in `scanning` eingetragen.
    private func scan(_ root: String) {
        DispatchQueue.global(qos: .utility).async { [self] in
            let found = HiddenSearch.scan(root: root)
            lock.lock(); cache[root] = (found, Date()); scanning.remove(root); lock.unlock()
        }
    }
}
