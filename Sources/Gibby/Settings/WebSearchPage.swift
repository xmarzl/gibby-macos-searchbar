import AppKit
import GibbyCore

/// Websuche: oben die Standardsuchmaschine (mit Logos), darunter Anzahl und „Bearbeiten“: die Tabelle
/// an | Logo | Keyword | Titel | URL öffnet in eigener Ansicht (ListSheet). Logos laden asynchron.
/// Mit `bookmarks: true` der Reiter Lesezeichen: nur Einträge ohne `{query}`, ohne Standardsuche.
final class WebSearchPage: FormPage, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate {
    private enum Column: String, CaseIterable {
        case enabled, logo, keyword, title, url

        var header: String {
            switch self {
            case .logo: ""
            case .keyword: S("web.col.keyword")
            case .title: S("web.col.title")
            case .url: S("web.col.url")
            case .enabled: S("web.col.enabled")
            }
        }

        var width: CGFloat {
            switch self {
            case .logo: 20
            case .keyword: 90
            case .title: 140
            case .url: 220
            case .enabled: 44
            }
        }
    }

    private var table = NSTableView()
    /// Filter der Ansicht (Feld im ListSheet).
    private var localQuery = ""
    private var defaultPopup: GPopup?
    private let bookmarks: Bool

    init(bookmarks: Bool = false) {
        self.bookmarks = bookmarks
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }
    private var rows: [WebSearch] = []

    override var signature: String { bookmarks ? "" : ConfigStore.shared.config.effectiveDefaultSearch?.id ?? "" }

    override func build() {
        let c = ConfigStore.shared.config
        if !bookmarks {
            section()
            let popup = binder.popup(Self.defaultItems(c), width: 240, { $0.effectiveDefaultSearch?.id ?? "" },
                                     { $0.defaultSearch = $1 })
            popup.onOpen = { [weak self] in self?.popupWillOpen() }
            defaultPopup = popup
            loadImage(popup.selectedID)
            row(S("web.default"), popup, icon: SettingsStyle.badge("globe", .systemGreen, size: 22),
                hint: S("web.default.hint"), terms: "Fallback Standard default")
        }

        let title = bookmarks ? L10n.t("page.bookmarks") : S("web.searches")
        section(title)
        let bookmarks = self.bookmarks
        let edit = countAndButton(binder, count: {
            S("list.count", ["n": String(ConfigStore.shared.config.webSearches.filter { $0.isBookmark == bookmarks }.count)])
        }, button: S("edit"), symbol: "list.bullet") { [weak self] in self?.showList(title) }
        let r = FormRow(label: title, control: edit,
                        icon: SettingsStyle.badge(bookmarks ? "bookmark.fill" : "globe", bookmarks ? .systemYellow : .systemGreen, size: 22))
        // Globale Suche findet die Zeile auch über Keyword, Titel oder URL eines Eintrags.
        add(r) { [weak self] q in
            settingsMatches(title + " Keyword URL", q)
                || ConfigStore.shared.config.webSearches.contains { $0.isBookmark == bookmarks && self?.matches($0, q) == true }
        }

        if bookmarks {
            let marks = c.webSearches.filter { $0.isBookmark && $0.enabled && !$0.keyword.isEmpty }.prefix(3)
            if !marks.isEmpty { examples(marks.map { ($0.keyword, $0.title) }) }
            return
        }
        let ddg = c.effectiveDefaultSearch
        let wiki = c.webSearches.first { $0.id == "wiki" }
        var pairs: [(input: String, result: String)] = []
        if let wiki { pairs.append((wiki.keyword + " Leipzig", S("web.ex.wiki"))) }
        if let ddg { pairs.append((ddg.keyword + " " + S("web.ex.query"), S("web.ex.search", ["title": ddg.title]))) }
        pairs.append(("example.org", S("web.ex.url")))
        pairs.append((S("web.ex.unknown"), S("web.ex.fallback", ["title": ddg?.title ?? "–"])))
        examples(pairs)
    }

