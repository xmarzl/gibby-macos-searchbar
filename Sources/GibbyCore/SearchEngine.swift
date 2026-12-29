import Foundation
import os

/// Suchkern. Suche läuft auf einem unveränderlichen Snapshot; der Lock schützt nur den
/// Zeigertausch (Nanosekunden), nie die Suche selbst.
public final class SearchEngine: @unchecked Sendable {
    struct Entry: Sendable {
        let item: SearchItem
        let names: [NormalizedName]
        let lengthMalus: Double
    }

    struct State: Sendable {
        var entries: [Entry] = []
        var knowledge = Knowledge()
        /// Ausschlüsse des letzten `reindexApplications`, nil ohne Scan.
        var indexedExclusions: Exclusions?
        /// Zuletzt angewandte Lern-Einstellungen; Änderung = sofort kürzen und speichern.
        var learning = LearningConfig()
        /// Gelernte IDs nach Frecency, neu berechnet beim Laden und bei jeder Änderung des Wissens.
        var ranked: [String] = []
        /// Apps im Index nach ID (für Vorschläge bei leerer Eingabe).
        var apps: [String: SearchItem] = [:]

        mutating func rerank() { ranked = knowledge.ranked(now: Date().timeIntervalSince1970) }
    }

    private let config: EngineConfig
    private let state: OSAllocatedUnfairLock<State>
    private let saveQueue = DispatchQueue(label: "gibby.knowledge.save")
    /// Seriell: höchstens eine Spotlight-Abfrage gleichzeitig, eine abgebrochene endet per MDQueryStop.
    private let fileQueue = DispatchQueue(label: "gibby.files", qos: .userInitiated)
    /// Neueste Datei-Anfrage. Neue Anfrage verdrängt und cancelt die alte.
    private let files = OSAllocatedUnfairLock(initialState: FileState())

    struct FileState: Sendable {
        var latest: SearchToken?      // zuletzt angefragt, auch wenn schon in Arbeit
        var pending: FileRequest?     // wartet auf die Queue
    }

    /// Leerer `text` = Vorschläge (zuletzt benutzte Dateien), gemischt mit `base`.
    struct FileRequest: Sendable {
        let token: SearchToken
        let scope: FileScope
        let text: String
        let limit: Int
        let excludedKinds: [String]
        let exclusions: Exclusions
        let base: [SearchResult]
        let onUpdate: @Sendable ([SearchResult]) -> Void
        /// Gesetzt bei Pfad-Eingabe (open/find): Keyword für die Vervollständigung.
        var pathKeyword: String? = nil
        var showHidden = false
    }

    static let recentLimit = 10

    /// Scores neben der App-Qualität (App exakt ~0.97–1, Präfix ~0.87–0.9, Wortpräfix ~0.8).
    enum Score {
        static let exactKeyword = 3.0      // exaktes Keyword schlägt jede App, außer einer exakt gleichnamigen
        static let exactWebKeyword = 0.95  // Websuche (oder Keyword mit gleichnamiger App) exakt: unter der App, über App-Präfix
        static let keywordPrefixMax = 0.84 // Keyword-Präfix nie über App-Präfix
        static let topFile = 0.86          // Datei-Vorschläge unter App-Präfix
        static let recentFile = 0.85
        static let suggestion = 1.0        // Vorschläge bei leerer Eingabe
    }
    private var knowledgeURL: URL { config.dataDirectory.appendingPathComponent("knowledge.json") }

    private let store: ConfigStore

    /// Zwischenablage-Verlauf unter `<dataDirectory>/clipboard`. Die App nimmt auf, die Suche liest.
    public let clipboard: ClipboardStore

    /// Workflows unter `<dataDirectory>/workflows`.
    public let workflows: WorkflowStore
    /// Zuletzt gelaufene Ergebnisliste (ein Eintrag) und neuester Live-Lauf.
    private let lists = OSAllocatedUnfairLock(initialState: (list: WorkflowList?.none, latest: SearchToken?.none))

    /// Laufende Apps für hide/quit/forcequit. Die App setzt das, der Kern bleibt AppKit-frei.
    public var runningApps: @Sendable () -> [RunningApp] = { [] }

    /// Kontakte (Funktion „contacts“). Die App füllt den Index aus dem Adressbuch.
    public let contacts = ContactIndex()

    /// Musik-App (setzt die App). Ohne Player gibt es kein Musik-Keyword.
    public var music: MusicPlayer?
    /// Zuletzt gelesener Titel und letzte Mediathek-Suche; `latest` = neuester Lauf.
    private let musicState = OSAllocatedUnfairLock(initialState: MusicState())
    private let musicQueue = DispatchQueue(label: "gibby.music", qos: .userInitiated)

    /// `error`: Fehler des letzten Laufs zur Eingabe (nur zum Anzeigen, nie als Treffer gecacht).
    /// `authorized`: zuletzt im Hintergrund geprüftes Recht, nil = noch nicht geprüft.
    struct MusicState: Sendable {
        var now: NowPlaying?
        var hits: (query: String, items: [MusicHit])?
        var error: (query: String, error: MusicError)?
        var authorized: Bool?
        var latest: SearchToken?
    }

    /// Mails (Funktion „mail“): Recht prüfen (Festplattenvollzugriff, setzt die App) und Suche in den Mail-Dateien,
    /// für Tests austauschbar. Beides läuft nur auf `mailQueue`, nie auf dem Hauptthread. Ohne Recht: keine Suche.
    public var mailAccess: @Sendable () -> Bool = { false }
    /// Suchlauf: Text, Mail-Einstellungen (Zeitbudget, Trefferlimit; live aus der Config), Abbruch, Zwischenstand
    /// (Treffer bis jetzt). Nur vollständige Ergebnisse werden für dieselbe Eingabe und dieselben Einstellungen weiterverwendet.
    public var mailRunner: @Sendable (String, MailConfig, () -> Bool, ([MailMessage]) -> Void) -> MailLookup = {
        MailSearch.lookup($0, config: $1, isCancelled: $2, progress: $3)
    }
    /// Suchlauf mit Standard-Einstellungen (Tests); Setzen ersetzt `mailRunner` und ignoriert die Einstellungen.
    public var mailScan: @Sendable (String, () -> Bool, ([MailMessage]) -> Void) -> MailLookup {
        get { { [run = mailRunner] in run($0, MailConfig(), $1, $2) } }
        set { mailRunner = { text, _, cancelled, progress in newValue(text, cancelled, progress) } }
    }
    /// Suchlauf ohne Zwischenstände (Tests).
    public var mailLookup: @Sendable (String, () -> Bool) -> MailLookup {
        get { { [scan = mailScan] in scan($0, $1, { _ in }) } }
        set { mailScan = { text, cancelled, _ in newValue(text, cancelled) } }
    }
    /// Kurzform von `mailLookup` (Tests): Treffer, leer = nichts gefunden, nil = unvollständig (Zeitbudget vorbei).
    public var mailSearch: @Sendable (String, () -> Bool) -> [MailMessage]? {
        get { { [lookup = mailLookup] in let l = lookup($0, $1); return l.cacheable ? l.hits : nil } }
        set { mailLookup = { MailLookup(newValue($0, $1)) } }
    }
    /// Letzte Treffer nur im Speicher, nie auf Platte; `latest` = neuester Lauf.
    private let mailState = OSAllocatedUnfairLock(initialState: MailState())
    private let mailQueue = DispatchQueue(label: "gibby.mail", qos: .userInitiated)
    static let mailDebounce: TimeInterval = 0.2

