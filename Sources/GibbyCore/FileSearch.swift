import CoreServices
import Foundation
import UniformTypeIdentifiers

public enum FileScope: String, Sendable, Hashable { case open, find, content, tags }

/// Pfad mit `~` für den Home-Ordner, nur an einer Pfadgrenze (`/Users/bob2` bleibt bei Home `/Users/bob` unverändert).
public enum HomePath {
    public static func abbreviate(_ path: String, home: String = FileManager.default.homeDirectoryForCurrentUser.path) -> String {
        path == home || path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }
}

/// Dateisuche über den Spotlight-Index. Asynchrone MDQuery, der aufrufende Thread treibt seinen Runloop in
/// kurzen Takten, bis die Abfrage fertig ist, genug Kandidaten hat oder abgebrochen wird.
/// Synchron mit MaxCount endet Spotlight nach dem ersten Batch, ohne MaxCount dauern breite Anfragen Sekunden.
enum FileSearch {
    static let maxCandidates = 300
    static let timeout: TimeInterval = 2

    static func search(_ scope: FileScope, _ text: String, limit: Int, excludedKinds: [String],
                       exclusions: Exclusions = Exclusions(), showHidden: Bool = false,
                       isCancelled: () -> Bool = { false }) -> [SearchResult] {
        let words = text.split(separator: " ").map(String.init)
        guard !words.isEmpty, limit > 0 else { return [] }
        let attr: String = switch scope {
        case .open, .find: "kMDItemFSName"
        case .content: "kMDItemTextContent"
        case .tags: "kMDItemUserTags"
        }
        let queryString = words.map { "\(attr) == \"\(escape($0))*\"cdw" }.joined(separator: " && ")
        let excluded = Set(excludedKinds)
        guard var found = candidates(queryString, types: !excluded.isEmpty, isCancelled: isCancelled) else { return [] }
        // Voll: weitere Treffer fehlen im Ranking. Namen, die exakt so heißen oder so beginnen, zusätzlich holen.
        if scope == .open || scope == .find, found.count >= maxCandidates {
            guard let named = candidates("kMDItemFSName == \"\(escape(text))*\"cd", types: !excluded.isEmpty,
                                         isCancelled: isCancelled) else { return [] }
            let seen = Set(found.map(\.path))
            found += named.filter { !seen.contains($0.path) }
        }

        let q = Query(text)
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        var out: [SearchResult] = []
        for (i, c) in found.enumerated() {
            let path = c.path
            guard !exclusions.excludes(path: path) else { continue }
            if !excluded.isEmpty, let type = c.type, excluded.contains(type) { continue }
            let name = (path as NSString).lastPathComponent
            // Namensqualität für open/find, Spotlight-Reihenfolge für Inhalt und Tags
            var score = -Double(i) * 1e-6
            if scope == .open || scope == .find {
                let n = NormalizedName(name)
                score = (Matcher.cheap(q, n) ?? Matcher.subsequence(q, n) ?? 0) - 0.0001 * Double(path.utf8.count)
            }
            out.append(SearchResult(item: Self.item(path, scope, home: home), score: score))
        }
        if showHidden, scope == .open || scope == .find, !isCancelled() {
            let seen = Set(out.map(\.item.id))
            for path in HiddenSearch.search(words, root: home, exclusions: exclusions) where !seen.contains(path) {
                if !excluded.isEmpty, let t = try? URL(fileURLWithPath: path).resourceValues(forKeys: [.contentTypeKey]).contentType?.identifier,
                   excluded.contains(t) { continue }
                let n = NormalizedName(String((path as NSString).lastPathComponent.drop { $0 == "." }))
                let score = (Matcher.cheap(q, n) ?? Matcher.subsequence(q, n) ?? 0) - 0.0001 * Double(path.utf8.count)
                out.append(SearchResult(item: Self.item(path, scope, home: home), score: score))
            }
        }
        out.sort { $0.score > $1.score }
        return Array(out.prefix(limit))
    }

