import Foundation
import GibbyCore

// Selbsttests Phase 14: App-Namen wie im Finder, Ziele für hide/kill, Rückfall beim Ruhezustand.
// Nur erfundene App-Bündel im temporären Ordner und Fake-Listen laufender Apps.

@MainActor func runCorePhase14() {
    print("== core (Phase 14)")
    let dir = tempDir().appendingPathComponent("apps-\(UUID().uuidString)")

    /// Minimales App-Bündel: Info.plist plus übersetzte Namen als lproj/InfoPlist.strings oder InfoPlist.loctable.
    func makeApp(_ file: String, name: String, display: String? = nil, strings: [String: String] = [:],
                 loctable: [String: [String: String]] = [:]) -> String {
        let app = dir.appendingPathComponent(file + ".app")
        let res = app.appendingPathComponent("Contents/Resources")
        try? FileManager.default.createDirectory(at: res, withIntermediateDirectories: true)
        var info: [String: Any] = ["CFBundleName": name, "CFBundleIdentifier": "com.example." + UUID().uuidString,
                                   "CFBundlePackageType": "APPL"]
        if let display { info["CFBundleDisplayName"] = display }
        (info as NSDictionary).write(to: app.appendingPathComponent("Contents/Info.plist"), atomically: true)
        for (lang, value) in strings {
            let lproj = res.appendingPathComponent(lang + ".lproj")
            try? FileManager.default.createDirectory(at: lproj, withIntermediateDirectories: true)
            (["CFBundleName": value] as NSDictionary).write(to: lproj.appendingPathComponent("InfoPlist.strings"), atomically: true)
        }
        if !loctable.isEmpty {
            for lang in loctable.keys {
                try? FileManager.default.createDirectory(at: res.appendingPathComponent(lang + ".lproj"), withIntermediateDirectories: true)
            }
            (loctable as NSDictionary).write(to: res.appendingPathComponent("InfoPlist.loctable"), atomically: true)
        }
        return app.path
    }

    // Namenslogik
    let monitor = makeApp("Activity Monitor", name: "Activity Monitor", strings: ["de": "Aktivitätsanzeige", "en": "Activity Monitor"])
    check(AppScanner.finderName(atPath: monitor, languages: ["de-DE"]) == "Aktivitätsanzeige", "Finder-Name: deutsch aus InfoPlist.strings")
    check(AppScanner.finderName(atPath: monitor, languages: ["en-US"]) == "Activity Monitor", "Finder-Name: englisch")
    let table = makeApp("Script Editor", name: "Script Editor",
                        loctable: ["de": ["CFBundleDisplayName": "Skripteditor"], "en": ["CFBundleDisplayName": "Script Editor"]])
    check(AppScanner.finderName(atPath: table, languages: ["de"]) == "Skripteditor", "Finder-Name: aus InfoPlist.loctable")
    let renamed = makeApp("Mein Monitor", name: "Activity Monitor", strings: ["de": "Aktivitätsanzeige"])
    check(AppScanner.finderName(atPath: renamed, languages: ["de"]) == "Mein Monitor", "Umbenannte App: Dateiname wie im Finder")
    let short = makeApp("Visual Example Code", name: "Code", strings: ["de": "Code"])
    check(AppScanner.finderName(atPath: short, languages: ["de"]) == "Visual Example Code", "Bundle-Name ungleich Dateiname: Dateiname")
    let plain = makeApp("Plain", name: "Plain")
    check(AppScanner.finderName(atPath: plain, languages: ["de"]) == "Plain", "Ohne Übersetzung: Dateiname ohne .app")
    let system = "/System/Applications/Utilities/Activity Monitor.app"
    if FileManager.default.fileExists(atPath: system) {
        check(AppScanner.finderName(atPath: system, languages: ["de"]) == "Aktivitätsanzeige", "System-App: Aktivitätsanzeige (de)")
        check(AppScanner.finderName(atPath: system, languages: ["en"]) == "Activity Monitor", "System-App: Activity Monitor (en)")
    }
    let scanned = AppScanner.scan(scopes: [dir.path])
    check(scanned.contains { $0.path == monitor && $0.title == AppScanner.finderName(atPath: monitor) }
          && AppScanner.displayName(atPath: monitor) == AppScanner.finderName(atPath: monitor), "Index und Anzeige: derselbe Name")

    // Index: lokalisierter Titel, englischer Dateiname bleibt Suchbegriff
    let engine = SearchEngine(config: tempConfig())
    let p = "/System/Applications/Utilities/Activity Monitor.app"
    engine.setItems(fixtureItems().filter { $0.title != "Activity Monitor" }
                    + [SearchItem(id: p, kind: .application, title: "Aktivitätsanzeige", subtitle: p, path: p, argument: p)])
    check(top(engine, "activity") == "Aktivitätsanzeige", "activity -> Aktivitätsanzeige")
    check(top(engine, "aktiv") == "Aktivitätsanzeige", "aktiv -> Aktivitätsanzeige")

    // Ziele für hide und kill
    let own = Bundle.main.bundleIdentifier ?? "local.gibby"
    let fake = [
        RunningApp(name: "Aktivitätsanzeige", bundleID: "com.apple.ActivityMonitor", path: p),
        RunningApp(name: "Safari", bundleID: "com.apple.Safari", path: "/Applications/Safari.app", isHidden: true),
        RunningApp(name: "Helfer", bundleID: "com.example.helper", path: "/Applications/Helfer.app", isRegular: false),
        RunningApp(name: "gibby", bundleID: own, path: "/Applications/gibby.app"),
        RunningApp(name: "gibby", bundleID: "local.gibby", path: "/Applications/gibby.app"),
    ]
    check(SystemCommand.hide.targets(fake).map(\.bundleID) == ["com.apple.ActivityMonitor"], "hide: nur sichtbare Apps, ohne gibby")
    for cmd in [SystemCommand.quit, .forceQuit] {
        check(cmd.targets(fake).map(\.bundleID) == ["com.apple.ActivityMonitor", "com.apple.Safari"],
              "\(cmd.rawValue): laufende Apps mit Dock-Symbol, auch versteckte, ohne gibby")
    }
    engine.runningApps = { fake }
    check(engine.search("hide ", limit: 9).map(\.item.argument) == ["com.apple.ActivityMonitor"], "hide + Leerzeichen: nur sichtbare")
    check(engine.search("kill ", limit: 9).count == 2, "kill + Leerzeichen: nur laufende Apps")
    check(engine.search("kill activity", limit: 9).first?.item.title == "\(SystemCommand.quit.title): Aktivitätsanzeige",
          "kill activity: englischer Dateiname trifft, Titel lokalisiert")
    check(engine.search("kill-with-force aktiv", limit: 9).first?.item.argument == "com.apple.ActivityMonitor", "kill-with-force aktiv")
    check(engine.search("kill chrome", limit: 9).isEmpty, "kill: installierte, nicht laufende App fehlt")

    // Ruhezustand: pmset nur als Rückfall
    check(!SystemCommand.sleepNeedsPmset(exitCode: 0, stderr: ""), "sleep: Skript ok -> kein pmset")
    check(!SystemCommand.sleepNeedsPmset(exitCode: 1, stderr: "execution error: Not authorized to send Apple events to System Events. (-1743)"),
          "sleep: fehlendes Recht -> kein pmset (Assistent)")
    check(!SystemCommand.sleepNeedsPmset(exitCode: 1, stderr: "(-10004)"), "sleep: Rechtefehler -10004 -> kein pmset")
    check(!SystemCommand.sleepNeedsPmset(exitCode: 1, stderr: "User canceled. (-128)"), "sleep: Abbruch -> kein pmset")
    check(SystemCommand.sleepNeedsPmset(exitCode: 1, stderr: "execution error: System Events got an error. (-1708)"),
          "sleep: anderer Skriptfehler -> pmset")
    check(SystemCommand.sleepNeedsPmset(exitCode: -1, stderr: "launch failed"), "sleep: osascript startet nicht -> pmset")

    try? FileManager.default.removeItem(at: dir)
}
