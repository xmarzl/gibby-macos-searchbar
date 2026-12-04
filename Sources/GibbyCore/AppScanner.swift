import Foundation
import os

/// Liest Apps aus den Scope-Ordnern (eine Ebene Unterordner, z. B. "Adobe Photoshop 2025/").
public enum AppScanner {
    static let coreServices = "/System/Library/CoreServices"
    /// gibby selbst ist nie ein Treffer.
    static let ownBundleIDs = Set(["local.gibby", Bundle.main.bundleIdentifier].compactMap { $0 })

    /// Ohne Apps aus `exclusions.apps` (Bundle-ID) und unter `exclusions.paths`.
    public static func scan(scopes: [String], exclusions: Exclusions = Exclusions()) -> [SearchItem] {
        let fm = FileManager.default
        var seen = Set<String>()
        var items: [SearchItem] = []

        func add(_ path: String) {
            let p = (path as NSString).standardizingPath
            guard seen.insert(p).inserted, !exclusions.excludes(path: p) else { return }
            if let id = Bundle(path: p)?.bundleIdentifier, ownBundleIDs.contains(id) || exclusions.apps.contains(id) { return }
            let title = finderName(atPath: p)
            names.withLock { $0[p] = title }
            items.append(SearchItem(id: p, kind: .application, title: title, subtitle: p, path: p, argument: p))
        }

        for scope in scopes {
            let dir = (scope as NSString).expandingTildeInPath
            if dir == coreServices {
                let finder = dir + "/Finder.app"
                if fm.fileExists(atPath: finder) { add(finder) }
                continue
            }
            guard let names = try? fm.contentsOfDirectory(atPath: dir) else { continue }
            for name in names where !name.hasPrefix(".") {
                let full = dir + "/" + name
                if name.hasSuffix(".app") { add(full); continue }
                var isDir: ObjCBool = false
                guard fm.fileExists(atPath: full, isDirectory: &isDir), isDir.boolValue,
                      let sub = try? fm.contentsOfDirectory(atPath: full) else { continue }
                for s in sub where s.hasSuffix(".app") { add(full + "/" + s) }
            }
        }
        return items
    }

    /// Name wie im Finder: Entspricht der Dateiname dem nicht lokalisierten CFBundleDisplayName bzw. CFBundleName,
    /// gilt der Name aus InfoPlist der bevorzugten Sprache, sonst der Dateiname ohne `.app`.
    /// Andere Pfade: `FileManager.displayName`.
    public static func finderName(atPath path: String, languages: [String] = Locale.preferredLanguages) -> String {
        let file = (path as NSString).lastPathComponent
        guard file.hasSuffix(".app") else { return FileManager.default.displayName(atPath: path) }
        let base = String(file.dropLast(4))
        let keys = ["CFBundleDisplayName", "CFBundleName"]
        guard let b = Bundle(path: path), let info = b.infoDictionary, keys.contains(where: { info[$0] as? String == base }),
              let lang = Bundle.preferredLocalizations(from: b.localizations, forPreferences: languages).first else { return base }
        // InfoPlist.loctable (Sprache -> Schlüssel -> Text) oder <Sprache>.lproj/InfoPlist.strings
        let table = b.url(forResource: "InfoPlist", withExtension: "loctable")
            .flatMap { NSDictionary(contentsOf: $0)?[lang] as? [String: Any] }
            ?? b.path(forResource: "InfoPlist", ofType: "strings", inDirectory: nil, forLocalization: lang)
            .flatMap { NSDictionary(contentsOfFile: $0) as? [String: Any] }
        return keys.lazy.compactMap { table?[$0] as? String }.first { !$0.isEmpty } ?? base
    }

    /// `finderName` mit Zwischenspeicher je Pfad (Liste laufender Apps je Tastendruck); `scan` aktualisiert ihn.
    public static func displayName(atPath path: String) -> String {
        if let n = names.withLock({ $0[path] }) { return n }
        let n = finderName(atPath: path)
        names.withLock { $0[path] = n }
        return n
    }

    private static let names = OSAllocatedUnfairLock(initialState: [String: String]())
}