    /// Pfad und (mit `types`) Inhaltstyp der ersten `maxCandidates` Treffer in Spotlight-Reihenfolge, nil bei Abbruch.
    private static func candidates(_ queryString: String, types: Bool, isCancelled: () -> Bool) -> [(path: String, type: String?)]? {
        guard let query = MDQueryCreate(kCFAllocatorDefault, queryString as CFString, nil, nil),
              MDQueryExecute(query, 0) else { return [] }
        let start = Date()
        while !MDQueryIsGatheringComplete(query), MDQueryGetResultCount(query) < maxCandidates,
              !isCancelled(), Date().timeIntervalSince(start) < timeout {
            CFRunLoopRunInMode(.defaultMode, 0.005, false)
        }
        MDQueryStop(query)
        if isCancelled() { return nil }
        return (0..<min(MDQueryGetResultCount(query), maxCandidates)).compactMap { i in
            guard let raw = MDQueryGetResultAtIndex(query, i) else { return nil }
            let md = Unmanaged<MDItem>.fromOpaque(raw).takeUnretainedValue()
            guard let path = MDItemCopyAttribute(md, kMDItemPath) as? String else { return nil }
            return (path, types ? MDItemCopyAttribute(md, kMDItemContentType) as? String : nil)
        }
    }

    /// Datei-Treffer: Name, Ordner als Untertitel (~ für Home), find zeigt im Finder.
    static func item(_ path: String, _ scope: FileScope,
                     home: String = FileManager.default.homeDirectoryForCurrentUser.path) -> SearchItem {
        let parent = (path as NSString).deletingLastPathComponent
        let subtitle = HomePath.abbreviate(parent, home: home)
        let action: ItemAction = scope == .find ? .revealFile(path: path) : .openFile(path: path)
        return SearchItem(id: path, kind: .file, title: (path as NSString).lastPathComponent, subtitle: subtitle,
                          path: path, argument: path, action: action, icon: .file(path: path))
    }

    /// Zuletzt benutzte Dateien und Ordner im Home (kMDItemLastUsedDate, 30 Tage), neueste zuerst.
    /// Ohne Apps, versteckte Pfade und ~/Library (dort setzen Sync-Dienste das Datum massenhaft, Abfrage wird langsam).
    static func recent(limit: Int, excluding: Set<String>, excludedKinds: [String],
                       exclusions: Exclusions = Exclusions(), isCancelled: () -> Bool = { false }) -> [String] {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let scopes = ((try? FileManager.default.contentsOfDirectory(atPath: home)) ?? [])
            .filter { !$0.hasPrefix(".") && $0 != "Library" }.map { home + "/" + $0 }
        guard limit > 0, !scopes.isEmpty,
              let query = MDQueryCreate(kCFAllocatorDefault, "kMDItemLastUsedDate >= $time.today(-30)" as CFString,
                                        nil, [kMDItemLastUsedDate] as CFArray) else { return [] }
        // Neueste zuerst: Spotlight sortiert absteigend nach kMDItemLastUsedDate
        MDQuerySetSortOptionFlagsForAttribute(query, kMDItemLastUsedDate, UInt32(kMDQueryReverseSortOrderFlag.rawValue))
        MDQuerySetSearchScope(query, scopes as CFArray, 0)
        guard MDQueryExecute(query, 0) else { return [] }
        let start = Date()
        while !MDQueryIsGatheringComplete(query), MDQueryGetResultCount(query) < maxCandidates,
              !isCancelled(), Date().timeIntervalSince(start) < timeout {
            CFRunLoopRunInMode(.defaultMode, 0.005, false)
        }
        MDQueryStop(query)
        if isCancelled() { return [] }

        let excluded = Set(excludedKinds)
        var out: [String] = []
        for i in 0..<MDQueryGetResultCount(query) where out.count < limit {
            guard let raw = MDQueryGetResultAtIndex(query, i) else { continue }
            let md = Unmanaged<MDItem>.fromOpaque(raw).takeUnretainedValue()
            guard let path = MDItemCopyAttribute(md, kMDItemPath) as? String,
                  !path.hasSuffix(".app"), !path.contains("/."), !excluding.contains(path),
                  !exclusions.excludes(path: path) else { continue }
            if !excluded.isEmpty, let type = MDItemCopyAttribute(md, kMDItemContentType) as? String,
               excluded.contains(type) { continue }
            out.append(path)
        }
        return out
    }

    /// Spotlight-Syntax: Backslash, Anführungszeichen und Stern maskieren.
    static func escape(_ s: String) -> String {
        var r = ""
        for ch in s {
            if ch == "\\" || ch == "\"" || ch == "*" { r.append("\\") }
            r.append(ch)
        }
        return r
    }
}
