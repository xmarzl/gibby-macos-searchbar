import AppKit
import GibbyCore

/// Was ein Bild zeigt. Fenster: fertige Aufnahme plus Mauszeiger.
enum Visual {
    case empty
    case bar(BarState, alpha: CGFloat, scale: CGFloat)
    case large(String)
    case window(id: String, image: CGImage, size: CGSize, pointer: CGPoint?, pressed: Bool, alpha: CGFloat, buttons: [Bool])
}

struct Step {
    let visual: Visual
    let seconds: Double
}

/// Echte Suche (Router, Provider) je Eingabe: erste Antwort (sofort) und letzte (nach den Hintergrund-Läufen).
@MainActor
enum Search {
    private static var cache: [String: (first: [SearchResult], final: [SearchResult])] = [:]
    static var generation = 0

    final class Box: @unchecked Sendable {
        let lock = NSLock()
        var updates: [[SearchResult]] = []
        var last = Date()
        func add(_ r: [SearchResult]) { lock.lock(); updates.append(r); last = Date(); lock.unlock() }
        var snapshot: ([[SearchResult]], Date) { lock.lock(); defer { lock.unlock() }; return (updates, last) }
    }

    static func run(_ q: String) -> (first: [SearchResult], final: [SearchResult]) {
        let key = "\(generation)|" + q
        if let hit = cache[key] { return hit }
        let e = Demo.engine!
        let route = e.route(q)
        // Nie echte Dateien: Datei-Keywords und Datei-Vorschläge sind in der Demo verboten
        if case .files = route { fatalError("Dateisuche in der Demo: \(q)") }
        precondition(!["open", "find"].contains(q.trimmingCharacters(in: .whitespaces).lowercased()), "Datei-Vorschläge: \(q)")
        let box = Box()
        let token = e.searchAsync(q, limit: Theme().rowCount) { box.add($0) }
        var background = false
        switch route {
        case .mail, .music, .passwords, .dictionary, .workflow: background = true
        default: break
        }
        if background {
            let start = Date()
            while true {
                RunLoop.main.run(until: Date().addingTimeInterval(0.02))
                let (u, last) = box.snapshot
                if u.count >= 2, Date().timeIntervalSince(last) > 0.4 { break }
                if Date().timeIntervalSince(start) > 4 { break }
            }
        }
        token.cancel()
        let u = box.snapshot.0
        let r = (first: u.first ?? [], final: u.last ?? [])
        cache[key] = r
        return r
    }
}

/// Ablauf einer Szene: Tippen, Pfeiltasten, Enter, Fenster. Zeiten in Sekunden.
@MainActor
final class Timeline {
    let dark: Bool
    let bar: Bar
    var steps: [Step] = []
    var state = BarState()
    private var rng: UInt64 = 0x9E3779B97F4A7C15

    init(dark: Bool, bar: Bar) {
        self.dark = dark
        self.bar = bar
    }

    var duration: Double { steps.reduce(0) { $0 + $1.seconds } }

    func add(_ v: Visual, _ s: Double) { steps.append(Step(visual: v, seconds: s)) }
    func show(_ s: Double) { add(.bar(state, alpha: 1, scale: 1), s) }
    func empty(_ s: Double) { add(.empty, s) }

    /// Warten mit blinkender Einfügemarke.
    func hold(_ s: Double) {
        var left = s, on = true
        while left > 0.001 {
            let d = min(0.53, left)
            var st = state
            st.caret = on
            add(.bar(st, alpha: 1, scale: 1), d)
            left -= d
            on.toggle()
        }
    }

    private func jitter() -> Double {
        rng = rng &* 6364136223846793005 &+ 1442695040888963407
        return Double(rng >> 33) / Double(1 << 31)
    }

    /// Hotkey: Leiste blendet ein (Motion.fast = 0,12 s, leicht skaliert wie `animateIn`).
    func open(query: String = "", settle: Double = 0.25) {
        state = BarState(query: query)
        if !query.isEmpty { state.results = Search.run(query).final }
        for (i, a) in [0.25, 0.5, 0.75].enumerated() {
            add(.bar(state, alpha: a, scale: 0.96 + 0.04 * CGFloat(i + 1) / 4), 0.04)
        }
        show(settle)
    }

