import AppKit
import GibbyCore

/// Unterseiten von Funktionen. Raw-Werte = Seiten-IDs aus `SettingsPage.all` (Kern).
enum FeatureSection: String, CaseIterable {
    case files, websearch, bookmarks, calculator, system, clipboard, snippets

    /// Auch die alte Seite "standard" (Fallback-Suchen) landet bei der Websuche.
    init?(_ id: String) {
        if id == "standard" { self = .websearch } else if let s = FeatureSection(rawValue: id) { self = s } else { return nil }
    }

    var title: String { L10n.t("page." + rawValue) }

    var symbol: String {
        switch self {
        case .files: "doc.text.magnifyingglass"
        case .websearch: "globe"
        case .bookmarks: "bookmark.fill"
        case .calculator: "plus.forwardslash.minus"
        case .system: "power"
        case .clipboard: "doc.on.clipboard"
        case .snippets: "text.quote"
        }
    }

    @MainActor func makePage() -> SettingsPageController {
        switch self {
        case .files: FileSearchPage()
        case .websearch: WebSearchPage()
        case .bookmarks: WebSearchPage(bookmarks: true)
        case .calculator: CalculatorPage()
        case .system: SystemPage()
        case .clipboard: ClipboardPage()
        case .snippets: SnippetsPage()
        }
    }
}

/// Funktionen: Reiter oben, Inhalt darunter mit Crossfade. Unterseiten werden erst beim Öffnen gebaut.
final class FeaturesPage: NSViewController, SettingsPageController {
    private var pages: [FeatureSection: SettingsPageController] = [:]
    private var hits = Set(FeatureSection.allCases)
    private var query = ""
    private(set) var current = FeatureSection.files
    private let tabs = GSegmented(FeatureSection.allCases.map { (title: $0.title, symbol: $0.symbol) })
    private let container = NSView()

    override func loadView() {
        tabs.onAction = { [weak self] in self?.tabChanged() }

        let root = NSView()
        container.wantsLayer = true
        for v in [tabs, container] {
            v.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(v)
        }
        NSLayoutConstraint.activate([
            tabs.topAnchor.constraint(equalTo: root.safeAreaLayoutGuide.topAnchor, constant: 14),
            tabs.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            // Wunschbreite 760; nie schmaler als alle Titel (Mindestbreite der Leiste, Fenster-Mindestbreite passt dazu)
            { let w = tabs.widthAnchor.constraint(equalToConstant: 760); w.priority = .defaultLow; return w }(),
            tabs.widthAnchor.constraint(lessThanOrEqualTo: root.widthAnchor, constant: -32),
            container.topAnchor.constraint(equalTo: tabs.bottomAnchor, constant: 6),
            container.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            container.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            container.trailingAnchor.constraint(equalTo: root.trailingAnchor),
        ])
        view = root
        show(current, animated: false)
    }

    private func tabChanged() {
        let all = FeatureSection.allCases
        if all.indices.contains(tabs.selected) { show(all[tabs.selected]) }
    }

    private func page(_ s: FeatureSection) -> SettingsPageController {
        if let p = pages[s] { return p }
        let p = s.makePage()
        pages[s] = p
        if !query.isEmpty { _ = p.filter(query) }
        return p
    }

    func show(_ section: FeatureSection, animated: Bool = true) {
        _ = view
        current = section
        let p = page(section)
        if p.parent !== self {
            settingsEndEditing(in: container)
            if animated { SettingsStyle.crossfade(container) }
            children.forEach { $0.removeFromParent() }
            container.subviews.forEach { $0.removeFromSuperview() }
            addChild(p)
            p.view.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(p.view)
            NSLayoutConstraint.activate([
                p.view.topAnchor.constraint(equalTo: container.topAnchor),
                p.view.bottomAnchor.constraint(equalTo: container.bottomAnchor),
                p.view.leadingAnchor.constraint(equalTo: container.leadingAnchor),
                p.view.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            ])
        }
        if let i = FeatureSection.allCases.firstIndex(of: section) { tabs.select(i, animated: animated) }
    }

    func filter(_ query: String) -> Bool {
        _ = view
        self.query = query
        hits = Set(FeatureSection.allCases.filter { s in
            let byTitle = !query.isEmpty && settingsMatches(s.title, query)
            return page(s).filter(byTitle ? "" : query) || byTitle
        })
        tabs.disabled = Set(FeatureSection.allCases.indices.filter { !hits.contains(FeatureSection.allCases[$0]) })
        if !hits.contains(current), let first = FeatureSection.allCases.first(where: hits.contains) {
            show(first)
        }
        return !hits.isEmpty
    }