    /// `authorized`: zuletzt im Hintergrund geprüftes Recht, nil = noch nicht geprüft.
    struct MailState: Sendable {
        var result: (query: String, lookup: MailLookup)?
        /// Zeitbudget und Limit des Laufs zu `result`.
        var settings: [Int] = []
        var authorized: Bool?
        var latest: SearchToken?
    }

    /// Wörterbuch (setzt die App, z. B. `Definitions.lookup`; für Tests austauschbar). Ohne gibt es kein Keyword `define`.
    /// Läuft nur auf `dictionaryQueue`, nie auf dem Hauptthread.
    public var dictionary: (@Sendable (String) -> String?)?
    /// Letzte Abfrage (Eingabe und Definition, nil = kein Eintrag); `latest` = neuester Lauf.
    private let dictionaryState = OSAllocatedUnfairLock(initialState: DictionaryState())
    private let dictionaryQueue = DispatchQueue(label: "gibby.dictionary", qos: .userInitiated)
    static let dictionaryDebounce: TimeInterval = 0.15

    struct DictionaryState: Sendable {
        var hit: (query: String, definition: String?)?
        var latest: SearchToken?
    }

    /// Übersetzungsdienste (setzt die App, z. B. `DeepLProvider`; für Tests Fakes). Ohne Dienst kein Keyword.
    /// `translate` läuft nur auf `translationQueue`, nie auf dem Hauptthread.
    public var translationProviders: [TranslationProvider] = []
    /// Letzte Antwort (nur im Speicher, nie auf Platte, nie gelernt); `latest` = neuester Lauf.
    private let translationState = OSAllocatedUnfairLock(initialState: TranslationState())
    private let translationQueue = DispatchQueue(label: "gibby.translation", qos: .userInitiated)

    /// `result`: Antwort oder Fehler zur Anfrage. Fehler nur zum Anzeigen, die nächste Suche fragt neu.
    struct TranslationState: Sendable {
        var result: (request: TranslationRequest, result: Result<TranslationAnswer, TranslationError>)?
        var latest: SearchToken?
    }

    /// Suchverlauf unter `<dataDirectory>/history.json`. Aufnehmen nur über `recordHistory`.
    public let history: SearchHistory

    /// Passwort-Manager (setzt die App). Ohne Anbieter gibt es kein Passwort-Keyword.
    public var passwordProviders: [PasswordProvider] = []
    /// Listen nur im Speicher, höchstens `passwordCacheSeconds` alt; Sperren verwirft alles.
    private let passwordState = OSAllocatedUnfairLock(initialState: PasswordState())
    /// Liste geladen, entsperrt oder gesperrt (Einstellungen frischen den Status auf).
    public static let passwordsDidChange = Notification.Name("GibbyPasswordsDidChange")
    /// Gesperrt (Listen und Sitzungen verworfen). Die App leert dann eine noch von ihr belegte Zwischenablage.
    /// `userInfo["provider"]` (rawValue): nur dieser Anbieter; fehlt = alle (`lockedProvider`).
    public static let passwordsDidLock = Notification.Name("GibbyPasswordsDidLock")
    /// Anbieter einer `passwordsDidLock`-Meldung, nil = alle gesperrt.
    public static func lockedProvider(_ note: Notification) -> PasswordProviderID? {
        (note.userInfo?["provider"] as? String).flatMap(PasswordProviderID.init(rawValue:))
    }
    static let passwordCacheSeconds: TimeInterval = 600
    /// Ohne Liste: Zustand höchstens so lange merken, mit Text nicht bei jedem Tastendruck neu fragen.
    static let passwordRetrySeconds: TimeInterval = 30

    struct PasswordState: Sendable {
        var index: [PasswordProviderID: PasswordIndex] = [:]
        var status: [PasswordProviderID: (status: PasswordStatus, at: Date)] = [:]
        var loading: Set<PasswordProviderID> = []
        /// Fehler des letzten Abgleichs (`bw sync`), nur zum Anzeigen.
        var notice: [PasswordProviderID: String] = [:]
        var lastUse = Date()
        /// Neueste Suche im Keyword: bekommt das Update, wenn eine Liste fertig ist.
        var waiting: PasswordWaiter?
        /// Steigt beim Sperren (je Anbieter); ältere Ladeläufe werden verworfen.
        var epoch: [PasswordProviderID: Int] = [:]
    }

    struct PasswordWaiter: Sendable {
        let token: SearchToken
        let route: SearchRoute
        let limit: Int
        let onUpdate: @Sendable ([SearchResult]) -> Void
    }

    /// Config, wie die Suche sie sieht: ohne Player kein Musik-Keyword, ohne Anbieter kein Passwort-Keyword.
    private var current: GibbyConfig {
        var c = store.config
        if music == nil { c.music.enabled = false }
        if passwordProviders.isEmpty { c.passwords.enabled = false }
        if dictionary == nil { c.dictionary.enabled = false }
        if !translationProviders.contains(where: { $0.id == DeepL.id }) { c.deepl.enabled = false }
        return c
    }

    /// Config kommt aus `config.json` im `dataDirectory` (Standardordner: `ConfigStore.shared`).
    public init(config: EngineConfig = .default) {
        self.config = config
        self.store = ConfigStore.forDirectory(config.dataDirectory)
        var k = Knowledge.load(from: config.dataDirectory.appendingPathComponent("knowledge.json"))
        let learning = store.config.learning
        k.prune(now: Date().timeIntervalSince1970, learning)
        var initial = State(entries: [], knowledge: k, learning: learning)
        initial.rerank()
        self.state = OSAllocatedUnfairLock(initialState: initial)
        clipboard = ClipboardStore(directory: config.dataDirectory.appendingPathComponent("clipboard", isDirectory: true))
        clipboard.prune(store.config.clipboard)
        workflows = WorkflowStore(directory: config.dataDirectory.appendingPathComponent("workflows", isDirectory: true))
        history = SearchHistory(url: config.dataDirectory.appendingPathComponent("history.json"))
        // Geänderte Ausschlüsse wirken sofort: neu scannen, wenn schon einmal gescannt wurde.
        observer = NotificationCenter.default.addObserver(forName: ConfigStore.didChange, object: store, queue: nil) {
            [weak self] _ in
            guard let self else { return }
            self.applyLearning(self.store.config.learning)
            // Geänderte Aufbewahrung wirkt sofort
            self.clipboard.prune(self.store.config.clipboard)
            let ex = self.store.config.exclusions
            guard let old = self.state.withLock({ $0.indexedExclusions }), old != ex else { return }
            DispatchQueue.global(qos: .userInitiated).async { self.reindexApplications() }
        }
    }

    private var observer: NSObjectProtocol?

    /// Geänderte Speicherdauer oder Größe wirken sofort: kürzen und speichern.
    private func applyLearning(_ learning: LearningConfig) {
        let k = state.withLock { s -> Knowledge? in
            guard s.learning != learning else { return nil }
            s.learning = learning
            s.knowledge.prune(now: Date().timeIntervalSince1970, learning)
            s.rerank()
            return s.knowledge
        }
        guard let k else { return }
        let url = knowledgeURL
        saveQueue.async { k.save(to: url) }
    }

    deinit { observer.map(NotificationCenter.default.removeObserver) }

    /// Scannt die App-Scopes plus `exclusions.extraAppFolders` neu und tauscht den Snapshot.
    /// Ausgeschlossene Apps (Bundle-ID) und Pfade fehlen.
    public func reindexApplications() {
        let ex = store.config.exclusions
        setItems(AppScanner.scan(scopes: config.appScopes + ex.extraAppFolders, exclusions: ex))
        state.withLock { $0.indexedExclusions = ex }
    }

