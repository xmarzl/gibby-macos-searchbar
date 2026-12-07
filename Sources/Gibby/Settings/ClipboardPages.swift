import AppKit
import GibbyCore

@MainActor private func badge(_ symbol: String, _ color: NSColor) -> NSImage { SettingsStyle.badge(symbol, color, size: 22) }

/// Anzahl + Button für eine Liste, die in einer eigenen Ansicht (Sheet) wächst.
@MainActor
func countAndButton(_ binder: SettingsBinder, count: @escaping () -> String, button: String, symbol: String,
                            action: @escaping () -> Void) -> NSView {
    let label = SettingsStyle.label("", color: GStyle.secondary)
    binder.bind { [weak label] in label?.stringValue = count() }
    let line = NSStackView(views: [label, binder.button(button, symbol: symbol, action)])
    line.spacing = 12
    return line
}

// MARK: Zwischenablage

/// Zwischenablage: An/Aus, Keyword, Hotkey, Aufbewahrung, Typen, App-Ausschlüsse, Verlauf (Ansicht, leeren).
final class ClipboardPage: FormPage {
    private var store: ClipboardStore? { SettingsWindowController.engine?.clipboard }

    override var signature: String {
        let c = ConfigStore.shared.config.clipboard
        return c.keyword + "\u{1}" + c.hotkey
    }

    override func build() {
        let c = ConfigStore.shared.config.clipboard
        section(L10n.t("page.clipboard"))
        row(S("clip.enabled"), binder.toggle(\.clipboard.enabled), icon: badge("doc.on.clipboard.fill", .systemBrown),
            hint: S("clip.enabled.hint"), terms: "Clipboard History Verlauf")
        row(S("clip.keyword"), binder.text(width: 110, mono: true, \.clipboard.keyword),
            icon: badge("character.cursor.ibeam", .systemGray), hint: S("clip.keyword.hint"), terms: "Keyword " + c.keyword)
        row(S("clip.hotkey"), HotKeyRecorder(binder, \.clipboard.hotkey), icon: badge("command", .systemGray),
            hint: S("clip.hotkey.hint"), terms: "Hotkey Shortcut", toggle: binder.toggle(\.clipboard.hotkeyEnabled))

        section(S("clip.keep"))
        row(S("clip.days"), binder.number(1...3650, { $0.clipboard.retentionDays }, { $0.clipboard.retentionDays = $1 }),
            icon: badge("calendar", .systemBrown), hint: S("clip.days.hint"), terms: "retentionDays")
        row(S("clip.max"), binder.number(1...10000, { $0.clipboard.maxEntries }, { $0.clipboard.maxEntries = $1 }),
            icon: badge("list.number", .systemBrown), hint: S("clip.max.hint"), terms: "maxEntries")

        section(S("clip.types"))
        row(S("clip.text"), binder.toggle(\.clipboard.text), icon: badge("text.alignleft", .systemBlue), hint: S("clip.text.hint"), terms: "Text")
        row(S("clip.images"), binder.toggle(\.clipboard.images), icon: badge("photo.fill", .systemPurple), hint: S("clip.images.hint"),
            terms: "Images Bilder")
        row(S("clip.files"), binder.toggle(\.clipboard.files), icon: badge("doc.fill", .systemTeal), hint: S("clip.files.hint"), terms: "Files Dateien")

        section(S("clip.privacy"))
        let apps = countAndButton(binder, count: { S("clip.apps.count", ["n": String(ConfigStore.shared.config.clipboard.excludedApps.count)]) },
                                  button: S("edit"), symbol: "list.bullet") { [weak self] in self?.showExcludedApps() }
        row(S("clip.apps"), apps, icon: badge("hand.raised.fill", .systemRed), hint: S("clip.apps.hint"),
            terms: "Exclude Ausschluss Passwörter Schlüsselbund Keychain")

        section(S("clip.history"))
        let history = countAndButton(binder, count: { [weak self] in S("clip.count", ["n": String(self?.store?.entries.count ?? 0)]) },
                                     button: S("learn.show"), symbol: "list.bullet") { [weak self] in self?.showHistory() }
        row(S("clip.entries"), history, icon: badge("clock.arrow.circlepath", .systemBrown), hint: S("clip.entries.hint"),
            terms: "History Verlauf")
        let clear = ConfirmControl(binder, button: S("clip.clear"), symbol: "trash", ask: S("clip.clear.ask"),
                                   confirm: S("clip.clear.confirm"), done: S("clip.clear.done")) { [weak self] in
            self?.store?.clear()
        }
        row(S("clip.clear"), clear, icon: badge("trash.fill", .systemRed), terms: "Clear löschen", tooltip: false)

        let hotkey = HotKeySpec.parse(c.hotkey)?.display ?? c.hotkey
        examples([
            (c.keyword, S("clip.ex.all")),
            (c.keyword + " " + S("clip.ex.filter.q"), S("clip.ex.filter")),
            (hotkey, S("clip.ex.hotkey")),
            ("↩", S("clip.ex.enter")),
            ("⌘↩", S("clip.ex.copy")),
            ("⌘⌫", S("clip.ex.delete")),
        ])

        NotificationCenter.default.removeObserver(self, name: ClipboardStore.didChange, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(historyChanged), name: ClipboardStore.didChange, object: nil)
    }