    /// Einträge der Standardsuchmaschine: nur aktive Suchen mit `{query}` (wie `effectiveDefaultSearch`). Logos erst beim Öffnen des Menüs.
    private static func defaultItems(_ c: GibbyConfig) -> [(id: String, title: String, image: NSImage?)] {
        c.webSearches.filter { $0.enabled && $0.takesQuery && !$0.title.isEmpty }.map { (id: $0.id, title: $0.title, image: nil) }
    }

    private func logo(_ search: WebSearch?) -> NSImage? {
        guard let host = search?.host else { return nil }
        return SettingsStyle.favicons.cachedImage(host: host)
    }

    private func loadImage(_ id: String) {
        guard let popup = defaultPopup, let item = popup.items.first(where: { $0.id == id }), item.image == nil else { return }
        let search = ConfigStore.shared.config.webSearches.first { $0.id == id }
        popup.setImage(logo(search) ?? SettingsStyle.symbol("globe", size: 12), for: id)
        if let host = search?.host, logo(search) == nil {
            SettingsStyle.favicons.load(host: host) { [weak popup] in
                popup?.setImage(SettingsStyle.favicons.cachedImage(host: host), for: id)
            }
        }
    }

    /// Logos erst beim Öffnen des Dropdowns nachladen.
    private func popupWillOpen() {
        syncPopup()
        for item in defaultPopup?.items ?? [] { loadImage(item.id) }
    }

    /// Einträge an die aktuelle Liste anpassen (Tabelle oder Datei geändert) und die wirksame
    /// Standardsuche auswählen, auch wenn `defaultSearch` fehlt oder ungültig ist.
    private func syncPopup() {
        guard let popup = defaultPopup else { return }
        let c = ConfigStore.shared.config
        let items = Self.defaultItems(c)
        if items.map(\.id) != popup.items.map(\.id) || items.map(\.title) != popup.items.map(\.title) {
            popup.items = items.map { GPopup.Item(id: $0.id, title: $0.title, image: nil) }
        }
        if let id = c.effectiveDefaultSearch?.id { popup.selectedID = id }
        loadImage(popup.selectedID)
    }

    // MARK: Daten

    private func matches(_ w: WebSearch, _ q: String) -> Bool {
        q.isEmpty || settingsMatches("\(w.keyword) \(w.title) \(w.url)", q)
    }

    private func reload() {
        rows = ConfigStore.shared.config.webSearches.filter { $0.isBookmark == bookmarks && matches($0, localQuery) }
        table.reloadData()
    }