    /// Enter, Esc oder eine Aktion schließt die Leiste (sofort, wie `hide`).
    func close(_ after: Double = 0.6) {
        state = BarState()
        empty(after)
    }

    /// Zeichen für Zeichen tippen; die Liste aktualisiert sich live aus der Suche.
    func type(_ text: String, speed: Double = 1) {
        let chars = Array(text)
        for (i, c) in chars.enumerated() {
            state.query.append(c)
            state.placeholder = nil
            let r = Search.run(state.query)
            state.results = r.first
            state.selected = 0
            state.caret = true
            let last = i == chars.count - 1
            show((0.075 + 0.07 * jitter()) / speed)
            if last, r.final.map(\.item.id) != r.first.map(\.item.id) || r.final.map(\.item.subtitle) != r.first.map(\.item.subtitle) {
                show(0.3)
                state.results = r.final
                show(0.05)
            }
        }
    }

    /// Schnelles Tippen mit festem Abstand (Zwischenzustände nur kurz sichtbar).
    func typeFast(_ text: String, interval: Double) {
        for c in text {
            state.query.append(c)
            state.results = Search.run(state.query).final
            state.selected = 0
            state.caret = true
            show(interval)
        }
    }

    /// Cmd+A und Löschen.
    func clear() {
        state.query = ""
        state.results = []
        state.selected = 0
        show(0.25)
    }

    func down(_ n: Int = 1, pause: Double = 0.45) {
        for _ in 0..<n {
            state.selected = min(state.selected + 1, state.results.count - 1)
            show(pause)
        }
    }

    /// Text setzen wie `complete` (Verlauf, Tab, Enter auf Keyword).
    func complete(_ text: String) {
        state.query = text
        state.placeholder = nil
        state.results = Search.run(text).final
        state.selected = 0
        show(0.05)
    }

    /// Cmd+Pfeil rechts: Aktionsliste zum gewählten Treffer (`openActions` / `filterActions`).
    func actions() {
        let item = state.results[state.selected].item
        guard let found = Demo.engine.actionList(for: item) else { fatalError("keine Aktionen für \(item.title)") }
        state.placeholder = L10n.t("app.actions.placeholder", ["title": item.title])
        state.query = ""
        state.results = found.actions.map { a in
            let icon: ItemIcon = if case .openWithApp(let path) = a.kind { .file(path: path) } else { .symbol(a.symbol) }
            return SearchResult(item: SearchItem(id: "action:" + a.id, kind: .keyword, title: a.title, subtitle: found.subject.display,
                                                 path: nil, argument: "", action: .autocomplete(""), icon: icon, confirm: a.confirm),
                                score: 0)
        }
        state.selected = 0
        show(0.05)
    }

    func status(_ text: String?, _ s: Double) {
        state.status = text
        show(s)
    }
}

/// Szenen in README-Reihenfolge. Jede Szene ist für hell und dunkel gleich (Suche gecacht).
@MainActor
enum Scenes {
    struct Scene {
        let name: String
        let build: (Timeline) -> Void
    }

    static let calcExpressions = ["12*7+3", "= sqrt(144)", "= 2^10", "= sin(pi/2)", "= round(pi*100)/100", "= cos(dtor(60))",
                                  "= log2(1024)", "= rtod(pi)", "= (12*7)/3 + 2^4"]