    @objc private func historyChanged() { binder.refresh() }

    private func showExcludedApps() {
        let editor = PathListEditor(.apps, empty: S("excl.apps.empty"), height: 260, get: { $0.clipboard.excludedApps },
                                    set: { $0.clipboard.excludedApps = $1 })
        presentAsSheet(ListSheet(title: S("clip.apps"), size: NSSize(width: 560, height: 380), owner: editor,
                                 body: editor.view, onClose: { [weak self] in self?.binder.refresh() }))
    }

    private func showHistory() {
        guard let store else { return }
        let table = ClipboardHistoryTable(store)
        presentAsSheet(ListSheet(title: S("clip.history"), owner: table, body: table.view, filter: { table.filter($0) }) {
            [weak self] in self?.binder.refresh()
        })
    }
}

/// Verlauf: Icon (Quell-App oder Vorschaubild), Vorschau mit App, Zeit, Löschen je Zeile. Suche wie in der Leiste.
@MainActor
final class ClipboardHistoryTable: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    private enum Column: String, CaseIterable {
        case item, time, delete
        var width: CGFloat {
            switch self {
            case .item: 420
            case .time: 110
            case .delete: 32
            }
        }
    }

    private let store: ClipboardStore
    private let table = SettingsList.table(Column.allCases.map {
        (id: $0.rawValue, title: $0 == .delete ? "" : S("clip.col." + $0.rawValue), width: $0.width, flexible: $0 == .item)
    }, rowHeight: 36)
    private let empty = SettingsStyle.label(S("clip.empty"), size: 12, color: GStyle.secondary)
    private var entries: [ClipboardEntry] = []
    private var query = ""
    private var icons: [String: NSImage] = [:]
    private(set) var view = NSView()

    init(_ store: ClipboardStore) {
        self.store = store
        super.init()
        table.dataSource = self
        table.delegate = self
        table.allowsMultipleSelection = false
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        for v in [scroll, empty] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(v)
        }
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.topAnchor, constant: 4),
            scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -4),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 4),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -4),
            empty.centerXAnchor.constraint(equalTo: scroll.centerXAnchor),
            empty.centerYAnchor.constraint(equalTo: scroll.centerYAnchor, constant: 10),
        ])
        NotificationCenter.default.addObserver(self, selector: #selector(reload), name: ClipboardStore.didChange, object: store)
        reload()
    }

    @objc func reload() { filter(query) }

    func filter(_ q: String) {
        query = q.trimmingCharacters(in: .whitespaces)
        entries = store.search(query, config: ConfigStore.shared.config.clipboard)
        empty.isHidden = !entries.isEmpty
        table.reloadData()
    }

    @objc private func delete(_ sender: GButton) {
        let row = table.row(for: sender)
        guard entries.indices.contains(row) else { return }
        let id = entries[row].id
        entries.remove(at: row)
        SettingsStyle.animate { self.table.removeRows(at: [row], withAnimation: .effectFade) }
        empty.isHidden = !entries.isEmpty
        store.remove(id: id)
    }

    private func appName(_ id: String?) -> String {
        guard let id, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { return id ?? "" }
        return AppScanner.displayName(atPath: url.path)
    }

    private func icon(_ e: ClipboardEntry) -> NSImage? {
        if e.kind == .image, let url = store.imageURL(e) {
            let id = e.id
            return Thumbnails.shared.image(url.path, points: 24) { [weak self] in
                guard let self, let row = self.entries.firstIndex(where: { $0.id == id }) else { return }
                self.table.reloadData(forRowIndexes: [row], columnIndexes: [0])
            } ?? SettingsStyle.symbol("photo", size: 14)
        }
        let key = e.app ?? ""
        if let hit = icons[key] { return hit }
        let img = e.app.flatMap(SettingsStyle.appIcon) ?? SettingsStyle.symbol("doc.on.clipboard", size: 14)
        icons[key] = img
        return img
    }

    func numberOfRows(in tableView: NSTableView) -> Int { entries.count }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { HoverRowView() }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let id = tableColumn?.identifier.rawValue, let column = Column(rawValue: id) else { return nil }
        let e = entries[row]
        switch column {
        case .item:
            let cell = SettingsList.iconCell(tableView, id: id)
            let title = e.kind == .image ? L10n.t("item.clip.image", ["size": "\(e.width)×\(e.height)"]) : e.preview
            cell.set(icon(e), title, appName(e.app))
            return cell
        case .time:
            let ident = NSUserInterfaceItemIdentifier(id)
            let cell = tableView.makeView(withIdentifier: ident, owner: nil) as? NSTableCellView ?? {
                let c = NSTableCellView()
                c.identifier = ident
                let l = SettingsStyle.label("", size: 12, color: GStyle.secondary)
                l.translatesAutoresizingMaskIntoConstraints = false
                c.addSubview(l)
                c.textField = l
                NSLayoutConstraint.activate([
                    l.leadingAnchor.constraint(equalTo: c.leadingAnchor, constant: 2),
                    l.trailingAnchor.constraint(equalTo: c.trailingAnchor, constant: -2),
                    l.centerYAnchor.constraint(equalTo: c.centerYAnchor),
                ])
                return c
            }()
            cell.textField?.stringValue = e.age()
            return cell
        case .delete:
            let ident = NSUserInterfaceItemIdentifier(id)
            if let c = tableView.makeView(withIdentifier: ident, owner: nil) { return c }
            let c = NSTableCellView()
            c.identifier = ident
            let b = GButton("", symbol: "trash", style: .plain)
            b.target = self
            b.action = #selector(delete(_:))
            b.setAccessibilityLabel(S("clip.delete"))
            c.addSubview(b)
            NSLayoutConstraint.activate([
                b.centerXAnchor.constraint(equalTo: c.centerXAnchor),
                b.centerYAnchor.constraint(equalTo: c.centerYAnchor),
            ])
            return c
        }
    }
}