    /// Ersetzt den Index. Gematcht wird gegen Titel, Umlaut-Variante (ü -> ue) und Dateiname bei .app.
    public func setItems(_ items: [SearchItem]) {
        let entries = items.map { item -> Entry in
            var raw = [item.title]
            if let umlaut = NormalizedName.umlautSpelling(item.title) { raw.append(umlaut) }
            if let p = item.path, p.hasSuffix(".app") {
                let base = ((p as NSString).lastPathComponent as NSString).deletingPathExtension
                if !raw.contains(base) { raw.append(base) }
            }
            let names = raw.map(NormalizedName.init)
            return Entry(item: item, names: names, lengthMalus: 0.001 * Double(names[0].bytes.count))
        }
        let apps = Dictionary(items.filter { $0.kind == .application }.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        state.withLock { s in
            s.entries = entries
            s.apps = apps
        }
    }

    /// Welcher Provider die Eingabe bekommt.
    public func route(_ query: String) -> SearchRoute {
        let cfg = current
        return Router.route(query, cfg, activeWorkflows(cfg))
    }

    /// Aktivierte Workflows mit Keyword, wenn die Funktion an ist.
    func activeWorkflows(_ cfg: GibbyConfig) -> [Workflow] {
        guard cfg.isEnabled(feature: "workflows") else { return [] }
        return workflows.items.filter { $0.enabled && !$0.keyword.isEmpty }
    }

    /// Titel dessen, was `keyword` schon belegt (eingebaute Keywords, System, Websuchen, andere aktive Workflows), sonst nil.
    /// `ignoring`: ID des Workflows, der gerade geprüft wird.
    public func keywordConflict(_ keyword: String, ignoring id: String?) -> String? {
        let kw = keyword.lowercased()
        guard !kw.isEmpty else { return nil }
        let others = workflows.items.filter { $0.enabled && !$0.keyword.isEmpty && $0.id != id }
        return Router.keywords(current, others).first { $0.keyword.lowercased() == kw }?.title
    }

    /// Ergebnis eines Laufs mit Ergebnisliste merken; die nächste Suche mit gleicher Eingabe zeigt die Einträge.
    public func cacheWorkflowList(_ w: Workflow, query: String, run: WorkflowRun) {
        guard run.status != .cancelled else { return }
        var list = WorkflowList(id: w.id, query: query, items: run.status == .ok && w.output == .list ? WorkflowItem.parse(run.output) : [],
                                error: run.failureText(w))
        if run.status == .ok, w.output == .sections {
            switch TranslationSection.parse(run.output) {
            case .success(let r): (list.sections, list.url) = (r.sections, r.url)
            case .failure(let e): list = WorkflowList(id: w.id, query: query, items: [], error: w.name + ": " + e.message)
            }
        }
        let done = list
        lists.withLock { $0.list = done }
    }

    /// Objekt und Aktionen eines Treffers (Universal Actions), nil wenn die Funktion aus ist oder es keine gibt.
    public func actions(for item: SearchItem) -> (subject: ActionSubject, actions: [UniversalAction])? {
        let cfg = current
        if case .password(let p, let id) = item.action {
            guard cfg.isEnabled(feature: "actions"), let i = passwordItem(p, id: id) else { return nil }
            return (.password(i), UniversalActions.actions(for: .password(i), cfg, workflows: []))
        }
        guard cfg.isEnabled(feature: "actions"),
              let subject = UniversalActions.subject(for: item, clipboard: clipboard, snippets: cfg.snippets.items,
                                                     contacts: contacts) else { return nil }
        let list = UniversalActions.actions(for: subject, cfg, workflows: workflows.items)
        return list.isEmpty ? nil : (subject, list)
    }

    /// Universal Actions plus „Groß anzeigen“ vor den Workflows (Funktion „largetype“). Nie bei Passwörtern.
    public func actionList(for item: SearchItem) -> (subject: ActionSubject, actions: [UniversalAction])? {
        guard var found = actions(for: item) else { return nil }
        if case .password = found.subject { return found }
        guard let text = largeText(for: item) else { return found }
        let i = found.actions.firstIndex { if case .workflow = $0.kind { true } else { false } } ?? found.actions.count
        found.actions.insert(UniversalAction(kind: .largeType(text), title: L10n.t("action.largeType"), symbol: "textformat.size"), at: i)
        return found
    }

    /// Text für die große Schrift (Cmd+L), nil wenn die Funktion aus ist, bei Passwörtern oder ohne Text.
    public func largeText(for item: SearchItem) -> String? {
        let cfg = current
        guard cfg.isEnabled(feature: "largetype"), item.kind != .password else { return nil }
        let subject = UniversalActions.subject(for: item, clipboard: clipboard, snippets: cfg.snippets.items, contacts: contacts)
        return LargeType.text(for: item, subject: subject)
    }

    // MARK: Suchverlauf

    /// Längere Eingaben kommen nicht in den Verlauf.
    static let historyMaxLength = 1000

    /// Ausgeführte Eingabe in den Suchverlauf; true = aufgenommen. Nie: Lernen oder Verlauf aus, leere Eingabe,
    /// Passwort- oder Zwischenablage-Keyword (auch abgeschaltet), Passwort- und Verlaufstreffer,
    /// Eingabe gleich dem Text der Zwischenablage (`pasteboard`, eingefügter Inhalt).
    @discardableResult
    public func recordHistory(_ query: String, item: SearchItem?, pasteboard: String? = nil) -> Bool {
        let cfg = store.config
        guard cfg.learning.enabled, cfg.learning.searchHistory else { return false }
        let t = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, query.count <= Self.historyMaxLength else { return false }
        if let kind = item?.kind, kind == .password || kind == .clipboard || kind == .translation { return false }
        if let p = pasteboard?.trimmingCharacters(in: .whitespacesAndNewlines), p == t { return false }
        let first = t.prefix { !$0.isWhitespace }.lowercased()
        if [cfg.passwords.keyword, cfg.clipboard.keyword].contains(where: { !$0.isEmpty && $0.lowercased() == first }) { return false }
        switch route(query) {
        case .passwords, .clipboard: return false
        default: break
        }
        history.add(query)
        return true
    }

    /// Darf eine nicht ausgeführte Eingabe beim nächsten Öffnen wieder erscheinen? Nie mit Passwort-Keyword (die Liste
    /// lädt sofort, 1Password fragt dann nach Touch ID) und nicht das Zwischenablage-Keyword allein (setzt der Hotkey).
    public func keepsDraft(_ query: String) -> Bool {
        let cfg = store.config
        let words = query.lowercased().split(whereSeparator: \.isWhitespace)
        guard let first = words.first, query.count <= Self.historyMaxLength else { return false }
        if first == cfg.passwords.keyword.lowercased() { return false }
        if case .passwords = route(query) { return false }
        return words.count > 1 || first != cfg.clipboard.keyword.lowercased()
    }

    /// Verlauf zum Blättern, neueste zuerst; leer, wenn Lernen oder Suchverlauf aus ist.
    public func historyEntries() -> [String] {
        let l = store.config.learning
        return l.enabled && l.searchHistory ? history.items : []
    }

    /// Lokale Treffer, synchron. Datei-Treffer liefert nur `searchAsync`.
    public func search(_ query: String, limit: Int) -> [SearchResult] {
        guard limit > 0 else { return [] }
        let cfg = current
        let wf = activeWorkflows(cfg)
        return Array(local(Router.route(query, cfg, wf), cfg, wf, limit: limit).prefix(limit))
    }

    /// Ruft `onUpdate` sofort mit lokalen Treffern, bei Datei-Routen danach mit höchstens `limit` Datei-Treffern.
    /// `cancel()` am Token oder eine neuere Datei-Anfrage verwirft ausstehende Updates.
    public func searchAsync(_ query: String, limit: Int,
                            onUpdate: @escaping @Sendable ([SearchResult]) -> Void) -> SearchToken {
        let token = SearchToken()
        let cfg = current
        let wf = activeWorkflows(cfg)
        let r = Router.route(query, cfg, wf)
        // Ergebnisliste gilt nur, solange ihr Workflow gewählt bleibt
        if case .workflow(let w, _) = r, lists.withLock({ $0.list?.id }) == w.id {} else { lists.withLock { $0.list = nil } }
        let base = limit > 0 ? Array(local(r, cfg, wf, limit: limit).prefix(limit)) : []
        onUpdate(base)
        guard limit > 0 else { return token }
        if case .workflow(let w, let rest) = r {
            liveRun(w, rest, route: r, token: token, limit: limit, onUpdate: onUpdate)
            return token
        }
        if case .music(let rest) = r {
            musicRun(rest, route: r, token: token, limit: limit, onUpdate: onUpdate)
            return token
        }
        if case .mail(let rest) = r {
            mailRun(rest, route: r, token: token, limit: limit, onUpdate: onUpdate)
            return token
        }
        if case .passwords(let rest) = r {
            passwordRun(rest, route: r, token: token, limit: limit, onUpdate: onUpdate)
            return token
        }
        if case .dictionary(let rest) = r {
            dictionaryRun(rest, route: r, token: token, limit: limit, onUpdate: onUpdate)
            return token
        }
        if case .translate(let id, let rest) = r {
            translationRun(id, rest, cfg, route: r, token: token, limit: limit, onUpdate: onUpdate)
            return token
        }
        let req: FileRequest
        if case .files(let scope, let text) = r, !text.isEmpty {
            let path = PathListing.applies(scope, text)
            req = FileRequest(token: token, scope: scope, text: text, limit: min(limit, cfg.fileSearch.resultLimit),
                              excludedKinds: cfg.fileSearch.excludedKinds, exclusions: cfg.exclusions, base: [], onUpdate: onUpdate,
                              pathKeyword: path ? (scope == .find ? cfg.fileSearch.find.keyword : cfg.fileSearch.open.keyword) : nil,
                              showHidden: cfg.fileSearch.showHidden)
        } else if let scope = suggestScope(r, cfg) {
            req = FileRequest(token: token, scope: scope, text: "", limit: limit, excludedKinds: cfg.fileSearch.excludedKinds,
                              exclusions: cfg.exclusions, base: base, onUpdate: onUpdate)
        } else {
            return token
        }
        files.withLock { f in
            f.latest?.cancel()
            f.latest = token
            f.pending = req
        }
        // Neueste gewinnt: jeder Block nimmt die aktuell neueste Anfrage, übrige Blöcke finden nichts mehr vor.
        fileQueue.async { [files] in
            guard let r = files.withLock({ f -> FileRequest? in defer { f.pending = nil }; return f.pending }),
                  !r.token.isCancelled else { return }
            let found = if let kw = r.pathKeyword {
                PathListing.list(r.scope, r.text, keyword: kw, exclusions: r.exclusions, limit: r.limit, showHidden: r.showHidden,
                                 isCancelled: { r.token.isCancelled })
            } else if r.text.isEmpty {
                SearchEngine.recentFiles(r, isCancelled: { r.token.isCancelled })
            } else {
                FileSearch.search(r.scope, r.text, limit: r.limit, excludedKinds: r.excludedKinds,
                                  exclusions: r.exclusions, showHidden: r.showHidden, isCancelled: { r.token.isCancelled })
            }
            if !r.token.isCancelled { r.onUpdate(found) }
        }
        return token
    }

    /// Live-Ergebnisliste: 150 ms nach der letzten Eingabe laufen, ein neuerer Lauf oder `cancel()` bricht ab.
    private func liveRun(_ w: Workflow, _ rest: String, route: SearchRoute, token: SearchToken, limit: Int,
                         onUpdate: @escaping @Sendable ([SearchResult]) -> Void) {
        guard w.output.showsRows, w.liveFilter, !(w.argument == .required && rest.isEmpty),
              lists.withLock({ $0.list.map { $0.id == w.id && $0.query == rest } ?? false }) == false else { return }
        lists.withLock { s in
            s.latest?.cancel()
            s.latest = token
        }
        let folder = workflows.folder(id: w.id)
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 0.15) { [weak self] in
            guard let self, !token.isCancelled else { return }
            let run = WorkflowRunner.run(w, argument: rest, in: folder, isCancelled: { token.isCancelled })
            guard !token.isCancelled, run.status != .cancelled else { return }
            self.cacheWorkflowList(w, query: rest, run: run)
            let cfg = self.current
            onUpdate(Array(self.local(route, cfg, self.activeWorkflows(cfg), limit: limit).prefix(limit)))
        }
    }

