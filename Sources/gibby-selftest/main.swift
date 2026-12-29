import Foundation
import GibbyCore

// Selbsttest ohne XCTest. Aufruf: gibby-selftest [core|calc|config|files]. Exit 0 nur ohne Fehler.

var failures = 0
@MainActor func check(_ ok: Bool, _ label: String) {
    print((ok ? "ok   " : "FAIL ") + label)
    if !ok { failures += 1 }
}

/// Realistische App-Liste: macOS-System-Apps plus typische Dritt-Apps (inkl. Ablenker).
let fixtureNames = [
    "App Store", "Apps", "Automator", "Books", "Calculator", "Calendar", "Chess", "Clock", "Contacts",
    "Dictionary", "FaceTime", "FindMy", "Font Book", "Freeform", "Games", "Home", "Image Capture",
    "Image Playground", "iPhone Mirroring", "Journal", "Mail", "Maps", "Messages", "Mission Control",
    "Music", "News", "Notes", "Passwords", "Phone", "Photo Booth", "Photos", "Podcasts", "Preview",
    "QuickTime Player", "Reminders", "Shortcuts", "Siri", "Stickies", "Stocks", "System Settings",
    "TextEdit", "Time Machine", "Tips", "TV", "VoiceMemos", "Weather",
    "Activity Monitor", "AirPort Utility", "Audio MIDI Setup", "Bluetooth File Exchange", "ColorSync Utility",
    "Console", "Digital Color Meter", "Disk Utility", "Grapher", "Magnifier", "Migration Assistant",
    "Print Center", "Screen Sharing", "Screenshot", "Script Editor", "System Information", "Terminal",
    "VoiceOver Utility", "Finder",
    "1Password", "Docker", "Firefox", "Google Chrome", "iTerm", "Nextcloud", "Safari", "Tailscale", "UTM",
    "Visual Studio Code", "zoom.us", "Adobe Photoshop 2025", "Adobe Illustrator 2025", "Slack", "Spotify",
    "Microsoft Word", "Microsoft Excel", "Xcode",
]

func fixtureItems() -> [SearchItem] {
    fixtureNames.map { n in
        let p = "/Applications/\(n).app"
        return SearchItem(id: p, kind: .application, title: n, subtitle: p, path: p, argument: p)
    }
}

func tempConfig() -> EngineConfig {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("gibby-selftest-\(UUID().uuidString)")
    return EngineConfig(appScopes: [], dataDirectory: dir)
}

func top(_ e: SearchEngine, _ q: String) -> String? { e.search(q, limit: 9).first?.item.title }

