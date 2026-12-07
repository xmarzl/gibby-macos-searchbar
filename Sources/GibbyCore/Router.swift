import Foundation

/// Ergebnis des Keyword-Routers: welcher Provider die Eingabe bekommt.
public enum SearchRoute: Sendable, Hashable {
    case standard(String)                 // Apps, Rechner, URL, Fallbacks
    case files(FileScope, String)         // open/find/in/tags, Leertaste oder '
    case system(SystemCommand, String)
    case web(WebSearch, String)
    case settings(String)                 // gibby [seite]
    case help(String)                     // ?
    case calculator(String)               // erweiterter Rechner, Ausdruck mit führendem "="
    case ssh(String)                      // SSH-Zugänge (Kategorie Terminal)
    case clipboard(String)                // Zwischenablage-Verlauf, Text filtert
    case snippets(String)                 // Snippets, Text filtert
    case workflow(Workflow, String)       // Workflow-Keyword, Rest = Argument
    case contacts(String)                 // Kontakte, Text sucht auch in E-Mail und Telefon
    case mail(String)                     // Mails (Spotlight), nur nach dem Keyword
    case music(String)                    // Musik: aktueller Titel und Befehle, mit Text auch die Mediathek
    case passwords(String)                // Passwort-Manager, Text sucht in Titel, Benutzername, Host
    case dictionary(String)               // Wörterbuch: Definition des Worts aus den lokalen macOS-Wörterbüchern
    case translate(String, String)        // Übersetzungsdienst (ID, z. B. `deepl`), Rest = Text, nur nach dem Keyword
}

extension SystemCommand {
    /// Titel in der aktuellen Sprache (Key `system.<rawValue>`).
    public var title: String { L10n.t("system." + rawValue) }

    public var symbol: String {
        switch self {
        case .screensaver: "tv"
        case .showTrash: "trash"
        case .emptyTrash: "trash.slash"
        case .logout: "rectangle.portrait.and.arrow.right"
        case .sleep: "moon"
        case .sleepDisplays: "display"
        case .lock: "lock"
        case .restart: "arrow.clockwise"
        case .shutdown: "power"
        case .hide: "eye.slash"
        case .quit: "xmark.circle"
        case .forceQuit: "xmark.octagon"
        case .quitAll: "xmark.square"
        case .volumeUp: "speaker.wave.3"
        case .volumeDown: "speaker.wave.1"
        case .mute: "speaker.slash"
        case .eject: "eject"
        case .ejectAll: "eject.fill"
        }
    }
}

enum Router {
    static let settingsKeyword = "gibby"

    /// `wf`: aktive Workflows (siehe `SearchEngine.activeWorkflows`).
    static func route(_ raw: String, _ cfg: GibbyConfig, _ wf: [Workflow] = []) -> SearchRoute {
        let fs = cfg.fileSearch
        if fs.quickSpace, fs.open.enabled, let f = raw.first, f == " " || f == "'" {
            return .files(.open, trim(raw.dropFirst()))
        }
        let s = String(raw.drop { $0 == " " })
        let t = trim(s[...])
        if t.hasPrefix("?") { return .help(trim(t.dropFirst())) }
        let adv = cfg.calculator.advancedKeyword
        if cfg.calculator.enabled, !adv.isEmpty, t.hasPrefix(adv) { return .calculator("=" + t.dropFirst(adv.count)) }
        if let space = s.firstIndex(of: " "),
           let r = keyword(s[..<space].lowercased(), rest: trim(s[space...]), cfg, wf) { return r }
        // Workflows mit Ergebnisliste zeigen die Liste ohne Leerzeichen direkt. `clip`, `snip`, `music`, `pass` erst nach
        // dem Leerzeichen: ohne gewinnt die gleichnamige App, Zwischeneingaben laden keine Passwort-Listen.
        if !t.contains(" "), let w = wf.first(where: { $0.output.showsRows && $0.keyword.lowercased() == t.lowercased() }) {
            return .workflow(w, "")
        }
        return .standard(t)
    }

    /// Route für ein Keyword, nil wenn es keins ist.
    static func keyword(_ kw: String, rest: String, _ cfg: GibbyConfig, _ wf: [Workflow] = []) -> SearchRoute? {
        for (scope, k, _) in fileKeywords(cfg) where k.enabled && k.keyword.lowercased() == kw { return .files(scope, rest) }
        if kw == settingsKeyword { return .settings(rest) }
        if cfg.isEnabled(feature: "terminal"), !cfg.sshKeyword.isEmpty, kw == cfg.sshKeyword.lowercased() { return .ssh(rest) }
        if let k = contactKeyword(cfg), kw == k.lowercased() { return .contacts(rest) }
        if let k = mailKeyword(cfg), kw == k.lowercased() { return .mail(rest) }
        if let k = dictionaryKeyword(cfg), kw == k.lowercased() { return .dictionary(rest) }
        if let r = listKeyword(kw, rest: rest, cfg) { return r }
        // Nach den Passwort- und Verlaufs-Keywords: gleiches Keyword schickt nie Passwort-Eingaben an einen Dienst
        if let t = Translation.keywords(cfg).first(where: { $0.keyword.lowercased() == kw }) { return .translate(t.id, rest) }
        if let w = wf.first(where: { $0.keyword.lowercased() == kw }) { return .workflow(w, rest) }
        if cfg.isEnabled(feature: "system") {
            for cmd in SystemCommand.allCases {
                if let s = cfg.system[cmd], s.enabled, s.keyword.lowercased() == kw { return .system(cmd, rest) }
            }
        }
        if let w = activeWeb(cfg).first(where: { $0.keyword.lowercased() == kw }) { return .web(w, rest) }
        return nil
    }

    /// Verlauf (`clip`), Snippets (`snip`) und Musik (`music`), wenn die Funktion an ist.
    static func listKeyword(_ kw: String, rest: String, _ cfg: GibbyConfig) -> SearchRoute? {
        if let k = clipKeyword(cfg), kw == k.lowercased() { return .clipboard(rest) }
        if let k = snipKeyword(cfg), kw == k.lowercased() { return .snippets(rest) }
        if let k = musicKeyword(cfg), kw == k.lowercased() { return .music(rest) }
        if let k = passKeyword(cfg), kw == k.lowercased() { return .passwords(rest) }
        return nil
    }