    func refresh() { pages.values.forEach { $0.refresh() } }
}

// MARK: Dateisuche

final class FileSearchPage: FormPage {
    override var signature: String {
        let f = ConfigStore.shared.config.fileSearch
        return [f.open.keyword, f.find.keyword, f.content.keyword, f.tags.keyword].joined(separator: "\u{1}")
    }

    override func build() {
        let f = ConfigStore.shared.config.fileSearch
        section(S("files.keywords"))
        keyword(S("files.open"), "doc.fill", .systemTeal, \.fileSearch.open, hint: S("files.open.hint"))
        keyword(S("files.find"), "folder.fill", .systemCyan, \.fileSearch.find, hint: S("files.find.hint"))
        keyword(S("files.content"), "doc.text.magnifyingglass", .systemPurple, \.fileSearch.content,
                hint: S("files.content.hint"))
        keyword(S("files.tags"), "tag.fill", .systemRed, \.fileSearch.tags, hint: S("files.tags.hint"))
        row(S("files.space"), binder.toggle(\.fileSearch.quickSpace), icon: SettingsStyle.badge("space", .systemGray, size: 22),
            hint: S("files.space.hint"), terms: "quickSpace")

        section(S("files.results"))
        row(S("files.limit"), binder.number(1...200, { $0.fileSearch.resultLimit }, { $0.fileSearch.resultLimit = $1 }),
            icon: SettingsStyle.badge("list.number", .systemBlue, size: 22), hint: S("files.limit.hint"), terms: "Limit")
        row(S("files.hidden"), binder.toggle(\.fileSearch.showHidden), icon: SettingsStyle.badge("eye.fill", .systemIndigo, size: 22),
            hint: S("files.hidden.hint"), terms: "showHidden")
        row(S("files.kinds"), binder.text(width: 240,
            { $0.fileSearch.excludedKinds.joined(separator: ", ") },
            { c, s in
                c.fileSearch.excludedKinds = s.split(separator: ",")
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                    .filter { !$0.isEmpty }
            }), icon: SettingsStyle.badge("eye.slash.fill", .systemGray, size: 22), hint: S("files.kinds.hint"),
            terms: "excludedKinds")

        examples([
            (f.open.keyword + " " + S("files.ex.open.q"), S("files.ex.open")),
            ("' " + S("files.ex.open.q"), S("files.ex.space")),
            (f.find.keyword + " " + S("files.ex.open.q"), S("files.ex.find")),
            (f.content.keyword + " " + S("files.ex.content.q"), S("files.ex.content")),
            (f.tags.keyword + " " + S("files.ex.tags.q"), S("files.ex.tags")),
        ])
    }

    /// Zeile: Schalter, Icon, Name, Keyword-Feld.
    private func keyword(_ label: String, _ symbol: String, _ color: NSColor,
                         _ kp: WritableKeyPath<GibbyConfig, KeywordSetting>, hint: String) {
        row(label, binder.text(width: 110, mono: true, kp.appending(path: \.keyword)),
            icon: SettingsStyle.badge(symbol, color, size: 22), hint: hint,
            terms: ConfigStore.shared.config[keyPath: kp].keyword, toggle: binder.toggle(kp.appending(path: \.enabled)))
    }
}

// MARK: Rechner

final class CalculatorPage: FormPage {
    override var signature: String { ConfigStore.shared.config.calculator.advancedKeyword }

    override func build() {
        let kw = ConfigStore.shared.config.calculator.advancedKeyword
        section(L10n.t("page.calculator"))
        row(S("calc.enabled"), binder.toggle(\.calculator.enabled),
            icon: SettingsStyle.badge("plus.forwardslash.minus", .systemOrange, size: 22), hint: S("calc.enabled.hint"))
        row(S("calc.advanced"), binder.text(width: 80, mono: true, \.calculator.advancedKeyword),
            icon: SettingsStyle.badge("function", .systemOrange, size: 22), hint: S("calc.advanced.hint"), terms: "Keyword =")
        examples([
            ("15*3", S("calc.ex.basic")),
            ("(2+3)^2", "25"),
        ])
        // Ergebnisse rechnet die echte Engine, wie im Launcher (Selftest Phase 27 prüft die Liste).
        examples(Self.advancedExamples.map { (kw + " " + $0, Calculator.evaluate("=" + $0)?.display ?? "") },
                 title: S("calc.ex.advanced.title"))
    }