// MARK: Snippets

/// Snippets: An/Aus, Keyword, Liste per eigener Ansicht (Bearbeiten), Platzhalter und Beispiele.
final class SnippetsPage: FormPage {
    override var signature: String {
        let s = ConfigStore.shared.config.snippets
        return ([s.keyword] + s.items.map(\.keyword)).joined(separator: "\u{1}")
    }

    override func build() {
        let s = ConfigStore.shared.config.snippets
        section(L10n.t("page.snippets"))
        row(S("snip.enabled"), binder.toggle(\.snippets.enabled), icon: badge("text.quote", .systemMint),
            hint: S("snip.enabled.hint"), terms: "Snippets Textbausteine")
        row(S("snip.keyword"), binder.text(width: 110, mono: true, \.snippets.keyword),
            icon: badge("character.cursor.ibeam", .systemGray), hint: S("snip.keyword.hint"), terms: "Keyword " + s.keyword)
        let list = countAndButton(binder, count: { S("snip.count", ["n": String(ConfigStore.shared.config.snippets.items.count)]) },
                                  button: S("edit"), symbol: "pencil") { [weak self] in self?.showEditor() }
        row(S("snip.list"), list, icon: badge("list.bullet.rectangle.fill", .systemMint), hint: S("snip.list.hint"),
            terms: "Snippets Liste")

        examples([
            ("{date}", S("snip.ph.date")), ("{time}", S("snip.ph.time")), ("{datetime}", S("snip.ph.datetime")),
            ("{clipboard}", S("snip.ph.clipboard")), ("{cursor}", S("snip.ph.cursor")),
        ], title: S("snip.placeholders"))

        var pairs: [(input: String, result: String)] = [
            (s.keyword, S("snip.ex.all")), (s.keyword + " " + S("snip.ex.filter.q"), S("snip.ex.filter")),
        ]
        if let k = s.items.first(where: { !$0.keyword.isEmpty }) {
            pairs.append((k.keyword, S("snip.ex.direct", ["name": k.name])))
        }
        examples(pairs)
    }