    static func passKeyword(_ cfg: GibbyConfig) -> String? {
        cfg.passwords.enabled && !cfg.passwords.keyword.isEmpty ? cfg.passwords.keyword : nil
    }

    static func contactKeyword(_ cfg: GibbyConfig) -> String? {
        cfg.contacts.enabled && !cfg.contacts.keyword.isEmpty ? cfg.contacts.keyword : nil
    }

    static func mailKeyword(_ cfg: GibbyConfig) -> String? {
        cfg.mail.enabled && !cfg.mail.keyword.isEmpty ? cfg.mail.keyword : nil
    }

    static func dictionaryKeyword(_ cfg: GibbyConfig) -> String? {
        cfg.dictionary.enabled && !cfg.dictionary.keyword.isEmpty ? cfg.dictionary.keyword : nil
    }

    static func musicKeyword(_ cfg: GibbyConfig) -> String? {
        cfg.music.enabled && !cfg.music.keyword.isEmpty ? cfg.music.keyword : nil
    }

    static func clipKeyword(_ cfg: GibbyConfig) -> String? {
        cfg.isEnabled(feature: "clipboard") && !cfg.clipboard.keyword.isEmpty ? cfg.clipboard.keyword : nil
    }

    static func snipKeyword(_ cfg: GibbyConfig) -> String? {
        cfg.isEnabled(feature: "snippets") && !cfg.snippets.keyword.isEmpty ? cfg.snippets.keyword : nil
    }

    /// Aktive Websuchen (Funktion „websearch“, mit {query}) und Lesezeichen (Funktion „bookmarks“, ohne {query}).
    static func activeWeb(_ cfg: GibbyConfig) -> [WebSearch] {
        let web = cfg.isEnabled(feature: "websearch"), bookmarks = cfg.isEnabled(feature: "bookmarks")
        return cfg.webSearches.filter { $0.enabled && ($0.isBookmark ? bookmarks : web) }
    }

    static func fileKeywords(_ cfg: GibbyConfig) -> [(FileScope, KeywordSetting, String)] {
        let fs = cfg.fileSearch
        return [(.open, fs.open, L10n.t("feature.open.title")), (.find, fs.find, L10n.t("feature.find.title")),
                (.content, fs.content, L10n.t("feature.in.title")), (.tags, fs.tags, L10n.t("feature.tags.title"))]
    }

    /// Alle aktiven Keywords mit Titel und Symbol, Reihenfolge wie im `?`-Befehl.
    static func keywords(_ cfg: GibbyConfig, _ wf: [Workflow] = []) -> [(keyword: String, title: String, symbol: String)] {
        var out: [(String, String, String)] = []
        for (_, k, title) in fileKeywords(cfg) where k.enabled { out.append((k.keyword, title, "doc.text.magnifyingglass")) }
        if cfg.calculator.enabled { out.append((cfg.calculator.advancedKeyword, L10n.t("feature.calculator.title"), "equal.circle")) }
        out.append((settingsKeyword, L10n.t("feature.settings.title"), "gearshape"))
        if let kw = sshKeyword(cfg) { out.append((kw, L10n.t("feature.terminal.title"), "terminal")) }
        if let kw = clipKeyword(cfg) { out.append((kw, L10n.t("feature.clipboard.title"), "doc.on.clipboard")) }
        if let kw = snipKeyword(cfg), !cfg.snippets.items.isEmpty { out.append((kw, L10n.t("feature.snippets.title"), "text.quote")) }
        if let kw = contactKeyword(cfg) { out.append((kw, L10n.t("feature.contacts.title"), "person.crop.circle")) }
        if let kw = mailKeyword(cfg) { out.append((kw, L10n.t("feature.mail.title"), "envelope")) }
        if let kw = dictionaryKeyword(cfg) { out.append((kw, L10n.t("feature.dictionary.title"), "character.book.closed")) }
        for t in Translation.keywords(cfg) { out.append((t.keyword, L10n.t("feature.\(t.id).title"), "translate")) }
        if let kw = musicKeyword(cfg) { out.append((kw, L10n.t("feature.music.title"), "music.note")) }
        if let kw = passKeyword(cfg) { out.append((kw, L10n.t("feature.passwords.title"), "key.fill")) }
        for w in wf { out.append((w.keyword, w.name, "bolt")) }
        if cfg.isEnabled(feature: "system") {
            for cmd in SystemCommand.allCases {
                if let s = cfg.system[cmd], s.enabled { out.append((s.keyword, cmd.title, cmd.symbol)) }
            }
        }
        for w in activeWeb(cfg) { out.append((w.keyword, w.title, w.isBookmark ? "bookmark" : "magnifyingglass")) }
        return out
    }

    static func keywordItem(_ k: (keyword: String, title: String, symbol: String)) -> SearchItem {
        SearchItem(id: "keyword:" + k.keyword, kind: .keyword, title: k.keyword, subtitle: k.title, path: nil,
                   argument: k.keyword + " ", action: .autocomplete(k.keyword + " "), icon: .symbol(k.symbol))
    }

    /// Keywords als normale Treffer im Standard-Modus (Datei, gibby, System, Web; kein Rechner).
    /// Systembefehl ohne Ziel und Websuche ohne {query} handeln direkt, der Rest vervollständigt.
    struct KeywordTarget {
        let keyword: String
        let item: SearchItem
        var isWeb = false   // Herkunft Websuche
    }