    /// Tabelle in eigener Ansicht (wächst mit der Liste), mit Filterfeld.
    private func showList(_ title: String) {
        localQuery = ""
        table = SettingsList.table(Column.allCases.map {
            (id: $0.rawValue, title: $0.header, width: $0.width, flexible: $0 == .url || $0 == .title)
        })
        table.dataSource = self
        table.delegate = self
        let bar = SettingsList.bar(target: self, add: #selector(plus), remove: #selector(minus))
        reload()
        presentAsSheet(ListSheet(title: title, size: NSSize(width: 760, height: 480), body: SettingsList.box(table, height: 370, bar: bar),
                                 filter: { [weak self] q in self?.localQuery = q; self?.reload() },
                                 onClose: { [weak self] in self?.binder.refresh() }))
    }

    /// Eingabe in einer Zelle der Ansicht (eigenes Fenster) läuft.
    private var isEditing: Bool {
        guard let responder = table.window?.firstResponder as? NSView else { return false }
        return responder.isDescendant(of: table)
    }

    private func update(_ id: String, _ change: @escaping (inout WebSearch) -> Void) {
        if let i = rows.firstIndex(where: { $0.id == id }) { change(&rows[i]) }
        ConfigStore.shared.update { c in
            if let i = c.webSearches.firstIndex(where: { $0.id == id }) { change(&c.webSearches[i]) }
        }
    }

    override func refresh() {
        guard isViewLoaded else { return }
        syncPopup()
        super.refresh()
        if !isEditing { reload() }
    }

    // MARK: Aktionen

    @objc private func plus() {
        // Websuche braucht {query}, sonst wäre der neue Eintrag ein Lesezeichen.
        let item = WebSearch(id: UUID().uuidString, keyword: "", title: "", url: bookmarks ? "https://" : "https://{query}",
                             enabled: true)
        ConfigStore.shared.update { $0.webSearches.append(item) }
        reload()
        guard let row = rows.firstIndex(where: { $0.id == item.id }) else { return }
        table.scrollRowToVisible(row)
        table.selectRowIndexes([row], byExtendingSelection: false)
        if let col = table.tableColumns.firstIndex(where: { $0.identifier.rawValue == Column.keyword.rawValue }) {
            table.editColumn(col, row: row, with: nil, select: true)
        }
    }

    @objc private func minus() {
        let ids = Set(table.selectedRowIndexes.compactMap { rows.indices.contains($0) ? rows[$0].id : nil })
        guard !ids.isEmpty else { return }
        table.window?.makeFirstResponder(table)
        ConfigStore.shared.update { c in
            c.webSearches.removeAll { ids.contains($0.id) }
            if ids.contains(c.defaultSearch), let next = c.effectiveDefaultSearch { c.defaultSearch = next.id }
        }
        reload()
    }

    @objc private func toggled(_ sender: GSwitch) {
        let row = table.row(for: sender)
        guard rows.indices.contains(row) else { return }
        let on = sender.isOn
        update(rows[row].id) { $0.enabled = on }
    }

    // MARK: Tabelle

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { HoverRowView() }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let id = tableColumn?.identifier.rawValue, let column = Column(rawValue: id) else { return nil }
        let w = rows[row]
        switch column {
        case .logo:
            let cell = SettingsList.logoCell(tableView)
            cell.imageView?.image = logo(w) ?? SettingsStyle.symbol("globe", size: 13)
            if logo(w) == nil, let host = w.host {
                let wid = w.id
                SettingsStyle.favicons.load(host: host) { [weak self] in
                    guard let self, let r = self.rows.firstIndex(where: { $0.id == wid }) else { return }
                    self.table.reloadData(forRowIndexes: [r], columnIndexes: [self.table.column(withIdentifier: .init(Column.logo.rawValue))])
                }
            }
            return cell
        case .enabled:
            let cell = SettingsList.checkCell(tableView, id: id, target: self, action: #selector(toggled(_:)))
            cell.box.isOn = w.enabled
            cell.box.setAccessibilityLabel(S("ax.enabled", ["name": w.title.isEmpty ? w.keyword : w.title]))
            return cell
        case .keyword, .title, .url:
            let cell = SettingsList.textCell(tableView, id: id, delegate: self, mono: column == .keyword)
            cell.textField?.stringValue = column == .keyword ? w.keyword : column == .title ? w.title : w.url
            cell.textField?.setAccessibilityLabel(column.header + ": " + (w.title.isEmpty ? w.keyword : w.title))
            return cell
        }
    }

    /// Zellen: erst am Ende der Eingabe speichern, nicht pro Zeichen.
    func controlTextDidEndEditing(_ obj: Notification) {
        guard let field = obj.object as? NSTextField else { return }
        let row = table.row(for: field)
        guard rows.indices.contains(row), let column = field.identifier.flatMap({ Column(rawValue: $0.rawValue) })
        else { return }
        let value = field.stringValue
        let old = rows[row]
        guard value != (column == .keyword ? old.keyword : column == .title ? old.title : old.url) else { return }
        update(old.id) { w in
            switch column {
            case .keyword: w.keyword = value
            case .title: w.title = value
            case .url: w.url = value
            case .logo, .enabled: break
            }
        }
    }
}