    /// Musik: Recht ohne Systemabfrage prüfen, dann ohne Text den aktuellen Titel lesen, mit Text 250 ms nach der letzten
    /// Eingabe die Mediathek durchsuchen. Nur wenn die App läuft. Ein neuerer Lauf oder `cancel()` bricht ab.
    /// Fehler stehen nur in `error` und werden beim nächsten Lauf neu versucht.
    private func musicRun(_ rest: String, route: SearchRoute, token: SearchToken, limit: Int,
                          onUpdate: @escaping @Sendable ([SearchResult]) -> Void) {
        guard let player = music, player.isRunning,
              rest.isEmpty || musicState.withLock({ $0.hits?.query != rest }) else { return }
        musicState.withLock { s in
            s.latest?.cancel()
            s.latest = token
        }
        musicQueue.asyncAfter(deadline: .now() + (rest.isEmpty ? 0 : 0.25)) { [weak self] in
            guard let self, !token.isCancelled else { return }
            let authorized = player.isAuthorized
            self.musicState.withLock { $0.authorized = authorized }
            if authorized {
                let error: MusicError?
                if rest.isEmpty {
                    let r = player.nowPlaying()
                    error = r.failure
                    self.musicState.withLock { $0.now = (try? r.get()) ?? nil }
                } else {
                    let r = player.search(rest, isCancelled: { token.isCancelled })
                    guard !token.isCancelled else { return }
                    error = r.failure
                    if case .success(let hits) = r { self.musicState.withLock { $0.hits = (rest, hits) } }
                }
                self.musicState.withLock { $0.error = error.map { (rest, $0) } }
            }
            guard !token.isCancelled else { return }
            let cfg = self.current
            onUpdate(Array(self.local(route, cfg, self.activeWorkflows(cfg), limit: limit).prefix(limit)))
        }
    }