    static func keywordTargets(_ cfg: GibbyConfig, _ wf: [Workflow] = []) -> [KeywordTarget] {
        let complete = { (kw: String, title: String, icon: ItemIcon) in
            SearchItem(id: "keyword:" + kw, kind: .keyword, title: title, subtitle: kw, path: nil,
                       argument: kw + " ", action: .autocomplete(kw + " "), icon: icon)
        }
        var out: [KeywordTarget] = []
        for (_, k, title) in fileKeywords(cfg) where k.enabled {
            out.append(KeywordTarget(keyword: k.keyword, item: complete(k.keyword, title, .symbol("doc.text.magnifyingglass"))))
        }
        out.append(KeywordTarget(keyword: settingsKeyword, item: settingsItem))
        if let kw = sshKeyword(cfg) { out.append(KeywordTarget(keyword: kw, item: complete(kw, L10n.t("feature.terminal.title"), .terminal))) }
        if let kw = clipKeyword(cfg) {
            out.append(KeywordTarget(keyword: kw, item: complete(kw, L10n.t("feature.clipboard.title"), .symbol("doc.on.clipboard"))))
        }
        if let kw = snipKeyword(cfg) {
            out.append(KeywordTarget(keyword: kw, item: complete(kw, L10n.t("feature.snippets.title"), .symbol("text.quote"))))
        }
        if let kw = contactKeyword(cfg) {
            out.append(KeywordTarget(keyword: kw, item: complete(kw, L10n.t("feature.contacts.title"), .symbol("person.crop.circle"))))
        }
        if let kw = mailKeyword(cfg) {
            out.append(KeywordTarget(keyword: kw, item: complete(kw, L10n.t("feature.mail.title"), .symbol("envelope"))))
        }
        if let kw = dictionaryKeyword(cfg) {
            out.append(KeywordTarget(keyword: kw, item: complete(kw, L10n.t("feature.dictionary.title"), .symbol("character.book.closed"))))
        }
        for t in Translation.keywords(cfg) {
            out.append(KeywordTarget(keyword: t.keyword, item: complete(t.keyword, L10n.t("feature.\(t.id).title"), .symbol("translate"))))
        }
        if let kw = musicKeyword(cfg) {
            out.append(KeywordTarget(keyword: kw, item: complete(kw, L10n.t("feature.music.title"), .symbol("music.note"))))
        }
        if let kw = passKeyword(cfg) {
            out.append(KeywordTarget(keyword: kw, item: complete(kw, L10n.t("feature.passwords.title"), .symbol("key.fill"))))
        }
        // Snippet-Keyword direkt: exakt getippt + Enter fügt ein
        if cfg.isEnabled(feature: "snippets") {
            for s in cfg.snippets.items where !s.keyword.isEmpty { out.append(KeywordTarget(keyword: s.keyword, item: snippetItem(s))) }
        }
        // Ohne Argument führt Enter direkt aus, optional: Enter führt aus, Tab vervollständigt; sonst vervollständigen
        for w in wf {
            let item = w.needsQuery || w.output.showsRows ? complete(w.keyword, w.name, .symbol("bolt")) : workflowItem(w)
            out.append(KeywordTarget(keyword: w.keyword, item: item))
        }
        if cfg.isEnabled(feature: "system") {
            for cmd in SystemCommand.allCases {
                guard let s = cfg.system[cmd], s.enabled else { continue }
                out.append(KeywordTarget(keyword: s.keyword, item: cmd.needsTarget
                    ? complete(s.keyword, cmd.title, .symbol(cmd.symbol)) : systemItem(cmd, cfg)))
            }
        }
        for w in activeWeb(cfg) { out.append(KeywordTarget(keyword: w.keyword, item: web(w, ""), isWeb: true)) }
        return out.filter { !$0.keyword.isEmpty }
    }

    // MARK: Provider

    /// Ohne Text alle in fester Reihenfolge. Mit Text erst nach Matchqualität (Präfix vor Wortpräfix,
    /// `wi` -> `wiki` vor `kill-with-force`), dann in fester Reihenfolge.
    static func help(_ rest: String, _ cfg: GibbyConfig, _ wf: [Workflow] = []) -> [SearchResult] {
        let q = Query(rest)
        return keywords(cfg, wf).enumerated().compactMap { i, k -> SearchResult? in
            let order = -0.0001 * Double(i)
            guard !rest.isEmpty else { return SearchResult(item: keywordItem(k), score: order) }
            let v = [k.keyword, k.title].compactMap { Matcher.cheap(q, NormalizedName($0)) }.max()
            return v.map { SearchResult(item: keywordItem(k), score: $0 + order) }
        }.sorted { $0.score > $1.score }
    }

    static func settings(_ rest: String) -> [SearchResult] {
        guard !rest.isEmpty else { return [SearchResult(item: settingsItem, score: 2)] }
        let q = Query(rest)
        return SettingsPage.all.compactMap { p in
            guard let v = Matcher.cheap(q, NormalizedName(p.title)) ?? Matcher.cheap(q, NormalizedName(p.id)) else { return nil }
            let item = SearchItem(id: "settings:" + p.id, kind: .settings, title: p.title, subtitle: L10n.t("item.settings.title"),
                                  path: nil, argument: p.id, action: .openSettings(page: p.id), icon: .symbol("gearshape"))
            return SearchResult(item: item, score: 1 + v)
        }.sorted { $0.score > $1.score }
    }

    static var settingsItem: SearchItem {
        SearchItem(id: "settings", kind: .settings, title: L10n.t("item.settings.title"),
                   subtitle: L10n.t("item.settings.subtitle"), path: nil, argument: "",
                   action: .openSettings(page: nil), icon: .symbol("gearshape"))
    }

    /// Systembefehl ohne Ziel: Titel = Befehl, Untertitel = Keyword.
    static func systemItem(_ cmd: SystemCommand, _ cfg: GibbyConfig) -> SearchItem {
        SearchItem(id: "system:" + cmd.rawValue, kind: .system, title: cmd.title,
                   subtitle: cfg.system[cmd]?.keyword ?? "", path: nil, argument: cmd.rawValue,
                   action: .system(cmd, target: nil), icon: .symbol(cmd.symbol), confirm: cfg.system[cmd]?.confirm ?? false)
    }

    static func system(_ cmd: SystemCommand, _ rest: String, _ cfg: GibbyConfig, apps: () -> [RunningApp]) -> [SearchResult] {
        let confirm = cfg.system[cmd]?.confirm ?? false
        guard cmd.needsTarget else { return [SearchResult(item: systemItem(cmd, cfg), score: 2)] }
        let q = Query(rest)
        return cmd.targets(apps()).compactMap { app in
            var v = 1.0
            if !rest.isEmpty {
                // Angezeigter Name, dazu der Dateiname (englisch, z. B. "Activity Monitor" zu "Aktivitätsanzeige")
                let file = ((app.path as NSString).lastPathComponent as NSString).deletingPathExtension
                let names = (file.isEmpty || file == app.name ? [app.name] : [app.name, file]).map(NormalizedName.init)
                guard let m = names.compactMap({ Matcher.cheap(q, $0) ?? Matcher.subsequence(q, $0) }).max() else { return nil }
                v = m
            }
            let item = SearchItem(id: "system:\(cmd.rawValue):\(app.bundleID)", kind: .system, title: "\(cmd.title): \(app.name)",
                                  subtitle: app.path, path: app.path, argument: app.bundleID,
                                  action: .system(cmd, target: app.bundleID), icon: .app(bundleID: app.bundleID), confirm: confirm)
            return SearchResult(item: item, score: 1 + v)
        }.sorted { a, b in a.score != b.score ? a.score > b.score : a.item.title < b.item.title }
    }