    static let advancedExamples = [
        "sqrt(144)", "2^10", "sin(pi/2)", "cos(dtor(60))", "log(1000)", "log2(1024)", "ln(e^2)",
        "exp(1)", "abs(-42)", "floor(7/2)", "ceil(4.2)", "round(pi*100)/100", "rtod(pi)", "(12*7)/3 + 2^4",
    ]
}

// MARK: System

final class SystemPage: FormPage {
    override var signature: String {
        let s = ConfigStore.shared.config.system
        return SystemCommand.allCases.map { s[$0]?.keyword ?? "" }.joined(separator: "\u{1}")
    }

    override func build() {
        section(S("system.commands"))
        for cmd in SystemCommand.allCases {
            let keyword = binder.text(width: 120, mono: true, { $0.system[cmd]?.keyword ?? "" },
                                      { c, s in c.system[cmd]?.keyword = s })
            let confirm = binder.word(S("system.ask"), { $0.system[cmd]?.confirm ?? false },
                                      { c, on in c.system[cmd]?.confirm = on })
            let enabled = binder.toggle({ $0.system[cmd]?.enabled ?? false }, { c, on in c.system[cmd]?.enabled = on })
            let current = ConfigStore.shared.config.system[cmd]?.keyword ?? ""
            let title = L10n.t("system." + cmd.rawValue)
            enabled.setAccessibilityLabel(S("ax.enabled", ["name": title]))
            keyword.setAccessibilityLabel(S("ax.keyword", ["name": title]))
            confirm.setAccessibilityLabel(S("ax.ask", ["name": title]))
            FormRow.help(S("system.row.hint"), [enabled, keyword])
            confirm.setAccessibilityHelp(S("system.confirm.hint"))
            let line = NSStackView(views: [enabled, SettingsStyle.imageView(SettingsStyle.badge(Self.symbol(cmd), Self.color(cmd), size: 22), size: 22),
                                           SettingsStyle.label(title), keyword, confirm])
            line.spacing = 10
            line.alignment = .centerY
            line.setCustomSpacing(14, after: line.views[2])
            line.views[2].setContentHuggingPriority(.init(1), for: .horizontal)
            line.edgeInsets = NSEdgeInsets(top: 0, left: SettingsStyle.inset - GControl.pad, bottom: 0, right: SettingsStyle.inset)
            line.heightAnchor.constraint(equalToConstant: SettingsStyle.rowHeight).isActive = true
            let text = [title, cmd.rawValue, current, S("system.ask")].joined(separator: " ")
            let r = block(line, hint: S("system.row.hint")) { settingsMatches(text, $0) }
            r.highlightsOnHover = true
        }
        let s = ConfigStore.shared.config.system
        func kw(_ c: SystemCommand) -> String { s[c]?.keyword ?? c.rawValue }
        examples([
            (kw(.lock), L10n.t("system.lock")),
            (kw(.quit) + " Safari", S("system.ex.quit")),
            (kw(.emptyTrash), S("system.ex.confirm")),
        ])
    }

    static func symbol(_ c: SystemCommand) -> String {
        switch c {
        case .screensaver: "sparkles.tv"
        case .showTrash: "trash"
        case .emptyTrash: "trash.slash"
        case .logout: "rectangle.portrait.and.arrow.right"
        case .sleep: "moon.fill"
        case .sleepDisplays: "display"
        case .lock: "lock.fill"
        case .restart: "arrow.clockwise"
        case .shutdown: "power"
        case .hide: "eye.slash"
        case .quit: "xmark"
        case .forceQuit: "xmark.octagon"
        case .quitAll: "xmark.rectangle.portrait"
        case .volumeUp: "speaker.wave.3.fill"
        case .volumeDown: "speaker.wave.1.fill"
        case .mute: "speaker.slash.fill"
        case .eject: "eject.fill"
        case .ejectAll: "eject.circle.fill"
        }
    }

    static func color(_ c: SystemCommand) -> NSColor {
        switch c {
        case .screensaver, .sleep, .sleepDisplays: .systemIndigo
        case .showTrash, .emptyTrash: .systemGray
        case .logout, .restart, .shutdown, .lock: .systemRed
        case .hide, .quit, .forceQuit, .quitAll: .systemOrange
        case .volumeUp, .volumeDown, .mute: .systemPink
        case .eject, .ejectAll: .systemBlue
        }
    }
}