    private func showEditor() {
        let editor = SnippetsEditor()
        presentAsSheet(ListSheet(title: S("snip.list"), size: NSSize(width: 880, height: 540), owner: editor, body: editor.view,
                                 grouped: false, filter: { editor.filter($0) }) { [weak self] in self?.binder.refresh() })
    }
}

/// Snippets bearbeiten: links Liste mit „+ −“, rechts Name, Keyword, Sammlung, Platzhalter-Chips und Text (mehrzeilig).
/// Felder speichern am Ende der Eingabe, auch beim Wechsel der Auswahl und beim Schließen.
/// Chips fügen an der Cursorposition des Texts ein; ein Mausklick darauf nimmt dem Text den Fokus nicht.
@MainActor
final class SnippetsEditor: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate, NSTextViewDelegate {
    private let table = SettingsList.table([("name", S("snip.name"), 150, true), ("keyword", S("snip.kw"), 70, false)],
                                           rowHeight: 28)
    private let name = GTextField()
    private let keyword = GTextField(mono: true)
    private let collection = GTextField()
    private let text = GTextArea()
    private var chips: [InsertChip] = []
    private var placeholderRow: FormRow?
    private let empty = SettingsStyle.label(S("snip.empty"), size: 12, color: GStyle.secondary)
    private var rows: [Snippet] = []
    private var query = ""
    private var currentID: String?
    private(set) var view = NSView()