    /// Websuche. Ohne Anfrage: Treffer mit Titel der Suche, Enter vervollständigt `<keyword> `.
    static func web(_ w: WebSearch, _ rest: String, fallback: Bool = false) -> SearchItem {
        let icon = w.host.map { ItemIcon.web(host: $0) } ?? .symbol(w.takesQuery ? "magnifyingglass" : "globe")
        if !w.takesQuery {
            return SearchItem(id: "web:" + w.id, kind: .webSearch, title: w.title, subtitle: w.url, path: nil,
                              argument: w.url, action: .openURL(w.url), icon: icon)
        }
        if rest.isEmpty {
            return SearchItem(id: "keyword:" + w.keyword, kind: .keyword, title: w.title, subtitle: w.keyword, path: nil,
                              argument: w.keyword + " ", action: .autocomplete(w.keyword + " "), icon: icon)
        }
        let url = w.url(for: rest)
        return SearchItem(id: (fallback ? "fallback:" : "web:") + w.id, kind: fallback ? .fallbackWebSearch : .webSearch,
                          title: L10n.t("item.web.searchFor", ["title": w.title, "query": rest]), subtitle: url, path: nil, argument: url,
                          action: .openURL(url), icon: icon)
    }

    /// Einziger Fallback: die Standardsuchmaschine (`effectiveDefaultSearch`).
    static func fallbacks(_ q: String, _ cfg: GibbyConfig) -> [SearchResult] {
        guard cfg.isEnabled(feature: "websearch"), let w = cfg.effectiveDefaultSearch else { return [] }
        return [SearchResult(item: web(w, q, fallback: true), score: 0)]
    }

    /// SSH-Keyword, wenn Terminal an ist.
    static func sshKeyword(_ cfg: GibbyConfig) -> String? {
        cfg.isEnabled(feature: "terminal") && !cfg.sshKeyword.isEmpty ? cfg.sshKeyword : nil
    }

    static func sshItem(_ h: SSHHost) -> SearchItem {
        SearchItem(id: "ssh:" + h.id, kind: .ssh, title: h.name, subtitle: L10n.t("item.ssh.subtitle", ["address": h.address]),
                   path: nil, argument: h.url, action: .ssh(h), icon: .terminal)
    }

    /// Aktive Hosts nach Name oder Adresse; leere Anfrage listet alle. `standard` = nur Name, Score unter Apps.
    static func ssh(_ rest: String, _ cfg: GibbyConfig, standard: Bool = false) -> [SearchResult] {
        guard cfg.isEnabled(feature: "terminal") else { return [] }
        let hosts = cfg.sshHosts.filter(\.enabled)
        if rest.isEmpty {
            return standard ? [] : hosts.enumerated().map { SearchResult(item: sshItem($1), score: 2 - 0.001 * Double($0)) }
        }
        let q = Query(rest)
        // Freie Adresse ohne gespeicherten Zugang (z. B. `ssh root@example.com`): nur nach dem Keyword.
        let adHoc: [SearchResult] = standard ? [] : SSHHost.adHoc(rest).map { h in
            let item = SearchItem(id: "ssh:" + h.id, kind: .ssh, title: L10n.t("item.ssh.adhoc", ["address": h.address]),
                                  subtitle: L10n.t("item.ssh.subtitle", ["address": h.address]),
                                  path: nil, argument: h.url, action: .ssh(h), icon: .terminal)
            return [SearchResult(item: item, score: 0.5)]
        } ?? []
        let matches = hosts.compactMap { h -> SearchResult? in
            let names = standard ? [h.name] : [h.name, h.address]
            let v = names.compactMap { n -> Double? in
                let nn = NormalizedName(n)
                return Matcher.cheap(q, nn) ?? Matcher.subsequence(q, nn)
            }.max()
            guard let v else { return nil }
            return SearchResult(item: sshItem(h), score: standard ? v - 1 : 1 + v)
        }.sorted { a, b in a.score != b.score ? a.score > b.score : a.item.title < b.item.title }
        return matches + adHoc
    }

    // MARK: Workflows

    /// Workflow als Treffer: Enter führt aus. Optionales Argument: Tab vervollständigt `<keyword> `.
    static func workflowItem(_ w: Workflow, argument: String? = nil) -> SearchItem {
        SearchItem(id: "workflow:" + w.id, kind: .workflow, title: w.name, subtitle: L10n.t("item.workflow." + w.output.rawValue),
                   path: nil, argument: argument ?? "", action: .workflow(id: w.id, argument: argument), icon: .symbol("bolt"),
                   autocomplete: w.argument == .optional && argument == nil ? w.keyword + " " : nil)
    }