@MainActor func runCore() {
    print("== core")
    let engine = SearchEngine(config: tempConfig())
    engine.setItems(fixtureItems())
    let cases: [(String, String)] = [
        ("saf", "Safari"), ("gc", "Google Chrome"), ("mc", "Mission Control"),
        ("msnctl", "Mission Control"), ("termnial", "Terminal"), ("vsc", "Visual Studio Code"),
        ("sys", "System Settings"), ("ffox", "Firefox"),
    ]
    for (q, want) in cases {
        let got = top(engine, q)
        let list = engine.search(q, limit: 4).map(\.item.title).joined(separator: ", ")
        check(got == want, "\(q) -> \(want) (Platz 1: \(got ?? "-"); Top 4: \(list))")
    }

    // ps -> Photoshop: ohne Lernen Top 5, nach 1x recordSelection Platz 1 (temporäres dataDirectory)
    let photoshop = "/Applications/Adobe Photoshop 2025.app"
    let psCfg = tempConfig()
    let ps = SearchEngine(config: psCfg)
    ps.setItems(fixtureItems())
    let top5 = ps.search("ps", limit: 5).map(\.item.id)
    check(top5.contains(photoshop), "ps -> Adobe Photoshop 2025 ohne Lernen in Top 5 (\(top5.map { ($0 as NSString).lastPathComponent }))")
    ps.recordSelection(query: "ps", itemID: photoshop)
    ps.flush()
    check(ps.search("ps", limit: 9).first?.item.id == photoshop, "ps -> Adobe Photoshop 2025 nach 1x recordSelection Platz 1")
    try? FileManager.default.removeItem(at: psCfg.dataDirectory)

    // Zusätze aus der Schnittstelle
    check(top(engine, "control") == "Mission Control", "control -> Mission Control (Wortpräfix)")
    let calc = engine.search("15*3", limit: 9).first
    check(calc?.item.kind == .calculator && calc?.item.argument == "45", "15*3 -> Rechner zuerst")
    let fb = engine.search("qqxzzv", limit: 9)
    // Phase 4: nur noch die Standardsuchmaschine als Fallback
    check(fb.map(\.item.id) == ["fallback:ddg"] && fb.allSatisfy { $0.item.kind == .fallbackWebSearch },
          "0 Treffer -> nur Standardsuchmaschine DuckDuckGo (\(fb.map(\.item.id)))")
    check(engine.search("", limit: 9).isEmpty, "leere Eingabe -> keine Treffer")

    // Latching + Persistenz
    let cfg = tempConfig()
    let e1 = SearchEngine(config: cfg)
    e1.setItems(fixtureItems())
    let before = top(e1, "c")
    e1.recordSelection(query: "c", itemID: "/Applications/Google Chrome.app")
    check(top(e1, "c") == "Google Chrome", "Latching: c -> Google Chrome (vorher \(before ?? "-"))")
    e1.flush()
    let e2 = SearchEngine(config: cfg)
    e2.setItems(fixtureItems())
    check(top(e2, "c") == "Google Chrome", "Latching persistiert in knowledge.json")
    try? FileManager.default.removeItem(at: cfg.dataDirectory)

    // Kaputte knowledge.json -> Sicherung nach knowledge.json.bak, Start mit leerem Wissen
    let brokenCfg = tempConfig()
    let fm = FileManager.default
    try? fm.createDirectory(at: brokenCfg.dataDirectory, withIntermediateDirectories: true)
    let kURL = brokenCfg.dataDirectory.appendingPathComponent("knowledge.json")
    try? Data("{kaputt".utf8).write(to: kURL)
    let e3 = SearchEngine(config: brokenCfg)
    let bak = brokenCfg.dataDirectory.appendingPathComponent("knowledge.json.bak")
    check(fm.fileExists(atPath: bak.path) && e3.knowledgeCounts.frecency == 0, "kaputte knowledge.json -> .bak existiert, Wissen leer")

    // Unbekannte ID (z. B. Rechner, Websuche) -> kein Eintrag
    e3.setItems(fixtureItems())
    e3.recordSelection(query: "15*3", itemID: "calc:45")
    e3.recordSelection(query: "xyz", itemID: "fallback:google")
    check(e3.knowledgeCounts == (0, 0), "unbekannte ID -> kein Eintrag")

    // Kappung: höchstens 500 Latch-Schlüssel
    for i in 0..<520 { e3.recordSelection(query: "q\(i)", itemID: "/Applications/Safari.app") }
    e3.flush()
    check(e3.knowledgeCounts.latch == 500, "Latch-Schlüssel gekappt auf 500 (\(e3.knowledgeCounts.latch))")
    try? fm.removeItem(at: brokenCfg.dataDirectory)

    // Echte Apps indexieren (nur Plausibilität)
    var realCfg = tempConfig()
    realCfg.appScopes = EngineConfig.default.appScopes
    let real = SearchEngine(config: realCfg)
    real.reindexApplications()
    let hit = real.search("saf", limit: 9).first?.item
    check(hit?.kind == .application, "reindexApplications findet Apps (saf -> \(hit?.title ?? "-"), \(hit?.path ?? "-"))")
}