    override init() {
        super.init()
        table.dataSource = self
        table.delegate = self
        table.allowsMultipleSelection = false
        let listGroup = FormGroup()
        let box = SettingsList.box(table, height: 389, bar: SettingsList.bar(target: self, add: #selector(plus), remove: #selector(minus),
                                                                         confirm: true))
        box.translatesAutoresizingMaskIntoConstraints = false
        empty.translatesAutoresizingMaskIntoConstraints = false
        listGroup.addSubview(box)
        listGroup.addSubview(empty)

        for f in [name, keyword, collection] { f.delegate = self }
        text.delegate = self
        let fields = FormGroup()
        let form = NSStackView()
        form.orientation = .vertical
        form.alignment = .leading
        form.spacing = 0
        form.translatesAutoresizingMaskIntoConstraints = false
        for (label, field, hint) in [(S("snip.name"), name, S("name.hint")), (S("snip.kw"), keyword, S("snip.kw.hint")),
                                     (S("snip.collection"), collection, S("snip.collection.hint"))] {
            field.widthAnchor.constraint(equalToConstant: 260).isActive = true
            let r = FormRow(label: label, control: field, hint: hint)
            r.highlightsOnHover = false
            r.heightAnchor.constraint(equalToConstant: SettingsStyle.rowHeight).isActive = true
            form.addArrangedSubview(r)
            r.widthAnchor.constraint(equalTo: form.widthAnchor).isActive = true
        }
        // Platzhalter-Zeile: je Platzhalter ein Chip (Tooltip mit Beispiel), dazu „Workflow ▾“
        let examples = Snippet.expand("{date}\u{1}{time}\u{1}{datetime}").text.components(separatedBy: "\u{1}")
        for (i, token) in Snippet.placeholders.enumerated() {
            let name = String(token.dropFirst().dropLast())
            let hint = S("snip.ph." + name + ".hint", ["example": i < examples.count ? examples[i] : ""])
            chips.append(InsertChip(token, hint: hint) { [weak self] in self?.insert(token) })
        }
        let workflowChip = InsertChip(S("snip.wf"), hint: S("snip.wf.hint"), mono: false)
        workflowChip.onAction = { [weak self, weak workflowChip] in if let workflowChip { self?.showWorkflows(workflowChip) } }
        chips.append(workflowChip)
        let chipRow = NSStackView(views: chips)
        chipRow.spacing = 4
        let ph = FormRow(label: S("snip.placeholders"), control: chipRow, hint: S("snip.ph.row.hint"))
        ph.highlightsOnHover = false
        ph.heightAnchor.constraint(equalToConstant: SettingsStyle.rowHeight).isActive = true
        form.addArrangedSubview(ph)
        ph.widthAnchor.constraint(equalTo: form.widthAnchor).isActive = true
        placeholderRow = ph
        let textLabel = SettingsStyle.label(S("snip.text"))
        text.setAccessibilityLabel(S("snip.text"))
        for v in [form, textLabel, text] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            fields.addSubview(v)
        }
        for v in [listGroup, fields] {
            v.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(v)
        }
        NSLayoutConstraint.activate([
            listGroup.topAnchor.constraint(equalTo: view.topAnchor),
            listGroup.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            listGroup.widthAnchor.constraint(equalToConstant: 250),
            listGroup.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            box.topAnchor.constraint(equalTo: listGroup.topAnchor),
            box.leadingAnchor.constraint(equalTo: listGroup.leadingAnchor),
            box.trailingAnchor.constraint(equalTo: listGroup.trailingAnchor),
            empty.centerXAnchor.constraint(equalTo: box.centerXAnchor),
            empty.centerYAnchor.constraint(equalTo: box.centerYAnchor, constant: -10),
            fields.topAnchor.constraint(equalTo: view.topAnchor),
            fields.leadingAnchor.constraint(equalTo: listGroup.trailingAnchor, constant: 14),
            fields.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            fields.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            form.topAnchor.constraint(equalTo: fields.topAnchor, constant: 4),
            form.leadingAnchor.constraint(equalTo: fields.leadingAnchor),
            form.trailingAnchor.constraint(equalTo: fields.trailingAnchor),
            textLabel.topAnchor.constraint(equalTo: form.bottomAnchor, constant: 10),
            textLabel.leadingAnchor.constraint(equalTo: fields.leadingAnchor, constant: SettingsStyle.inset),
            text.topAnchor.constraint(equalTo: textLabel.bottomAnchor, constant: 6),
            text.leadingAnchor.constraint(equalTo: fields.leadingAnchor, constant: SettingsStyle.inset),
            text.trailingAnchor.constraint(equalTo: fields.trailingAnchor, constant: -SettingsStyle.inset),
            text.bottomAnchor.constraint(equalTo: fields.bottomAnchor, constant: -SettingsStyle.inset),
            text.heightAnchor.constraint(greaterThanOrEqualToConstant: 120),
        ])
        let click = NSClickGestureRecognizer(target: self, action: #selector(clicked(_:)))
        click.delaysPrimaryMouseButtonEvents = false
        view.addGestureRecognizer(click)
        reload()
        if !rows.isEmpty { table.selectRowIndexes([0], byExtendingSelection: false) }
        load()
    }

    func filter(_ q: String) {
        commit()
        query = q.trimmingCharacters(in: .whitespaces)
        reload()
        load()
    }

    /// Textansicht im `GTextArea` (Auswahl und Einfügen mit Widerrufen).
    private var textView: NSTextView? { (text.subviews.first as? NSScrollView)?.documentView as? NSTextView }

    /// `token` an Cursor bzw. Markierung einfügen (`Snippet.insert`), Text behält den Fokus, sofort speichern.
    private func insert(_ token: String) {
        guard currentID != nil, let tv = textView, tv.isEditable else { NSSound.beep(); return }
        let old = tv.string as NSString
        let r = Snippet.insert(token, into: tv.string, selection: tv.selectedRange())
        let length = (token as NSString).length
        let replaced = NSRange(location: r.selection.location - length, length: old.length + length - (r.text as NSString).length)
        if tv.window?.firstResponder !== tv { tv.window?.makeFirstResponder(tv) }
        guard tv.shouldChangeText(in: replaced, replacementString: token) else { return }
        tv.replaceCharacters(in: replaced, with: token)
        tv.didChangeText()
        tv.setSelectedRange(r.selection)
        tv.scrollRangeToVisible(r.selection)
        commit()
    }