    /// `<keyword> <rest>`: Ergebnisliste (aus `list`), sonst ein Treffer zum Ausführen.
    /// Pflicht-Argument fehlt: Treffer ohne Wirkung mit Hinweis. Liste noch nicht da: „lädt…“ bzw. Enter führt aus.
    static func workflow(_ w: Workflow, _ rest: String, list: WorkflowList?) -> [SearchResult] {
        let needsArg = w.needsQuery && rest.isEmpty
        if needsArg {
            let item = SearchItem(id: "workflow:" + w.id, kind: .workflow, title: w.name, subtitle: L10n.t("item.workflow.needsArg"),
                                  path: nil, argument: "", action: .autocomplete(w.keyword + " "), icon: .symbol("bolt"))
            return [SearchResult(item: item, score: 2)]
        }
        if w.output.showsRows, let list, list.id == w.id, w.liveFilter || list.query == rest {
            if let error = list.error {
                let item = SearchItem(id: "workflow:" + w.id, kind: .workflow, title: w.name, subtitle: error, path: nil,
                                      argument: rest, action: .workflow(id: w.id, argument: rest), icon: .symbol("exclamationmark.triangle"))
                return [SearchResult(item: item, score: 2)]
            }
            if w.output == .sections, !list.sections.isEmpty {
                return Translation.sectionRows(list.sections, url: list.url, idPrefix: "workflow:\(w.id):s", limit: Translation.maxRows)
                    .enumerated().map { SearchResult(item: $1, score: 2 - 0.001 * Double($0)) }
            }
            if w.output == .sections || list.items.isEmpty {
                let item = SearchItem(id: "workflow:" + w.id, kind: .workflow, title: L10n.t("item.workflow.empty"), subtitle: w.name,
                                      path: nil, argument: rest, action: .workflow(id: w.id, argument: rest), icon: .symbol("bolt"))
                return [SearchResult(item: item, score: 2)]
            }
            return list.items.enumerated().map { i, it in
                let item = SearchItem(id: "workflow:\(w.id):\(i):" + it.arg, kind: .workflow, title: it.title, subtitle: it.subtitle,
                                      path: nil, argument: it.arg, action: .workflowItem(id: w.id, arg: it.arg), icon: .symbol("bolt"))
                return SearchResult(item: item, score: 2 - 0.001 * Double(i))
            }
        }
        var item = workflowItem(w, argument: rest)
        if w.output.showsRows, w.liveFilter {
            item = SearchItem(id: item.id, kind: .workflow, title: w.name, subtitle: L10n.t("item.workflow.loading"), path: nil,
                              argument: rest, action: item.action, icon: item.icon)
        }
        return [SearchResult(item: item, score: 2)]
    }

    // MARK: Zwischenablage und Snippets

    /// Verlaufseintrag: Titel = Vorschau (Bild: Größe), Untertitel = relative Zeit, Icon = Quell-App bzw. Vorschaubild.
    static func clipboardItem(_ e: ClipboardEntry, imagePath: String?, now: Date, relative: RelativeDateTimeFormatter) -> SearchItem {
        let title = e.kind == .image ? L10n.t("item.clip.image", ["size": "\(e.width)×\(e.height)"]) : e.preview
        let time = age(e.date, now: now, relative)
        let icon: ItemIcon = imagePath.map { .thumbnail(path: $0) } ?? e.app.map { .app(bundleID: $0) } ?? .symbol("doc.on.clipboard")
        return SearchItem(id: "clip:" + e.id, kind: .clipboard, title: title, subtitle: time, path: imagePath, argument: e.id,
                          action: .clipboard(id: e.id), icon: icon)
    }

    static func age(_ date: Date, now: Date, _ relative: RelativeDateTimeFormatter) -> String {
        now.timeIntervalSince(date) < 60 ? L10n.t("item.clip.now") : relative.localizedString(for: date, relativeTo: now)
    }

    /// Relative Zeit („vor 5 Min.“) in der Sprache von L10n.
    static func relativeFormatter() -> RelativeDateTimeFormatter {
        let f = RelativeDateTimeFormatter()
        f.locale = Locale(identifier: L10n.language)
        f.unitsStyle = .short
        return f
    }

    static func snippetItem(_ s: Snippet) -> SearchItem {
        let preview = Snippet.preview(s.text)
        let subtitle = [s.keyword, s.collection, preview].filter { !$0.isEmpty }.joined(separator: " · ")
        return SearchItem(id: "snippet:" + s.id, kind: .snippet, title: s.name.isEmpty ? preview : s.name, subtitle: subtitle,
                          path: nil, argument: s.id, action: .snippet(id: s.id), icon: .symbol("text.quote"))
    }

    /// Snippets nach Name, Keyword, Sammlung (auch Subsequenz) und Textanfang. Leer = alle nach Sammlung und Name.
    static func snippets(_ rest: String, _ cfg: GibbyConfig) -> [SearchResult] {
        guard cfg.isEnabled(feature: "snippets") else { return [] }
        let all = cfg.snippets.items.sorted { a, b in
            a.collection != b.collection ? a.collection.localizedStandardCompare(b.collection) == .orderedAscending
                : a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
        if rest.isEmpty { return all.enumerated().map { SearchResult(item: snippetItem($1), score: 2 - 0.001 * Double($0)) } }
        let q = Query(rest)
        return all.compactMap { s -> SearchResult? in
            let names = [s.name, s.keyword, s.collection].filter { !$0.isEmpty }.map(NormalizedName.init)
            let v = names.compactMap { Matcher.cheap(q, $0) ?? Matcher.subsequence(q, $0) }.max()
                ?? Matcher.cheap(q, NormalizedName(String(s.text.prefix(200)))).map { $0 * 0.5 }
            guard let v else { return nil }
            return SearchResult(item: snippetItem(s), score: 1 + v)
        }.sorted { a, b in a.score != b.score ? a.score > b.score : a.item.title < b.item.title }
    }

    // MARK: Kontakte

    /// Titel = Name (sonst Firma), Untertitel = Firma und erste E-Mail bzw. Nummer.
    static func contactItem(_ c: Contact) -> SearchItem {
        let detail = [c.name.isEmpty ? "" : c.organization, c.emails.first ?? c.phones.first ?? ""].filter { !$0.isEmpty }
        return SearchItem(id: "contact:" + c.id, kind: .contact, title: c.title,
                          subtitle: detail.isEmpty ? L10n.t("feature.contacts.title") : detail.joined(separator: " · "),
                          path: nil, argument: c.id, action: .contact(id: c.id), icon: .symbol("person.crop.circle.fill"))
    }

    /// `standard`: nur Name, Firma, Spitzname, Score unter Apps. Sonst auch E-Mail und Telefon.
    /// Höchstens `limit` Treffer; Einträge erst nach dem Sortieren bauen (viele Treffer bei `contact 555`).
    static func contacts(_ rest: String, _ index: ContactIndex, standard: Bool, limit: Int) -> [SearchResult] {
        guard !rest.isEmpty else { return [] }
        let hits = index.search(rest, details: !standard).map { (contact: $0.contact, quality: $0.quality, title: $0.contact.title) }
            .sorted { a, b in a.quality != b.quality ? a.quality > b.quality : a.title < b.title }
        return hits.prefix(limit).map { hit in
            SearchResult(item: contactItem(hit.contact), score: standard ? hit.quality - 1 : 1 + hit.quality)
        }
    }

    // MARK: Mails

    /// Titel = Betreff, Untertitel = Absender und Datum (Sprache der App). Icon der Mail-App.
    static func mailItem(_ m: MailMessage, _ dates: DateFormatter) -> SearchItem {
        let subtitle = [m.sender, m.date.map(dates.string(from:)) ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
        return SearchItem(id: "mail:" + m.path, kind: .mail, title: m.subject.isEmpty ? L10n.t("item.mail.noSubject") : m.subject,
                          subtitle: subtitle, path: nil, argument: m.path, action: .mail(m), icon: .app(bundleID: MailSearch.appBundleID))
    }

    static func mailDateFormatter() -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: L10n.language)
        f.dateStyle = .medium
        f.timeStyle = .short
        return f
    }