    /// Mails: 200 ms nach der letzten Eingabe Recht prüfen, dann die Mail-Dateien durchsuchen; Treffer erscheinen
    /// schrittweise. Ein neuerer Lauf oder `cancel()` bricht ab (auch einen laufenden Suchlauf). Gleiche Eingabe wie der
    /// letzte vollständige Lauf: kein neuer Lauf.
    private func mailRun(_ rest: String, route: SearchRoute, token: SearchToken, limit: Int,
                         onUpdate: @escaping @Sendable ([SearchResult]) -> Void) {
        let mail = current.mail
        let settings = [Int(mail.budget), mail.limit]
        guard !rest.isEmpty, mailState.withLock({
            $0.result?.query != rest || $0.result?.lookup.cacheable != true || $0.settings != settings
        }) else { return }
        mailState.withLock { s in
            s.latest?.cancel()
            s.latest = token
        }
        mailQueue.asyncAfter(deadline: .now() + Self.mailDebounce) { [weak self] in
            guard let self, !token.isCancelled else { return }
            let authorized = self.mailAccess()
            self.mailState.withLock { s in
                s.authorized = authorized
                if !authorized { s.result = nil }
            }
            if authorized {
                let found = self.mailRunner(rest, mail, { token.isCancelled }) { hits in
                    guard !token.isCancelled else { return }
                    self.mailState.withLock { $0.result = (rest, .partial(hits)) }
                    let cfg = self.current
                    onUpdate(Array(self.local(route, cfg, self.activeWorkflows(cfg), limit: limit).prefix(limit)))
                }
                guard !token.isCancelled else { return }
                self.mailState.withLock { s in
                    s.result = (rest, found)
                    s.settings = settings
                }
            }
            guard !token.isCancelled else { return }
            let cfg = self.current
            onUpdate(Array(self.local(route, cfg, self.activeWorkflows(cfg), limit: limit).prefix(limit)))
        }
    }

    /// Wörterbuch: 150 ms nach der letzten Eingabe nachschlagen (eigene Queue). Ein neuerer Lauf oder `cancel()` verwirft;
    /// gleiche Eingabe wie die letzte fertige Abfrage: kein neuer Lauf.
    private func dictionaryRun(_ rest: String, route: SearchRoute, token: SearchToken, limit: Int,
                               onUpdate: @escaping @Sendable ([SearchResult]) -> Void) {
        guard let lookup = dictionary, !rest.isEmpty, dictionaryState.withLock({ $0.hit?.query != rest }) else { return }
        dictionaryState.withLock { s in
            s.latest?.cancel()
            s.latest = token
        }
        dictionaryQueue.asyncAfter(deadline: .now() + Self.dictionaryDebounce) { [weak self] in
            guard let self, !token.isCancelled else { return }
            let definition = lookup(rest)
            guard !token.isCancelled else { return }
            self.dictionaryState.withLock { $0.hit = (rest, definition) }
            let cfg = self.current
            onUpdate(Array(self.local(route, cfg, self.activeWorkflows(cfg), limit: limit).prefix(limit)))
        }
    }

    /// Übersetzung: 400 ms nach der letzten Eingabe (ab 2 Zeichen) auf eigener Queue fragen. Ein neuerer Lauf oder
    /// `cancel()` bricht ab, auch eine laufende Anfrage. Gleiche Anfrage wie die letzte erfolgreiche: kein neuer Lauf.
    /// Nur nach dem Keyword (Route), nie aus der Zwischenablage; nichts wird gespeichert oder gelernt.
    private func translationRun(_ id: String, _ rest: String, _ cfg: GibbyConfig, route: SearchRoute, token: SearchToken, limit: Int,
                                onUpdate: @escaping @Sendable ([SearchResult]) -> Void) {
        guard let provider = translationProviders.first(where: { $0.id == id }), let request = Translation.request(id, rest, cfg),
              translationState.withLock({ s in
                  guard let last = s.result, last.request == request, case .success = last.result else { return true }
                  return false
              }) else { return }
        translationState.withLock { s in
            s.latest?.cancel()
            s.latest = token
        }
        translationQueue.asyncAfter(deadline: .now() + Translation.debounce) { [weak self] in
            guard let self, !token.isCancelled else { return }
            let result = provider.translate(request.text, target: request.target, isCancelled: { token.isCancelled })
            guard !token.isCancelled else { return }
            self.translationState.withLock { $0.result = (request, result) }
            let cfg = self.current
            onUpdate(Array(self.local(route, cfg, self.activeWorkflows(cfg), limit: limit).prefix(limit)))
        }
    }

    /// Zeile(n) zur Eingabe: ungeprüft nichts, ohne Recht die Zeile „braucht Festplattenvollzugriff“,
    /// mit Recht das Ergebnis zur Eingabe (sonst „Suche …“).
    public static func mailStatus(_ rest: String, authorized: Bool?, result: (query: String, lookup: MailLookup)?) -> MailStatus? {
        guard let authorized else { return nil }
        guard authorized else { return .denied }
        return result.flatMap { $0.query == rest ? .done($0.lookup) : nil } ?? .searching
    }

    /// Mail-Treffer zur Eingabe aus dem letzten Lauf (für Tests).
    public func mailHits(_ rest: String) -> [MailMessage]? {
        mailState.withLock { $0.result.flatMap { $0.query == rest ? $0.lookup.hits : nil } }
    }

    // MARK: Passwörter

    private func activeProviders(_ cfg: GibbyConfig) -> [PasswordProvider] {
        passwordProviders.filter { cfg.passwords[$0.id].enabled }
    }

    /// Lädt fehlende oder abgelaufene Listen im Hintergrund (je Anbieter höchstens ein Lauf).
    /// Ohne Liste wird der Zustand beim Öffnen des Keywords neu geprüft, mit Text höchstens alle 30 s.
    private func passwordRun(_ rest: String, route: SearchRoute, token: SearchToken, limit: Int,
                             onUpdate: @escaping @Sendable ([SearchResult]) -> Void) {
        let now = Date()
        let providers = activeProviders(current)
        let start = passwordState.withLock { s -> [PasswordProvider] in
            s.lastUse = now
            s.waiting?.token.cancel()
            s.waiting = PasswordWaiter(token: token, route: route, limit: limit, onUpdate: onUpdate)
            return providers.filter { p in
                guard !s.loading.contains(p.id) else { return false }
                if let i = s.index[p.id], now.timeIntervalSince(i.loadedAt) < Self.passwordCacheSeconds { return false }
                if !rest.isEmpty, let st = s.status[p.id], now.timeIntervalSince(st.at) < Self.passwordRetrySeconds { return false }
                s.index[p.id] = nil
                s.loading.insert(p.id)
                return true
            }
        }
        for p in start { DispatchQueue.global(qos: .userInitiated).async { [weak self] in self?.loadPasswords(p) } }
    }

    /// Zustand, dann (entsperrt) die Liste. Danach bekommt die neueste Suche im Keyword ein Update.
    private func loadPasswords(_ p: PasswordProvider) {
        let epoch = passwordState.withLock { $0.epoch[p.id, default: 0] }
        var status = p.status()
        var index: PasswordIndex?
        if status == .unlocked {
            switch p.list() {
            case .success(let items): index = PasswordIndex(items, loadedAt: Date())
            case .failure(.locked): status = .locked
            case .failure(.notInstalled): status = .notInstalled
            case .failure(let e): status = .error(e.text)
            }
        }
        let (status2, index2) = (status, index)
        let waiter = passwordState.withLock { s -> PasswordWaiter? in
            guard s.epoch[p.id, default: 0] == epoch else { return nil }
            s.loading.remove(p.id)
            s.status[p.id] = (status2, Date())
            s.index[p.id] = index2
            return s.waiting
        }
        NotificationCenter.default.post(name: Self.passwordsDidChange, object: self)
        if index != nil, p.syncs {
            DispatchQueue.global(qos: .utility).async { [weak self] in self?.syncPasswords(p, epoch: epoch) }
        }
        update(waiter)
    }

    /// Neueste Suche im Keyword neu befüllen.
    private func update(_ waiter: PasswordWaiter?) {
        guard let w = waiter, !w.token.isCancelled else { return }
        let cfg = current
        w.onUpdate(Array(local(w.route, cfg, activeWorkflows(cfg), limit: w.limit).prefix(w.limit)))
    }