    /// Aktivierte Workflows (ohne Ergebnisliste); was Eingabe braucht (Markierung, Pflicht-Argument), ist ausgegraut.
    private func showWorkflows(_ sender: NSView) {
        let on = ConfigStore.shared.config.isEnabled(feature: "workflows")
        let all = on ? (SettingsWindowController.engine?.workflows.items ?? []).filter {
            $0.enabled && !$0.keyword.isEmpty && !$0.output.showsRows
        } : []
        let menu = NSMenu()
        menu.autoenablesItems = false
        for w in all {
            let ready = w.snippetReady
            let item = NSMenuItem(title: w.name + " · " + w.keyword + (ready ? "" : " – " + S("snip.wf.needsInput")),
                                  action: #selector(pickWorkflow(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = w.keyword
            item.isEnabled = ready
            menu.addItem(item)
        }
        if all.isEmpty {
            let item = NSMenuItem(title: S("snip.wf.empty"), action: nil, keyEquivalent: "")
            item.isEnabled = false
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 2), in: sender)
    }

    @objc private func pickWorkflow(_ item: NSMenuItem) {
        guard let kw = item.representedObject as? String else { return }
        insert(SnippetWorkflows.token(kw))
    }

    /// Klick neben Text und Chips beendet die Texteingabe (speichert über `textDidEndEditing`).
    @objc private func clicked(_ g: NSClickGestureRecognizer) {
        guard let tv = textView, let window = view.window, window.firstResponder === tv else { return }
        let p = g.location(in: view)
        let keep = [text, placeholderRow].compactMap { $0 }.contains { $0.convert($0.bounds, to: view).contains(p) }
        if !keep { window.makeFirstResponder(nil) }
    }

    /// Liste neu lesen, Auswahl bleibt auf ihrem Snippet.
    private func reload() {
        rows = ConfigStore.shared.config.snippets.items.filter {
            query.isEmpty || settingsMatches([$0.name, $0.keyword, $0.collection, $0.text].joined(separator: " "), query)
        }
        empty.isHidden = !rows.isEmpty
        table.reloadData()
        let i = currentID.flatMap { id in rows.firstIndex { $0.id == id } }
        table.selectRowIndexes(i.map { IndexSet(integer: $0) } ?? [], byExtendingSelection: false)
    }

    /// Felder aus der Auswahl füllen; ohne Auswahl leer und gesperrt.
    private func load() {
        let row = table.selectedRow
        let s = rows.indices.contains(row) ? rows[row] : nil
        currentID = s?.id
        name.stringValue = s?.name ?? ""
        keyword.stringValue = s?.keyword ?? ""
        collection.stringValue = s?.collection ?? ""
        text.string = s?.text ?? ""
        for f in [name, keyword, collection] { f.isEnabled = s != nil; f.alphaValue = s != nil ? 1 : 0.45 }
        for c in chips { c.isEnabled = s != nil }
        text.isEditable = s != nil
        name.placeholder = s == nil ? S("snip.none") : ""
    }

    /// Geänderte Felder des aktuellen Snippets speichern.
    private func commit() {
        guard let id = currentID, let old = ConfigStore.shared.config.snippets.items.first(where: { $0.id == id }) else { return }
        var new = old
        new.name = name.stringValue.trimmingCharacters(in: .whitespaces)
        new.keyword = keyword.stringValue.trimmingCharacters(in: .whitespaces)
        new.collection = collection.stringValue.trimmingCharacters(in: .whitespaces)
        new.text = text.string
        guard new != old else { return }
        ConfigStore.shared.update { c in
            if let i = c.snippets.items.firstIndex(where: { $0.id == id }) { c.snippets.items[i] = new }
        }
        if let i = rows.firstIndex(where: { $0.id == id }) {
            rows[i] = new
            table.reloadData(forRowIndexes: [i], columnIndexes: IndexSet(integersIn: 0..<table.numberOfColumns))
        }
    }

