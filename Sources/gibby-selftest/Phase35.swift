import Foundation
import GibbyCore

// Selbsttests Phase 35: versteckte Dateien in open/find (Speicher-Index von ~, Punkt wird beim Vergleich ignoriert).

@MainActor func runCorePhase35() {
    print("== core (Phase 35: versteckte Dateien)")
    let fm = FileManager.default

    let home = tempDir()
    for d in [".config/tool", "Docs", "node_modules/.bin"] { try? fm.createDirectory(at: home.appendingPathComponent(d), withIntermediateDirectories: true) }
    try? Data("x".utf8).write(to: home.appendingPathComponent(".zshrc_selftest"))
    try? Data("x".utf8).write(to: home.appendingPathComponent(".config/tool/settings.json"))
    try? Data("x".utf8).write(to: home.appendingPathComponent("Docs/open.txt"))
    let scanned = Set(HiddenSearch.scan(root: home.path).map { ($0 as NSString).lastPathComponent })
    check(scanned == [".zshrc_selftest", ".config", "tool", "settings.json"],
          "p35: Scan nur Pfade mit Punkt-Namen, node_modules übersprungen (\(scanned.sorted()))")
    check(HiddenSearch.matches(".zshrc_selftest", ["zsh"]) && HiddenSearch.matches(".zshrc", [".zs"])
          && HiddenSearch.matches(".my-config", ["config"]) && !HiddenSearch.matches(".zshrc", ["rc"]),
          "p35: Namensvergleich ohne führenden Punkt")

    // Ende-zu-Ende im echten Home: kurzlebige Punkt-Datei, Spotlight kennt sie nicht
    let tag = "gibbyhid" + UUID().uuidString.prefix(8).lowercased()
    let hid = fm.homeDirectoryForCurrentUser.appendingPathComponent("." + tag)
    try? Data("x".utf8).write(to: hid)
    let (e, dir) = engine { _ in }
    HiddenIndex.refreshHome()
    let found = (0..<30).lazy.map { _ -> [SearchResult] in
        let u = Updates()
        _ = e.searchAsync("open \(tag)", limit: 9) { u.add($0) }
        let r = u.done.wait(timeout: .now() + 2) == .success ? u.list[1] : []
        if r.isEmpty { Thread.sleep(forTimeInterval: 0.5) }
        return r
    }.first { !$0.isEmpty } ?? []
    check(found.first?.item.path == hid.path, "p35: open <name ohne Punkt> findet versteckte Datei im Home (\(found.count))")
    let t0 = ContinuousClock().now
    let u1 = Updates()
    _ = e.searchAsync("find \(tag)", limit: 9) { u1.add($0) }
    check(u1.done.wait(timeout: .now() + 2) == .success && ContinuousClock().now - t0 < .milliseconds(300),
          "p35: versteckte Suche aus dem Speicher < 300 ms")
    let (off, offDir) = engine { $0.fileSearch.showHidden = false }
    let u2 = Updates()
    _ = off.searchAsync("open \(tag)", limit: 9) { u2.add($0) }
    let none = u2.done.wait(timeout: .now() + 2) == .success ? u2.list[1] : []
    check(none.isEmpty, "p35: showHidden aus -> keine versteckten Treffer")
    try? fm.removeItem(at: hid)
    for d in [dir, offDir, home] { try? fm.removeItem(at: d) }

    // Echter Workflow leo (nur wenn eingetragen): „leo hase“ -> hare, live von LEO
    let leo = EngineConfig.default.dataDirectory.appendingPathComponent("workflows/leo/workflow.json")
    if fm.fileExists(atPath: leo.path) {
        let real = SearchEngine(config: .default)
        let u = Updates()
        _ = real.searchAsync("leo hase", limit: 9) { u.add($0) }
        var hits: [SearchResult] = []
        for _ in 0..<150 where !hits.contains(where: { $0.item.title.hasPrefix("hare") }) {   // bis zu 30 s
            Thread.sleep(forTimeInterval: 0.2)
            hits = u.list.last ?? []
        }
        check(hits.contains { $0.item.title.hasPrefix("hare") }, "p35: leo hase -> hare (\(hits.map(\.item.title)))")
    } else {
        print("skip p35: Workflow leo nicht eingetragen")
    }
}