    /// Abgleich im Hintergrund (`bw sync`), danach die Liste still neu lesen. Fehler nur als Hinweis.
    private func syncPasswords(_ p: PasswordProvider, epoch: Int) {
        let error = p.sync()
        var index: PasswordIndex?
        var notice = error?.text
        if error == nil {
            switch p.list() {
            case .success(let items): index = PasswordIndex(items, loadedAt: Date())
            case .failure(let e): notice = e.text
            }
        }
        let (n, i) = (notice, index)
        let waiter = passwordState.withLock { s -> PasswordWaiter? in
            guard s.epoch[p.id, default: 0] == epoch, s.index[p.id] != nil else { return nil }
            s.notice[p.id] = n
            if let i { s.index[p.id] = i }
            return s.waiting
        }
        NotificationCenter.default.post(name: Self.passwordsDidChange, object: self)
        update(waiter)
    }

    /// Listen älter als `passwordCacheSeconds` verwerfen (Timer der App). true = etwas verworfen.
    @discardableResult
    public func pruneExpiredPasswords(now: Date = Date()) -> Bool {
        let pruned = passwordState.withLock { s -> Bool in
            let old = s.index.filter { now.timeIntervalSince($0.value.loadedAt) >= Self.passwordCacheSeconds }.map(\.key)
            old.forEach { s.index[$0] = nil; s.notice[$0] = nil }
            return !old.isEmpty
        }
        if pruned { NotificationCenter.default.post(name: Self.passwordsDidChange, object: self) }
        return pruned
    }

    /// Eintrag aus der eigenen Liste (nur solche IDs gehen an die CLI).
    public func passwordItem(_ p: PasswordProviderID, id: String) -> PasswordItem? {
        passwordState.withLock { $0.index[p] }?.entries.first { $0.item.id == id }?.item
    }

    /// Passwort, Benutzername oder Einmalcode. Blockiert (CLI), nie auf dem Hauptthread. Unbekannte ID: `.unknownItem`.
    public func passwordValue(_ field: PasswordField, provider p: PasswordProviderID, id: String) -> Result<String, PasswordError> {
        guard let item = passwordItem(p, id: id), let provider = passwordProviders.first(where: { $0.id == p }) else {
            return .failure(.unknownItem)
        }
        passwordState.withLock { $0.lastUse = Date() }
        let r = provider.value(field, id: item.id)
        if case .failure(.locked) = r {
            passwordState.withLock { s in
                s.index[p] = nil
                s.status[p] = (.locked, Date())
            }
        }
        return r
    }

    /// Entsperrt (Bitwarden). Danach lädt die Liste im Hintergrund, mit anschließendem Abgleich.
    public func unlockPasswords(_ p: PasswordProviderID, secret: String) -> Result<Void, PasswordError> {
        guard let provider = passwordProviders.first(where: { $0.id == p }) else { return .failure(.notInstalled) }
        let r = provider.unlock(secret)
        if case .success = r {
            passwordState.withLock { s in
                s.index[p] = nil
                s.status[p] = nil
                s.notice[p] = nil
                s.lastUse = Date()
            }
            checkPasswords(p)
        }
        NotificationCenter.default.post(name: Self.passwordsDidChange, object: self)
        return r
    }

    /// Sperrt alle Anbieter und verwirft Listen und Zustände (Bildschirmsperre, Leerlauf, Ausschalten, Beenden).
    public func lockPasswords() { lockPasswords(only: nil) }

    /// „Jetzt sperren“ eines Anbieters: nur dessen Sitzung, Liste und Zustand; die anderen bleiben.
    public func lockPasswords(provider p: PasswordProviderID) { lockPasswords(only: p) }

    private func lockPasswords(only: PasswordProviderID?) {
        let ids = only.map { [$0] } ?? PasswordProviderID.allCases
        passwordState.withLock { s in
            for p in ids {
                s.epoch[p, default: 0] += 1
                s.index[p] = nil
                s.status[p] = nil
                s.notice[p] = nil
                s.loading.remove(p)
            }
            if only == nil { s.waiting = nil }
        }
        passwordProviders.filter { ids.contains($0.id) }.forEach { $0.lock() }
        NotificationCenter.default.post(name: Self.passwordsDidChange, object: self)
        NotificationCenter.default.post(name: Self.passwordsDidLock, object: self,
                                        userInfo: only.map { ["provider": $0.rawValue] })
    }

    /// Sperrt nach `passwords.lockMinutes` ohne Nutzung. true = gesperrt.
    @discardableResult
    public func lockIdlePasswords(now: Date = Date()) -> Bool {
        let limit = TimeInterval(max(1, store.config.passwords.lockMinutes) * 60)
        let (idle, empty) = passwordState.withLock { (now.timeIntervalSince($0.lastUse) >= limit, $0.index.isEmpty) }
        guard idle, !empty || passwordProviders.contains(where: \.holdsSession) else { return false }
        lockPasswords()
        return true
    }

    /// Letzter bekannter Zustand und Anzahl geladener Einträge (Einstellungen).
    public func passwordStatus(_ p: PasswordProviderID) -> (status: PasswordStatus?, count: Int?, loading: Bool, notice: String?) {
        passwordState.withLock { s in
            (s.status[p]?.status, s.index[p].flatMap { Date().timeIntervalSince($0.loadedAt) < Self.passwordCacheSeconds ? $0.entries.count : nil },
             s.loading.contains(p), s.notice[p])
        }
    }