@MainActor func runCalc() {
    print("== calc")
    let en = Locale(identifier: "en_US_POSIX")
    func val(_ s: String) -> Double? { Calculator.evaluate(s, locale: en)?.value }
    func near(_ a: Double?, _ b: Double) -> Bool { a.map { abs($0 - b) < 1e-9 } ?? false }
    check(near(val("15*3"), 45), "15*3 = 45")
    check(near(val("2^10"), 1024), "2^10 = 1024")
    check(near(val("1,5+1"), 2.5), "1,5+1 = 2.5")
    check(near(val("1.5+1"), 2.5), "1.5+1 = 2.5")
    check(near(val("(2+3)*4"), 20), "(2+3)*4 = 20")
    check(near(val("=sqrt(16)"), 4), "=sqrt(16) = 4")
    check(val("10/0") == nil, "10/0 ohne Treffer")
    check(val("abc") == nil, "abc ohne Treffer")
    check(val("42") == nil, "reine Zahl ohne Treffer")
    check(val("sqrt(16)") == nil, "Funktion ohne = ohne Treffer")
    check(near(val("-2^2"), -4), "-2^2 = -4")
    check(near(val("2^3^2"), 512), "2^3^2 = 512 (rechtsassoziativ)")
    check(Calculator.evaluate("1,5+1", locale: Locale(identifier: "de_DE"))?.display == "2,5", "Anzeige de_DE 2,5")
    let big = Calculator.evaluate("1000*1000", locale: en)
    check(big?.display == "1,000,000" && big?.copyValue == "1000000", "Gruppierung nur in Anzeige")
}

let mode = CommandLine.arguments.dropFirst().first ?? "all"
// Feste Sprache, Override-Dateien nur im temporären Ordner
L10n.directory = tempDir().appendingPathComponent("lang")
L10n.set(language: "de")
if mode == "core" || mode == "all" { runCore() }
if mode == "core" || mode == "all" { runCorePhase2() }
if mode == "core" || mode == "all" { runCorePhase3() }
if mode == "core" || mode == "all" { runCorePhase4() }
if mode == "core" || mode == "all" { runCorePhase5() }
if mode == "core" || mode == "all" { runCorePhase6() }
if mode == "core" || mode == "all" { runCorePhase8() }
if mode == "core" || mode == "all" { runCorePhase9() }
if mode == "core" || mode == "all" { runCorePhase10() }
if mode == "core" || mode == "all" { runCorePhase10r2() }
if mode == "core" || mode == "all" { runCorePhase11() }
if mode == "core" || mode == "all" { runCorePhase12() }
if mode == "core" || mode == "all" { runCorePhase13() }
if mode == "core" || mode == "all" { runCorePhase14() }
if mode == "core" || mode == "all" { runCorePhase15() }
if mode == "core" || mode == "all" { runCorePhase16() }
if mode == "core" || mode == "all" { runCorePhase17() }
if mode == "core" || mode == "all" { runCorePhase18() }
if mode == "core" || mode == "all" { runCorePhase19() }
if mode == "core" || mode == "all" { runCorePhase20() }
if mode == "core" || mode == "all" { runCorePhase21() }
if mode == "core" || mode == "all" { runCorePhase22() }
if mode == "core" || mode == "all" { runCorePhase23() }
if mode == "core" || mode == "all" { runCorePhase25() }
if mode == "core" || mode == "all" { runCorePhase26() }
if mode == "core" || mode == "all" { runCorePhase28() }
if mode == "core" || mode == "all" { runCorePhase29() }
if mode == "core" || mode == "all" { runCorePhase30() }
if mode == "core" || mode == "all" { runCorePhase31() }
if mode == "core" || mode == "all" { runCorePhase32() }
if mode == "core" || mode == "all" { runCorePhase33() }
if mode == "core" || mode == "all" { runCorePhase34() }
if mode == "core" || mode == "all" { runCorePhase35() }
if mode == "core" || mode == "all" { runCorePhase36() }
if mode == "calc" || mode == "all" { runCalc() }
if mode == "calc" || mode == "all" { runCalcPhase27() }
if mode == "config" || mode == "all" { runConfig() }
if mode == "config" || mode == "all" { runConfigPhase4() }
if mode == "config" || mode == "all" { runConfigPhase5() }
if mode == "config" || mode == "all" { runConfigPhase16() }
if mode == "files" || mode == "all" { runFiles() }
print(failures == 0 ? "PASS" : "FAILURES: \(failures)")
exit(failures == 0 ? 0 : 1)