    static var all: [Scene] {
        [
            Scene(name: "hero") { t in
                t.empty(0.8); t.open(); t.type("saf"); t.hold(2.4); t.close(1.2)
            },
            Scene(name: "calculator") { t in
                t.empty(0.2)
                for e in calcExpressions {
                    t.open(settle: 0.15)
                    if e.hasPrefix("= ") {
                        // Erweitert: „= “, kurze Pause, dann schnell tippen (Zwischenzustände nur kurz)
                        t.type("= ", speed: 1.6)
                        t.show(0.2)
                        t.typeFast(String(e.dropFirst(2)), interval: 0.026)
                    } else {
                        t.type(e, speed: 1.3)   // einfache Rechnung: Live-Ergebnis beim Tippen
                    }
                    t.hold(1.6)
                    t.close(0.15)   // Enter kopiert das Ergebnis, die Leiste schließt
                }
                t.empty(0.2)
            },
            Scene(name: "web-search") { t in
                t.empty(0.4); t.open(); t.type("wiki swift"); t.hold(1.3)
                t.clear(); t.type("maps berlin"); t.hold(1.3)
                t.clear(); t.type("duck"); t.hold(1.0)
                t.complete("duck "); t.type("macos tips"); t.hold(1.3); t.close()
            },
            Scene(name: "clipboard") { t in
                t.empty(0.4); t.open(); t.type("clip "); t.hold(1.5); t.down(2); t.hold(1.0); t.close()
            },
            Scene(name: "snippets") { t in
                t.empty(0.4); t.open(); t.type("snip "); t.hold(1.5); t.type("meet"); t.hold(1.5); t.close()
            },
            Scene(name: "workflows") { t in
                Scenes.runUUID()
                t.empty(0.4); t.open(); t.type("uuid"); t.hold(1.2)
                t.status(L10n.t("app.workflow.running", ["name": L10n.t("workflow.example.uuid")]), 0.5)
                t.close(0.5)
                t.open(); t.type("clip "); t.hold(1.8); t.close()
            },
            Scene(name: "actions") { t in
                t.empty(0.4); t.open(); t.type("safari"); t.hold(0.9)
                t.actions(); t.hold(1.4); t.down(2); t.hold(0.7); t.close()
            },
            Scene(name: "contacts") { t in
                t.empty(0.4); t.open(); t.type("contact anna"); t.hold(1.2)
                t.actions(); t.hold(1.6); t.close()
            },
            Scene(name: "music") { t in
                t.empty(0.4); t.open(); t.type("music "); t.hold(1.3); t.down(1); t.hold(0.5)
                t.clear(); t.type("music jazz"); t.hold(1.4); t.close()
            },
            Scene(name: "passwords") { t in
                t.empty(0.4); t.open(); t.type("pass "); t.hold(1.0); t.type("mail"); t.hold(1.1)
                t.status(L10n.t("app.pass.fetching", ["name": PasswordProviderID.onePassword.title]), 0.4)
                t.status(L10n.t("app.pass.copied.password", ["seconds": "30"]), 1.8)
                t.close()
            },
            Scene(name: "mail") { t in
                t.empty(0.4); t.open(); t.type("mail invoice"); t.hold(1.6); t.down(1); t.hold(0.6); t.close()
            },
            Scene(name: "ssh") { t in
                t.empty(0.4); t.open(); t.type("ssh "); t.hold(1.2); t.type("anna@example.com"); t.hold(1.3); t.close()
            },
            Scene(name: "system") { t in
                t.empty(0.4); t.open(); t.type("kill "); t.hold(1.3)
                t.clear(); t.type("hide "); t.hold(1.2)
                t.clear(); t.type("sleep"); t.hold(1.4); t.close(0.4)
            },
            Scene(name: "large-type") { t in
                t.empty(0.4); t.open(); t.type("anna"); t.hold(1.1)
                let item = t.state.results[t.state.selected].item
                guard let text = Demo.engine.largeText(for: item) else { fatalError("kein Text für große Schrift") }
                t.state = BarState()
                t.add(.large(text), 2.6)
                t.empty(0.6)
            },
            Scene(name: "dictionary") { t in
                t.empty(0.4); t.open(); t.type("define serendipity"); t.hold(1.8); t.close()
            },
            Scene(name: "history") { t in
                t.empty(0.4); t.open(); t.hold(0.6)
                for q in Demo.engine.historyEntries().prefix(3) { t.complete(q); t.hold(1.0) }
                t.close()
            },
            Scene(name: "settings") { t in Tour.settings(t) },
            Scene(name: "setup") { t in Tour.setup(t) },
        ]
    }

    private static var uuidDone = false

    /// Beispiel-Workflow wirklich ausführen; die Ausgabe landet wie beim Kopieren im Verlauf der Zwischenablage.
    static func runUUID() {
        guard !uuidDone, let w = Demo.engine.workflows.item(id: "example-uuid") else { return }
        uuidDone = true
        let run = WorkflowRunner.run(w, argument: nil, in: Demo.engine.workflows.folder(id: w.id))
        precondition(run.status == .ok, "uuid: \(run.status)")
        Demo.engine.clipboard.record(.text(run.output.trimmingCharacters(in: .whitespacesAndNewlines)), app: nil,
                                     config: ConfigStore.shared.config.clipboard)
        Demo.engine.clipboard.flush()
        Search.generation += 1
    }
}