    /// Zustand neu prüfen und Liste neu laden (Knopf in den Einstellungen).
    public func checkPasswords(_ p: PasswordProviderID) {
        guard let provider = passwordProviders.first(where: { $0.id == p }) else { return }
        let go = passwordState.withLock { s -> Bool in
            guard !s.loading.contains(p) else { return false }
            s.loading.insert(p)
            return true
        }
        guard go else { return }
        NotificationCenter.default.post(name: Self.passwordsDidChange, object: self)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in self?.loadPasswords(provider) }
    }

    /// `base` plus zuletzt benutzte Dateien (Spotlight) unter den Frecency-Dateien, ohne Doppelte.
    private static func recentFiles(_ r: FileRequest, isCancelled: () -> Bool) -> [SearchResult] {
        let known = Set(r.base.map(\.item.id))
        let paths = FileSearch.recent(limit: recentLimit, excluding: known, excludedKinds: r.excludedKinds,
                                        exclusions: r.exclusions, isCancelled: isCancelled)
        let recent = paths.enumerated().map { i, p in
            SearchResult(item: FileSearch.item(p, r.scope), score: Score.recentFile - 0.001 * Double(i))
        }
        return Array((r.base + recent).sorted { $0.score > $1.score }.prefix(r.limit))
    }

    /// open/find ohne Anfrage: exaktes Keyword (`open`) oder Keyword mit Leerzeichen (`open `).
    private func suggestScope(_ r: SearchRoute, _ cfg: GibbyConfig) -> FileScope? {
        switch r {
        case .files(let scope, ""): return scope == .open || scope == .find ? scope : nil
        case .standard(let t) where !t.contains(" "):
            guard case .files(let scope, _)? = Router.keyword(t.lowercased(), rest: "", cfg) else { return nil }
            return scope == .open || scope == .find ? scope : nil
        default: return nil
        }
    }

    /// Meistgenutzte Dateien aus dem Wissen (nur vorhandene), unter dem exakten Keyword.
    private func topFiles(_ scope: FileScope, _ cfg: GibbyConfig) -> [SearchResult] {
        let paths = state.withLock { $0.knowledge }.topFiles(now: Date().timeIntervalSince1970)
        return paths.lazy.filter { !cfg.exclusions.excludes(path: $0) && FileManager.default.fileExists(atPath: $0) }
            .prefix(SearchEngine.recentLimit)
            .enumerated().map { i, p in SearchResult(item: FileSearch.item(p, scope), score: Score.topFile - 0.001 * Double(i)) }
    }

    private func local(_ route: SearchRoute, _ cfg: GibbyConfig, _ wf: [Workflow], limit: Int) -> [SearchResult] {
        switch route {
        case .files(let scope, let text):
            // Pfad-Eingabe liest den Ordner nur in `searchAsync` (Datei-Queue), nie synchron
            return text.isEmpty && suggestScope(route, cfg) != nil ? topFiles(scope, cfg) : []
        case .help(let rest): return Router.help(rest, cfg, wf)
        case .settings(let rest): return Router.settings(rest)
        case .system(let cmd, let rest): return Router.system(cmd, rest, cfg, apps: runningApps)
        case .web(let w, let rest): return [SearchResult(item: Router.web(w, rest), score: 2)]
        case .ssh(let rest): return Router.ssh(rest, cfg)
        case .clipboard(let rest): return clipboardResults(rest, cfg, limit: limit)
        case .snippets(let rest): return Router.snippets(rest, cfg)
        case .workflow(let w, let rest): return Router.workflow(w, rest, list: lists.withLock { $0.list })
        case .contacts(let rest): return Router.contacts(rest, contacts, standard: false, limit: limit)
        case .mail(let rest):
            let s = mailState.withLock { (result: $0.result, authorized: $0.authorized) }
            return Router.mail(rest, keyword: cfg.mail.keyword, status: Self.mailStatus(rest, authorized: s.authorized, result: s.result),
                               limit: limit)
        case .music(let rest):
            let s = musicState.withLock { $0 }
            let running = music?.isRunning ?? false
            return Router.music(rest, keyword: cfg.music.keyword, running: running, authorized: s.authorized ?? true,
                                now: s.now, hits: s.hits.flatMap { $0.query == rest ? $0.items : nil },
                                error: s.error.flatMap { $0.query == rest ? $0.error : nil })
        case .passwords(let rest):
            let now = Date()
            let s = passwordState.withLock { $0 }
            let sources = activeProviders(cfg).map { p in
                Router.PasswordSource(provider: p.id, status: s.status[p.id]?.status, loading: s.loading.contains(p.id),
                                      index: s.index[p.id].flatMap { now.timeIntervalSince($0.loadedAt) < Self.passwordCacheSeconds ? $0 : nil },
                                      notice: s.notice[p.id])
            }
            return Router.passwords(rest, keyword: cfg.passwords.keyword, sources: sources, limit: limit)
        case .dictionary(let rest):
            let hit = dictionaryState.withLock { $0.hit }
            let definition: String?? = if let hit, hit.query == rest { .some(hit.definition) } else { .none }
            return Router.dictionary(rest, keyword: cfg.dictionary.keyword, definition: definition)
        case .translate(let id, let rest):
            let request = Translation.request(id, rest, cfg)
            let last = translationState.withLock { $0.result }
            let keyword = Translation.keywords(cfg).first { $0.id == id }?.keyword ?? id
            let title = translationProviders.first { $0.id == id }?.title ?? id
            return Router.translation(rest, keyword: keyword, title: title, request: request,
                                      result: last.flatMap { $0.request == request ? $0.result : nil }, limit: limit)
        case .calculator(let expr):
            let r = calculator(expr)
            return r.isEmpty ? Router.fallbacks(expr, cfg) : r
        case .standard(let t): return standard(t, cfg, wf, limit: limit)
        }
    }

    /// Verlauf, neueste zuerst; Text filtert über den Matcher.
    private func clipboardResults(_ rest: String, _ cfg: GibbyConfig, limit: Int) -> [SearchResult] {
        let now = Date()
        let entries = clipboard.search(rest, config: cfg.clipboard, now: now, limit: limit)
        let relative = Router.relativeFormatter()
        return entries.enumerated().map { i, e in
            SearchResult(item: Router.clipboardItem(e, imagePath: clipboard.imageURL(e)?.path, now: now, relative: relative),
                         score: 2 - 0.001 * Double(i))
        }
    }

    private func calculator(_ expr: String) -> [SearchResult] {
        guard let calc = Calculator.evaluate(expr) else { return [] }
        let item = SearchItem(id: "calc:" + calc.copyValue, kind: .calculator, title: calc.display,
                              subtitle: L10n.t("item.calc.subtitle"), path: nil, argument: calc.copyValue)
        return [SearchResult(item: item, score: 100)]
    }

    /// Rechner, Keywords, URL, Apps, SSH-Hosts und Kontakte (unter Apps); ohne Treffer die Standardsuchmaschine.
    private func standard(_ t: String, _ cfg: GibbyConfig, _ wf: [Workflow], limit: Int) -> [SearchResult] {
        guard !t.isEmpty else { return suggestions(cfg) }
        var extra: [SearchResult] = cfg.calculator.enabled ? calculator(t) : []
        // Exaktes open/find: nur Vorschläge, kein Keyword-Treffer und kein Fallback
        let suggest = suggestScope(.standard(t), cfg)
        var targets = t.contains(" ") ? [] : Router.keywordTargets(cfg, wf)
        if suggest != nil { targets.removeAll { $0.keyword.lowercased() == t.lowercased() } }
        extra += keywords(Query(t), targets, Matcher.cheap, appNamed: cfg.isEnabled(feature: "apps") && hasApp(named: Query(t), targets))
        if let suggest { extra += topFiles(suggest, cfg) }
        extra += Router.ssh(t, cfg, standard: true)
        if cfg.contacts.enabled { extra += Router.contacts(t, contacts, standard: true, limit: limit) }
        if cfg.isEnabled(feature: "url"), let u = Router.url(t) {
            extra.append(SearchResult(item: Router.urlItem(u), score: 0.95))
        }
        var results = extra
        if cfg.isEnabled(feature: "apps") {
            let snap = state.withLock { $0 }
            results += rank(Query(t), snap: snap, latchKey: Knowledge.latchKey(t), limit: limit)
        }
        // Tippfehler bei Keywords wie bei Apps nur ohne andere Treffer
        if results.isEmpty { results = keywords(Query(t), targets, Matcher.typo) }
        if !extra.isEmpty {
            results.sort { a, b in a.score != b.score ? a.score > b.score : a.item.title < b.item.title }
        }
        return results.isEmpty && suggest == nil ? Router.fallbacks(t, cfg) : results
    }

    /// Leere Eingabe: meistgenutzte Treffer aus dem Cache, nur wenn Lernen und Vorschläge an sind.
    /// Nur Apps aus dem aktuellen Index und vorhandene, nicht ausgeschlossene Dateien und Ordner (nie Passwörter
    /// oder Verlauf). Enter öffnet sie wie normale Treffer, beim Anzeigen passiert nichts.
    private func suggestions(_ cfg: GibbyConfig) -> [SearchResult] {
        let l = cfg.learning
        guard l.enabled, l.suggestWhenEmpty else { return [] }
        let count = min(20, max(1, l.suggestionCount))
        let (ranked, apps) = state.withLock { ($0.ranked, $0.apps) }
        let appsOn = cfg.isEnabled(feature: "apps")
        let scope: FileScope? = cfg.fileSearch.open.enabled ? .open : cfg.fileSearch.find.enabled ? .find : nil
        var out: [SearchItem] = []
        for id in ranked {
            if out.count >= count { break }
            if let app = apps[id] {
                if appsOn { out.append(app) }
            } else if let scope, id.hasPrefix("/"), !id.hasSuffix(".app"), !cfg.exclusions.excludes(path: id),
                      FileManager.default.fileExists(atPath: id) {
                out.append(FileSearch.item(id, scope))
            }
        }
        return out.enumerated().map { i, item in SearchResult(item: item, score: Score.suggestion - 0.001 * Double(i)) }
    }

    /// Keywords als Treffer: exakt schlägt jede App (Websuche nur App-Präfix, "maps" -> Karten-App zuerst),
    /// Präfix und Tippfehler stehen unter App-Präfixtreffern. `appNamed`: eine App heißt exakt wie die Eingabe, sie kommt
    /// zuerst ("music" + Enter öffnet die Musik-App, die Keyword-Liste kommt mit Leerzeichen).
    private func keywords(_ q: Query, _ targets: [Router.KeywordTarget],
                          _ match: (Query, NormalizedName) -> Double?, appNamed: Bool = false) -> [SearchResult] {
        guard !q.compact.isEmpty else { return [] }
        return targets.compactMap { k in
            let n = NormalizedName(k.keyword)
            guard let v = match(q, n) else { return nil }
            let score = v == Quality.exact ? (k.isWeb || appNamed ? Score.exactWebKeyword : Score.exactKeyword)
                : min(v, Score.keywordPrefixMax) - 0.001 * Double(n.bytes.count)
            return SearchResult(item: k.item, score: score)
        }
    }

    /// Ein Keyword und eine App im Index heißen exakt wie die Eingabe (auch über den englischen Dateinamen).
    private func hasApp(named q: Query, _ targets: [Router.KeywordTarget]) -> Bool {
        guard targets.contains(where: { NormalizedName($0.keyword).bytes == q.bytes }) else { return false }
        return state.withLock { $0.entries }.contains { e in e.item.kind == .application && e.names.contains { $0.bytes == q.bytes } }
    }

    /// Zeichnet Apps aus dem Index und Dateien (Pfad-IDs) auf. Rechner und Websuche werden ignoriert.
    /// Bei `learning.enabled == false` wird nichts aufgezeichnet.
    public func recordSelection(query: String, itemID: String) {
        let learning = store.config.learning
        // Passwort- und Mail-Treffer nie lernen (auch nicht als Latch zur Eingabe)
        guard learning.enabled, !itemID.hasPrefix("pass:"), !itemID.hasPrefix("mail:") else { return }
        let now = Date().timeIntervalSince1970
        let known = itemID.hasPrefix("/") || state.withLock { $0.entries }.contains { $0.item.id == itemID }
        guard known else { return }
        let k = state.withLock { s -> Knowledge in
            s.knowledge.record(query: query, itemID: itemID, now: now)
            s.knowledge.prune(now: now, learning)
            s.rerank()
            return s.knowledge
        }
        let url = knowledgeURL
        saveQueue.async { k.save(to: url) }
    }

    /// Anzahl gespeicherter Frecency- und Latch-Einträge (für Tests).
    public var knowledgeCounts: (frecency: Int, latch: Int) {
        state.withLock { ($0.knowledge.frecency.count, $0.knowledge.latch.count) }
    }

    /// Wartet, bis ausstehende Schreibvorgänge erledigt sind (für Tests und Beenden).
    public func flush() { saveQueue.sync {} }

    /// Vergisst alles Gelernte (Frecency und Latching) und speichert die leere Datei.
    public func resetKnowledge() {
        let k = state.withLock { s -> Knowledge in s.knowledge = Knowledge(); s.rerank(); return s.knowledge }
        let url = knowledgeURL
        saveQueue.async { k.save(to: url) }
    }

    /// Gelernte Treffer, zuletzt benutzt zuerst. Titel aus dem Index, sonst Dateiname.
    public func learnedEntries() -> [LearnedEntry] {
        let (k, entries) = state.withLock { ($0.knowledge, $0.entries) }
        var titles: [String: String] = [:]
        for e in entries where k.frecency[e.item.id] != nil { titles[e.item.id] = e.item.title }
        return k.frecency.map { id, u in
            var title = titles[id] ?? (id as NSString).lastPathComponent
            if titles[id] == nil, title.hasSuffix(".app") { title = String(title.dropLast(4)) }
            return LearnedEntry(id: id, title: title, queries: u.queries, count: u.count,
                                lastUsed: Date(timeIntervalSince1970: u.updated))
        }.sorted { $0.lastUsed != $1.lastUsed ? $0.lastUsed > $1.lastUsed : $0.id < $1.id }
    }

    /// Vergisst einen Treffer (Frecency und Latches) und speichert.
    public func forget(itemID: String) {
        let k = state.withLock { s -> Knowledge in s.knowledge.forget(itemID); s.rerank(); return s.knowledge }
        let url = knowledgeURL
        saveQueue.async { k.save(to: url) }
    }

    // MARK: Kaskade

    private func rank(_ q: Query, snap: State, latchKey: String, limit: Int) -> [SearchResult] {
        guard !q.compact.isEmpty else { return [] }
        let entries = snap.entries
        var quality = [Double?](repeating: nil, count: entries.count)
        var hits = 0

        func best(_ e: Entry, _ f: (Query, NormalizedName) -> Double?) -> Double? {
            var b: Double? = nil
            for n in e.names { if let v = f(q, n), v > (b ?? -1) { b = v } }
            return b
        }

        // Stufen 3–6: exakt, Präfix, Wortpräfix, Akronym
        for (i, e) in entries.enumerated() {
            if let v = best(e, Matcher.cheap) { quality[i] = v; hits += 1 }
        }
        // Stufe 7: Subsequenz nur, wenn noch nicht genug Treffer
        if hits < limit {
            for (i, e) in entries.enumerated() where quality[i] == nil {
                if let v = best(e, Matcher.subsequence) { quality[i] = v; hits += 1 }
            }
        }
        // Stufe 8: Tippfehler nur ohne andere Treffer
        if hits == 0 {
            for (i, e) in entries.enumerated() {
                if let v = best(e, Matcher.typo) { quality[i] = v; hits += 1 }
            }
        }
        // Gelatchtes Ergebnis darf nicht durch den Abbruch fehlen
        let latched = snap.knowledge.latched(latchKey)
        if let id = latched, let i = entries.firstIndex(where: { $0.item.id == id }), quality[i] == nil {
            quality[i] = best(entries[i], Matcher.subsequence) ?? best(entries[i], Matcher.typo)
        }

        let now = Date().timeIntervalSince1970
        var out: [SearchResult] = []
        out.reserveCapacity(hits + 1)
        for (i, e) in entries.enumerated() {
            guard let v = quality[i] else { continue }
            var score = v - e.lengthMalus + snap.knowledge.frecencyBonus(e.item.id, now: now)
            if e.item.id == latched { score += 1 }
            out.append(SearchResult(item: e.item, score: score))
        }
        out.sort { a, b in
            a.score != b.score ? a.score > b.score : a.item.title < b.item.title
        }
        return Array(out.prefix(limit))
    }
}

/// Abbruch-Marke für `searchAsync`. Ein neuer Tastendruck cancelt den alten Token.
public final class SearchToken: Sendable {
    private let cancelled = OSAllocatedUnfairLock(initialState: false)

    public init() {}

    public func cancel() { cancelled.withLock { $0 = true } }
    public var isCancelled: Bool { cancelled.withLock { $0 } }
}