    /// Ohne Text oder ungeprüft (nil) nichts. Sonst Treffer (neueste zuerst, höchstens `limit`, während des Suchlaufs
    /// schrittweise) oder eine Zeile: Suche läuft, kein Festplattenvollzugriff (Enter: Einstellungen > Mail mit dem
    /// Einrichtungsassistenten), Mail-Ordner nicht gefunden, nichts gefunden (mit Zahl durchsuchter Mails).
    /// Zeitbudget vorbei: Treffer bis dahin plus Zeile „durchsucht bis <Datum> – Suche eingrenzen“.
    static func mail(_ rest: String, keyword: String, status: MailStatus?, limit: Int) -> [SearchResult] {
        guard !rest.isEmpty, let status else { return [] }
        let again = keyword + " " + rest
        func note(_ id: String, _ title: String, _ subtitle: String, _ action: ItemAction, _ icon: ItemIcon) -> SearchItem {
            SearchItem(id: "mail:" + id, kind: .mail, title: title, subtitle: subtitle, path: nil, argument: again,
                       action: action, icon: icon)
        }
        func scanned(_ n: Int) -> String {
            L10n.t("item.mail.scanned", ["count": n.formatted(.number.locale(Locale(identifier: L10n.language)))])
        }
        func hits(_ list: [MailMessage]) -> [SearchItem] {
            let dates = mailDateFormatter()
            return MailSearch.sorted(list).prefix(limit).map { mailItem($0, dates) }
        }
        let mailIcon = ItemIcon.app(bundleID: MailSearch.appBundleID)
        let searching = note("loading", L10n.t("item.mail.searching"), rest, .autocomplete(again), .symbol("magnifyingglass"))
        let rows: [SearchItem]
        switch status {
        case .searching, .done(.partial([])):
            rows = [searching]
        case .denied, .done(.noAccess):
            rows = [note("denied", L10n.t("item.mail.denied"), L10n.t("item.mail.denied.hint"), .openSettings(page: "mail"),
                         .symbol("lock.shield"))]
        case .done(.noFolder):
            rows = [note("noFolder", L10n.t("item.mail.noFolder"), L10n.t("item.mail.noFolder.hint"), .openSettings(page: "mail"),
                         .symbol("exclamationmark.magnifyingglass"))]
        case .done(.found(let list)) where list.isEmpty:
            rows = [note("empty", L10n.t("item.mail.none"), rest, .autocomplete(again), mailIcon)]
        case .done(.noMatch(let n)):
            rows = [note("empty", L10n.t("item.mail.none"), scanned(n), .autocomplete(again), mailIcon)]
        case .done(.partial(let list)), .done(.found(let list)):
            rows = hits(list)
        case .done(.stopped(let list, let n, let until)):
            let day = until.map { $0.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted).locale(Locale(identifier: L10n.language))) }
            let title = day.map { L10n.t("item.mail.stopped", ["date": $0]) } ?? L10n.t("item.mail.stopped.none")
            rows = Array(hits(list).prefix(max(0, limit - 1)))
                + [note("stopped", title, scanned(n), .autocomplete(again), .symbol("clock.arrow.circlepath"))]
        }
        return rows.enumerated().map { SearchResult(item: $1, score: 3 - 0.001 * Double($0)) }
    }

    // MARK: Wörterbuch

    /// Ohne Text nichts. `definition` nil = Abfrage läuft („Suche …“), `.some(nil)` = kein Eintrag.
    /// Treffer: Titel = Wort, Untertitel = gekürzte Definition, Wert = volle Definition, Enter öffnet die Wörterbuch-App.
    static func dictionary(_ rest: String, keyword: String, definition: String??) -> [SearchResult] {
        guard !rest.isEmpty else { return [] }
        let again = keyword + " " + rest
        let item: SearchItem
        switch definition {
        case .some(.some(let text)):
            item = SearchItem(id: "define:" + rest, kind: .dictionary, title: rest, subtitle: Definitions.summary(text), path: nil,
                              argument: text, action: .openURL(Definitions.url(rest)), icon: .app(bundleID: Definitions.appBundleID))
        case .some(.none):
            item = SearchItem(id: "define:none", kind: .dictionary, title: L10n.t("item.define.none"), subtitle: rest, path: nil,
                              argument: again, action: .autocomplete(again), icon: .symbol("character.book.closed"))
        case .none:
            item = SearchItem(id: "define:loading", kind: .dictionary, title: L10n.t("item.define.searching"), subtitle: rest,
                              path: nil, argument: again, action: .autocomplete(again), icon: .symbol("magnifyingglass"))
        }
        return [SearchResult(item: item, score: 3)]
    }

    // MARK: Übersetzung

    /// Zeilen eines Übersetzungsdienstes. Kein Text (unter 2 Zeichen): nichts. `result` nil = Anfrage läuft.
    /// Text (DeepL): eine Zeile, Titel = Übersetzung, Untertitel = „DeepL, DE→EN-US“, Enter kopiert.
    /// Abschnitte: je Wortart eine Zeile (siehe `Translation.sectionRows`). Fehler: eine Zeile mit verständlichem Text,
    /// Enter öffnet bei fehlendem oder ungültigem Schlüssel die Einstellungen, sonst neuer Versuch.
    static func translation(_ rest: String, keyword: String, title: String, request: TranslationRequest?,
                            result: Result<TranslationAnswer, TranslationError>?, limit: Int) -> [SearchResult] {
        guard let request else { return [] }
        let again = keyword + " " + rest
        let id = "translate:" + request.provider
        func note(_ suffix: String, _ t: String, _ sub: String, _ action: ItemAction, _ symbol: String) -> SearchItem {
            SearchItem(id: id + ":" + suffix, kind: .translation, title: t, subtitle: sub, path: nil, argument: again, action: action,
                       icon: .symbol(symbol))
        }
        let rows: [SearchItem]
        switch result {
        case .none:
            rows = [note("loading", L10n.t("item.translate.loading", ["name": title]), request.text, .autocomplete(again), "translate")]
        case .failure(let e):
            rows = [e.needsSettings
                ? note("error", e.message(title), L10n.t("item.translate.settings"), .openSettings(page: "translation"), "exclamationmark.triangle")
                : note("error", e.message(title), request.text, .autocomplete(again), "exclamationmark.triangle")]
        case .success(.text(let t, let source, let target)):
            rows = [SearchItem(id: id + ":text", kind: .translation, title: t, subtitle: DeepL.subtitle(source: source, target: target),
                               path: nil, argument: t, action: .copyText(t), icon: .symbol("translate"))]
        case .success(.sections(let sections, let url)):
            rows = sections.isEmpty ? [note("none", L10n.t("item.translate.none"), request.text, .autocomplete(again), "translate")]
                : Translation.sectionRows(sections, url: url, idPrefix: id, limit: min(limit, Translation.maxRows))
        }
        return rows.enumerated().map { SearchResult(item: $1, score: 3 - 0.001 * Double($0)) }
    }

    // MARK: Musik

    static func musicCommandItem(_ c: MusicCommand) -> SearchItem {
        SearchItem(id: "music:" + c.rawValue, kind: .music, title: c.title, subtitle: L10n.t("feature.music.title"), path: nil,
                   argument: c.rawValue, action: .music(c), icon: .symbol(c.symbol))
    }

    static func openMusicItem(_ subtitle: String) -> SearchItem {
        SearchItem(id: "music:open", kind: .music, title: L10n.t("item.music.open"), subtitle: subtitle, path: AppleMusic.appPath,
                   argument: AppleMusic.appPath, action: .openApp(path: AppleMusic.appPath), icon: .file(path: AppleMusic.appPath))
    }

    /// Aktueller Titel, Enter schaltet Wiedergabe/Pause. Icon = Cover, sonst Note.
    static func nowPlayingItem(_ n: NowPlaying) -> SearchItem {
        let detail = [n.artist, n.album].filter { !$0.isEmpty }.joined(separator: " · ")
        return SearchItem(id: "music:now", kind: .music, title: n.title,
                          subtitle: L10n.t(n.playing ? "item.music.playing" : "item.music.paused", ["detail": detail]),
                          path: nil, argument: MusicCommand.playPause.rawValue, action: .music(.playPause),
                          icon: n.artwork.map { .thumbnail(path: $0) } ?? .symbol("music.note"))
    }

    static func musicHitItem(_ h: MusicHit) -> SearchItem {
        let symbol = switch h.kind {
        case .track: "music.note"
        case .album: "square.stack"
        case .playlist: "music.note.list"
        }
        let subtitle = [L10n.t("item.music." + h.kind.rawValue), h.detail].filter { !$0.isEmpty }.joined(separator: " · ")
        return SearchItem(id: "music:\(h.kind.rawValue):" + h.id, kind: .music, title: h.title, subtitle: subtitle, path: nil,
                          argument: h.id, action: .musicPlay(kind: h.kind, id: h.id), icon: .symbol(symbol))
    }

    /// „Musik freigeben“: Enter fragt das Automation-Recht an bzw. öffnet den Einrichtungsassistenten.
    static var musicAccessItem: SearchItem {
        SearchItem(id: "music:access", kind: .music, title: L10n.t("item.music.access"), subtitle: L10n.t("item.music.denied"),
                   path: nil, argument: "", action: .musicAccess, icon: .symbol("lock.fill"))
    }

    /// Fehlerzeile; Enter versucht es erneut. Fehlendes Recht: „Musik freigeben“.
    static func musicErrorItem(_ e: MusicError, retry: String) -> SearchItem {
        let title: String, detail: String
        switch e {
        case .denied: return musicAccessItem
        case .timedOut: (title, detail) = (L10n.t("item.music.timeout"), L10n.t("item.music.retry"))
        case .failed(let text): (title, detail) = (L10n.t("item.music.failed"), text)
        }
        return SearchItem(id: "music:error", kind: .music, title: title, subtitle: detail, path: nil, argument: retry,
                          action: .autocomplete(retry), icon: .symbol("exclamationmark.triangle"))
    }

    /// Ohne Text: aktueller Titel (bzw. Freigabe- oder Fehlerzeile), alle Befehle, Musik öffnen.
    /// Mit Text: passende Befehle, dann Mediathek-Treffer (`hits`, nil = lädt noch); App zu: Musik öffnen.
    /// `authorized == false`: keine Abfragen, Zeile „Musik freigeben“.
    static func music(_ rest: String, keyword: String, running: Bool, authorized: Bool, now: NowPlaying?, hits: [MusicHit]?,
                      error: MusicError?) -> [SearchResult] {
        var out: [SearchResult] = []
        func add(_ item: SearchItem) { out.append(SearchResult(item: item, score: 3 - 0.001 * Double(out.count))) }
        let again = keyword + " " + rest
        if rest.isEmpty {
            if running, !authorized { add(musicAccessItem) }
            else if running, let error { add(musicErrorItem(error, retry: keyword)) }
            else if running, let now { add(nowPlayingItem(now)) }
            MusicCommand.allCases.forEach { add(musicCommandItem($0)) }
            add(openMusicItem(AppleMusic.appPath))
            return out
        }
        let q = Query(rest)
        let commands = MusicCommand.allCases.compactMap { c -> (MusicCommand, Double)? in
            [c.title, c.aliases].compactMap { Matcher.cheap(q, NormalizedName($0)) }.max().map { (c, $0) }
        }
        commands.sorted { $0.1 > $1.1 }.forEach { add(musicCommandItem($0.0)) }
        guard running else { add(openMusicItem(L10n.t("item.music.closed"))); return out }
        guard authorized else { add(musicAccessItem); return out }
        if let error { add(musicErrorItem(error, retry: again)); return out }
        guard let hits else {
            add(SearchItem(id: "music:loading", kind: .music, title: L10n.t("item.music.searching"), subtitle: rest, path: nil,
                           argument: again, action: .autocomplete(again), icon: .symbol("magnifyingglass")))
            return out
        }
        if hits.isEmpty, commands.isEmpty {
            add(SearchItem(id: "music:empty", kind: .music, title: L10n.t("item.music.none"), subtitle: rest, path: nil,
                           argument: again, action: .autocomplete(again), icon: .symbol("music.note")))
        }
        hits.forEach { add(musicHitItem($0)) }
        return out
    }

    // MARK: Passwörter

    /// Titel = Eintrag, Untertitel = Benutzername, Host, Anbieter. Nie das Passwort.
    static func passwordItem(_ i: PasswordItem) -> SearchItem {
        let detail = [i.username, i.hosts.first ?? "", i.provider.title].filter { !$0.isEmpty }.joined(separator: " · ")
        return SearchItem(id: "pass:\(i.provider.rawValue):" + i.id, kind: .password, title: i.title, subtitle: detail, path: nil,
                          argument: i.id, action: .password(i.provider, id: i.id), icon: .password(i.provider))
    }

    /// Zustand eines Anbieters für die Liste. `index` nil = noch nicht geladen.
    struct PasswordSource {
        let provider: PasswordProviderID
        let status: PasswordStatus?
        let loading: Bool
        let index: PasswordIndex?
        var notice: String? = nil
    }

    /// Ohne Text: Zustandszeilen (Lade …, Entsperren, Fehler), dann alle Einträge nach Titel.
    /// Mit Text: Treffer nach Qualität, Zustandszeilen danach (Enter soll den besten Treffer kopieren).
    /// Kein Anbieter installiert: eine Zeile, Enter öffnet die Einstellungen.
    static func passwords(_ rest: String, keyword: String, sources: [PasswordSource], limit: Int) -> [SearchResult] {
        let again = keyword + " "
        var rows: [SearchItem] = []
        for s in sources where s.index == nil {
            let name = s.provider.title
            switch s.status {
            case .notInstalled: continue
            case .locked:
                rows.append(SearchItem(id: "pass:unlock:" + s.provider.rawValue, kind: .password,
                                       title: L10n.t("item.pass.unlock", ["name": name]), subtitle: L10n.t("item.pass.unlock.subtitle"),
                                       path: nil, argument: "", action: .passwordUnlock(s.provider), icon: .password(s.provider)))
            case .error(let text) where !s.loading:
                rows.append(SearchItem(id: "pass:error:" + s.provider.rawValue, kind: .password,
                                       title: L10n.t("item.pass.error", ["name": name]), subtitle: text, path: nil, argument: again,
                                       action: .autocomplete(again), icon: .symbol("exclamationmark.triangle")))
            default:
                rows.append(SearchItem(id: "pass:loading:" + s.provider.rawValue, kind: .password,
                                       title: L10n.t("item.pass.loading", ["name": name]), subtitle: keyword, path: nil, argument: again,
                                       action: .autocomplete(again), icon: .password(s.provider)))
            }
        }
        if !sources.isEmpty, sources.allSatisfy({ $0.status == .notInstalled }) {
            rows.append(SearchItem(id: "pass:none", kind: .password, title: L10n.t("item.pass.none"),
                                   subtitle: L10n.t("item.pass.none.subtitle"), path: nil, argument: "passwords",
                                   action: .openSettings(page: "passwords"), icon: .symbol("key.fill")))
        }
        // Ohne Text: je Anbieter die ersten `limit` (Index ist nach Titel sortiert), dann gemischt
        var found: [PasswordItem]
        if rest.isEmpty {
            found = sources.flatMap { s -> [PasswordItem] in (s.index?.entries.prefix(limit) ?? []).map(\.item) }
            found.sort { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        } else {
            var hits = sources.flatMap { s -> [(item: PasswordItem, quality: Double)] in s.index?.search(rest) ?? [] }
            hits.sort { a, b in a.quality != b.quality ? a.quality > b.quality : a.item.title < b.item.title }
            found = hits.prefix(limit).map(\.item)
        }
        // Hinweise (z. B. Abgleich fehlgeschlagen) stehen immer am Ende und verdrängen dafür Einträge
        let notices = sources.compactMap { s in s.notice.map { (s.provider, $0) } }.map { p, text in
            SearchItem(id: "pass:notice:" + p.rawValue, kind: .password, title: L10n.t("item.pass.syncFailed", ["name": p.title]),
                       subtitle: text, path: nil, argument: again, action: .autocomplete(again), icon: .symbol("exclamationmark.triangle"))
        }
        let items = found.prefix(max(0, limit - rows.count - notices.count)).map(passwordItem)
        let all = (rest.isEmpty ? rows + items : items + rows) + notices
        return all.enumerated().map { SearchResult(item: $1, score: 3 - 0.001 * Double($0)) }
    }

    /// `example.org` -> `https://example.org`. Volle http(s)-URLs bleiben, wie sie sind.
    static func url(_ t: String) -> String? {
        guard !t.contains(" "), !t.isEmpty else { return nil }
        let lower = t.lowercased()
        if lower.hasPrefix("https://") || lower.hasPrefix("http://") {
            return t.count > (lower.hasPrefix("https://") ? 8 : 7) ? t : nil
        }
        let hostPort = lower.prefix { $0 != "/" && $0 != "?" && $0 != "#" }
        let host = hostPort.prefix { $0 != ":" }
        let port = hostPort.dropFirst(host.count + 1)
        if host.count < hostPort.count, port.isEmpty || !port.allSatisfy({ $0.isASCII && $0.isNumber }) { return nil }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2, let tld = labels.last, tld.count >= 2, tld.allSatisfy({ $0.isASCII && $0.isLetter }) else { return nil }
        for l in labels {
            guard !l.isEmpty, !l.hasPrefix("-"), !l.hasSuffix("-"),
                  l.allSatisfy({ ($0.isASCII && ($0.isLetter || $0.isNumber)) || $0 == "-" }) else { return nil }
        }
        return "https://" + t
    }

    static func urlItem(_ url: String) -> SearchItem {
        SearchItem(id: "url:" + url, kind: .url, title: url, subtitle: L10n.t("item.url.subtitle"), path: nil, argument: url,
                   action: .openURL(url), icon: .web(url: url, else: "globe"))
    }

    static func trim(_ s: Substring) -> String { s.trimmingCharacters(in: .whitespaces) }
}
