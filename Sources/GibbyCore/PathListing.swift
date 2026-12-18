import Foundation
import os

/// Pfad-Eingabe in open/find (`open ~/Doc`, `find /Users/x/`): Ordnerinhalt mit Präfixfilter.
/// Läuft nur über `searchAsync` auf der Datei-Queue; das Lesen selbst mit Timeout auf einem eigenen Thread,
/// damit ein hängendes Netz-Volume weder den Hauptthread noch die Datei-Queue blockiert.
/// Ordner vervollständigen per Tab (`SearchItem.autocomplete`), Enter öffnet bzw. zeigt wie jeder Datei-Treffer.
enum PathListing {
    /// Höchstens so viele passende Namen werden gelesen und sortiert.
    static let maxEntries = 500
    static let timeout: TimeInterval = 1
    /// Ordner, deren Lesen gerade läuft. Hängt ein Ordner (Netz-Volume), startet bis zu seinem Ende kein weiterer Thread
    /// für ihn: Eingaben darin liefern sofort nichts, statt je Tastendruck einen weiteren Thread zu blockieren.
    private static let reading = OSAllocatedUnfairLock<Set<String>>(initialState: [])

    /// Beginnt mit `~` oder `/`.
    static func isPath(_ text: String) -> Bool { text.hasPrefix("~") || text.hasPrefix("/") }

    /// Pfad-Eingabe für diesen Scope? Nur open und find listen Ordner.
    static func applies(_ scope: FileScope, _ text: String) -> Bool { (scope == .open || scope == .find) && isPath(text) }

    static func list(_ scope: FileScope, _ text: String, keyword: String, exclusions: Exclusions, limit: Int,
                     showHidden: Bool = false, isCancelled: () -> Bool = { false }) -> [SearchResult] {
        // "~" allein = Home
        let typed = text == "~" ? "~/" : text
        guard let slash = typed.lastIndex(of: "/") else { return [] }
        let dirShown = String(typed[...slash])                  // wie getippt, z. B. "~/Doc/"
        let prefix = String(typed[typed.index(after: slash)...]).lowercased()
        let dir = (dirShown as NSString).expandingTildeInPath
        guard let names = read(dir, prefix), !isCancelled() else { return [] }
        let base = dir.hasSuffix("/") ? dir : dir + "/"
        let hits = names.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            .lazy.map { base + $0 }
            .filter { !exclusions.excludes(path: $0) }
            .prefix(limit)
        return hits.enumerated().map { i, path in
            let file = FileSearch.item(path, scope)
            // Symlinks (/tmp, /var, Cloud-Ordner) auflösen; Pakete (.app, .pages …) sind Dateien
            let v = try? URL(fileURLWithPath: real(path)).resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
            let folder = v?.isDirectory == true && v?.isPackage != true
            let item = !folder ? file : SearchItem(
                id: file.id, kind: file.kind, title: file.title, subtitle: file.subtitle, path: file.path,
                argument: file.argument, action: file.action, icon: file.icon,
                autocomplete: keyword + " " + dirShown + (path as NSString).lastPathComponent + "/")
            return SearchResult(item: item, score: 2 - 0.001 * Double(i))
        }
    }

    /// Passende Namen (höchstens `maxEntries`), nil bei Fehler, Timeout oder noch hängendem Lesen desselben Ordners.
    /// Versteckte nur mit Punkt-Präfix.
    static func read(_ dir: String, _ prefix: String, showHidden: Bool = false) -> [String]? {
        guard reading.withLock({ $0.insert(dir).inserted }) else { return nil }
        let box = ReadBox()
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .userInitiated).async {
            defer { done.signal() }
            defer { reading.withLock { _ = $0.remove(dir) } }
            let url = URL(fileURLWithPath: real(dir), isDirectory: true)
            var out: [String]?
            if let e = FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil,
                                                      options: [.skipsSubdirectoryDescendants, .skipsPackageDescendants]) {
                var names: [String] = []
                while names.count < maxEntries, let u = e.nextObject() as? URL {
                    let n = u.lastPathComponent
                    if (showHidden || prefix.hasPrefix(".") || !n.hasPrefix(".")) && (prefix.isEmpty || n.lowercased().hasPrefix(prefix)) {
                        names.append(n)
                    }
                }
                out = names
            }
            box.set(out)
        }
        guard done.wait(timeout: .now() + timeout) == .success else { return nil }
        return box.get()
    }

    /// Symlinks vollständig aufgelöst (`/tmp` -> `/private/tmp`); `resolvingSymlinksInPath` entfernt `/private` wieder.
    static func real(_ path: String) -> String {
        guard let p = realpath(path, nil) else { return path }
        defer { free(p) }
        return String(cString: p)
    }

    private final class ReadBox: @unchecked Sendable {
        private let lock = NSLock()
        private var value: [String]?
        func set(_ v: [String]?) { lock.lock(); value = v; lock.unlock() }
        func get() -> [String]? { lock.lock(); defer { lock.unlock() }; return value }
    }
}