    @objc private func plus() {
        commit()
        let s = Snippet(name: S("snip.new"), text: "")
        ConfigStore.shared.update { $0.snippets.items.append(s) }
        currentID = s.id
        query = ""
        reload()
        load()
        if let row = rows.firstIndex(where: { $0.id == s.id }) { table.scrollRowToVisible(row) }
        name.window?.makeFirstResponder(name)
        name.currentEditor()?.selectAll(nil)
    }

    @objc private func minus() {
        guard let id = currentID else { return }
        view.window?.makeFirstResponder(table)
        ConfigStore.shared.update { $0.snippets.items.removeAll { $0.id == id } }
        let row = rows.firstIndex { $0.id == id } ?? 0
        currentID = nil
        reload()
        if !rows.isEmpty { table.selectRowIndexes([min(row, rows.count - 1)], byExtendingSelection: false) }
        load()
    }

    // MARK: Tabelle und Felder

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { HoverRowView() }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let id = tableColumn?.identifier.rawValue else { return nil }
        let ident = NSUserInterfaceItemIdentifier(id)
        let cell = tableView.makeView(withIdentifier: ident, owner: nil) as? NSTableCellView ?? {
            let c = NSTableCellView()
            c.identifier = ident
            let l = SettingsStyle.label("", size: 12.5, color: id == "keyword" ? GStyle.secondary : GStyle.text)
            if id == "keyword" { l.font = .monospacedSystemFont(ofSize: 11.5, weight: .regular) }
            l.translatesAutoresizingMaskIntoConstraints = false
            c.addSubview(l)
            c.textField = l
            // Erste Spalte mit Abstand zur Auswahlfläche (sie ist 8 pt eingerückt)
            NSLayoutConstraint.activate([
                l.leadingAnchor.constraint(equalTo: c.leadingAnchor, constant: id == "name" ? 12 : 2),
                l.trailingAnchor.constraint(equalTo: c.trailingAnchor, constant: -2),
                l.centerYAnchor.constraint(equalTo: c.centerYAnchor),
            ])
            return c
        }()
        let s = rows[row]
        cell.textField?.stringValue = id == "keyword" ? s.keyword : (s.name.isEmpty ? Snippet.preview(s.text) : s.name)
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        commit()
        load()
    }

    func controlTextDidEndEditing(_ obj: Notification) { commit() }

    func textDidEndEditing(_ notification: Notification) { commit() }
}

/// Anklickbarer Chip (Platzhalter oder „Workflow ▾“). Ein Mausklick macht ihn nicht zum Ersthelfer, so bleiben Fokus,
/// Cursor und Markierung des Textfelds erhalten; per Tab ist er trotzdem erreichbar (Leertaste, Enter).
@MainActor
private final class InsertChip: GControl {
    private let text: String
    private let font: NSFont

    init(_ text: String, hint: String, mono: Bool = true, action: (() -> Void)? = nil) {
        self.text = text
        font = mono ? .monospacedSystemFont(ofSize: 11.5, weight: .medium) : .systemFont(ofSize: 12, weight: .medium)
        super.init(frame: .zero)
        onAction = action
        setAccessibilityRole(.button)
        setAccessibilityLabel(text)
        setAccessibilityHelp(hint)
        Tooltip.attach(hint, to: self)
        setContentCompressionResistancePriority(.required, for: .horizontal)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { isEnabled && NSApp.currentEvent?.type != .leftMouseDown }

    override var intrinsicContentSize: NSSize {
        NSSize(width: ceil((text as NSString).size(withAttributes: [.font: font]).width) + 10 + 2 * Self.pad, height: 22 + 2 * Self.pad)
    }

    override func draw(_ dirtyRect: NSRect) {
        let r = body
        let path = NSBezierPath(roundedRect: r, xRadius: 5, yRadius: 5)
        GStyle.alpha(GStyle.accent, 0.14 + 0.1 * hover + (isPressed ? 0.1 : 0)).setFill()
        path.fill()
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: GStyle.text]
        let size = (text as NSString).size(withAttributes: attrs)
        (text as NSString).draw(at: NSPoint(x: r.midX - size.width / 2, y: r.midY - size.height / 2), withAttributes: attrs)
        drawFocus(r, radius: 5)
    }
}
