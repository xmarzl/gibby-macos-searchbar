import AppKit
import GibbyCore
import UniformTypeIdentifiers

@MainActor private func badge(_ symbol: String, _ color: NSColor) -> NSImage { SettingsStyle.badge(symbol, color, size: 22) }

/// Workflows (An/Aus, Liste per eigener Ansicht) und Universal Actions (An/Aus, Tastenkürzel), Beispiele.
final class WorkflowsPage: FormPage {
    private var store: WorkflowStore? { SettingsWindowController.engine?.workflows }

    override var signature: String { "" }

    override func build() {
        header(SettingsPane.workflows, S("wf.subtitle"))
        section(S("wf.title"))
        row(S("wf.enabled"), binder.toggle({ $0.isEnabled(feature: "workflows") }, { $0.setEnabled(feature: "workflows", $1) }),
            icon: badge("bolt.fill", .systemPurple), hint: S("wf.enabled.hint"), terms: "Workflows Skripte Scripts")
        let list = countAndButton(binder, count: { [weak self] in S("wf.count", ["n": String(self?.store?.items.count ?? 0)]) },
                                  button: S("edit"), symbol: "pencil") { [weak self] in self?.showEditor() }
        row(S("wf.list"), list, icon: badge("list.bullet.rectangle.fill", .systemPurple), hint: S("wf.list.hint"),
            terms: "Workflows Skript zsh AppleScript Python JavaScript Import Export")

        section(S("ua.title"))
        row(S("ua.enabled"), binder.toggle({ $0.isEnabled(feature: "actions") }, { $0.setEnabled(feature: "actions", $1) }),
            icon: badge("filemenu.and.cursorarrow", .systemPink), hint: S("ua.enabled.hint"), terms: "Universal Actions Aktionen")
        let keys = NSStackView(views: [Chip("⌘→", keycap: true), Chip("→", keycap: true)])
        keys.spacing = 6
        row(S("ua.shortcut"), keys, icon: badge("command", .systemGray), terms: "Shortcut Tastenkürzel Cmd")
        row(S("lt.enabled"), Chip("⌘L", keycap: true), icon: badge("textformat.size", .systemTeal), hint: S("lt.enabled.hint"),
            terms: "Large Type Große Schrift Cmd L", toggle: binder.toggle({ $0.isEnabled(feature: "largetype") },
                                                                          { $0.setEnabled(feature: "largetype", $1) }))

        examples([
            ("uuid", S("wf.ex.uuid")),
            ("ip", S("wf.ex.ip")),
            ("lower " + S("wf.ex.lower.q"), S("wf.ex.lower")),
            ("⌘→", S("ua.ex.open")),
            ("⌘→  " + S("ua.ex.filter.q"), S("ua.ex.filter")),
            ("←", S("ua.ex.back")),
            ("⌘L", S("ua.ex.large")),
        ])
    }

    private func showEditor() {
        guard let engine = SettingsWindowController.engine else { return }
        let editor = WorkflowsEditor(engine.workflows) { [weak engine] in engine?.keywordConflict($0, ignoring: $1) }
        presentAsSheet(ListSheet(title: S("wf.list"), size: NSSize(width: 880, height: 600), owner: editor, body: editor.view,
                                 grouped: false, filter: { editor.filter($0) }) { [weak self] in self?.binder.refresh() })
    }
}

/// Workflows bearbeiten: links Liste (an, Name, Keyword) mit „+ −“, Import und Export, rechts der Editor.
/// Textfelder und Skript speichern am Ende der Eingabe, Auswahllisten und Schalter sofort.
@MainActor
final class WorkflowsEditor: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate, NSTextViewDelegate {
    private let store: WorkflowStore
    /// Titel dessen, was ein Keyword schon belegt (Keyword, eigene ID), sonst nil.
    private let conflict: (String, String?) -> String?
    private let table = SettingsList.table([("enabled", "", 44, false), ("name", S("wf.name"), 140, true),
                                            ("keyword", S("wf.kw"), 70, false)], rowHeight: 30)
    private let active = GSwitch()
    private let name = GTextField()
    private let keyword = GTextField(mono: true)
    private let inputSource = GPopup(WorkflowInput.allCases.map { .init(id: $0.rawValue, title: S("wf.in." + $0.rawValue)) })
    private let argument = GPopup(WorkflowArgument.allCases.map { .init(id: $0.rawValue, title: S("wf.arg." + $0.rawValue)) })
    private let language = GPopup(WorkflowLanguage.allCases.map { .init(id: $0.rawValue, title: $0.title) })
    private let output = GPopup(WorkflowOutput.allCases.map { .init(id: $0.rawValue, title: S("wf.out." + $0.rawValue)) })
    private let itemOutput = GPopup(WorkflowOutput.itemTargets.map { .init(id: $0.rawValue, title: S("wf.out." + $0.rawValue)) })
    private let live = GSwitch()
    private let timeout = GTextField()
    private let script = GTextArea(mono: true)
    private let empty = SettingsStyle.label(S("wf.empty"), size: 12, color: GStyle.secondary)
    private let message = SettingsStyle.label("", size: 12, color: GStyle.secondary)
    private var listRows: [FormRow] = []
    private var argumentRow: FormRow?
    private var liveRow: FormRow?
    private var rows: [Workflow] = []
    private var query = ""
    private var currentID: String?
    private(set) var view = NSView()

    init(_ store: WorkflowStore, conflict: @escaping (String, String?) -> String?) {
        self.store = store
        self.conflict = conflict
        super.init()
        table.dataSource = self
        table.delegate = self
        table.allowsMultipleSelection = false
        let importButton = GButton(S("wf.import"), symbol: "square.and.arrow.down", style: .plain) { [weak self] in self?.importPackage() }
        let exportButton = GButton(S("wf.export"), symbol: "square.and.arrow.up", style: .plain) { [weak self] in self?.exportPackage() }
        let trailing = NSStackView(views: [importButton, exportButton])
        trailing.spacing = 2
        let listGroup = FormGroup()
        let box = SettingsList.box(table, height: 480, bar: SettingsList.bar(target: self, add: #selector(plus), remove: #selector(minus),
                                                                             trailing: trailing, confirm: true))
        message.lineBreakMode = .byTruncatingTail
        for v in [box, empty, message] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            listGroup.addSubview(v)
        }

        for f in [name, keyword, timeout] { f.delegate = self }
        timeout.alignment = .right
        script.delegate = self
        script.setAccessibilityLabel(S("wf.script"))
        active.onAction = { [weak self] in self?.commit() }
        live.onAction = { [weak self] in self?.commit() }
        for p in [inputSource, argument, language, output, itemOutput] { p.onSelect = { [weak self] _ in self?.commit() } }
        // Gleiche linke und rechte Kante für Felder und Auswahllisten (deren Fläche ist um `GControl.pad` eingerückt)
        name.widthAnchor.constraint(equalToConstant: Self.fieldWidth).isActive = true
        keyword.widthAnchor.constraint(equalToConstant: Self.fieldWidth).isActive = true
        timeout.widthAnchor.constraint(equalToConstant: 80).isActive = true

        let form = NSStackView()
        form.orientation = .vertical
        form.alignment = .leading
        form.spacing = 0
        let entries: [FormRow] = [
            FormRow(label: S("wf.active"), control: nil, hint: S("wf.active.hint"), toggle: active),
            FormRow(label: S("wf.name"), control: name, hint: S("name.hint")),
            FormRow(label: S("wf.kw"), control: keyword, hint: S("wf.kw.hint")),
            FormRow(label: S("wf.input"), control: Self.aligned(inputSource), hint: S("wf.input.hint")),
            FormRow(label: S("wf.argument"), control: Self.aligned(argument), hint: S("wf.argument.hint")),
            FormRow(label: S("wf.language"), control: Self.aligned(language), hint: S("wf.language.hint")),
            FormRow(label: S("wf.output"), control: Self.aligned(output), hint: S("wf.output.hint")),
            FormRow(label: S("wf.itemOutput"), control: Self.aligned(itemOutput), hint: S("wf.itemOutput.hint")),
            FormRow(label: S("wf.live"), control: nil, hint: S("wf.live.hint"), toggle: live),
            FormRow(label: S("wf.timeout"), control: timeout, hint: S("wf.timeout.hint")),
        ]
        argumentRow = entries[4]
        listRows = [entries[7], entries[8]]
        liveRow = entries[8]
        for r in entries {
            r.highlightsOnHover = false
            if !r.hasToggle { r.alignWithToggles(true) }
            r.heightAnchor.constraint(equalToConstant: SettingsStyle.rowHeight).isActive = true
            form.addArrangedSubview(r)
            r.widthAnchor.constraint(equalTo: form.widthAnchor).isActive = true
        }
        let scriptLabel = SettingsStyle.label(S("wf.script"))
        let fields = FormGroup()
        for v in [form, scriptLabel, script] as [NSView] {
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
            listGroup.widthAnchor.constraint(equalToConstant: 290),
            listGroup.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            box.topAnchor.constraint(equalTo: listGroup.topAnchor),
            box.leadingAnchor.constraint(equalTo: listGroup.leadingAnchor),
            box.trailingAnchor.constraint(equalTo: listGroup.trailingAnchor),
            empty.centerXAnchor.constraint(equalTo: box.centerXAnchor),
            empty.centerYAnchor.constraint(equalTo: box.centerYAnchor, constant: -10),
            message.topAnchor.constraint(equalTo: box.bottomAnchor, constant: 2),
            message.leadingAnchor.constraint(equalTo: listGroup.leadingAnchor, constant: SettingsStyle.inset),
            message.trailingAnchor.constraint(equalTo: listGroup.trailingAnchor, constant: -SettingsStyle.inset),
            fields.topAnchor.constraint(equalTo: view.topAnchor),
            fields.leadingAnchor.constraint(equalTo: listGroup.trailingAnchor, constant: 14),
            fields.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            fields.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            form.topAnchor.constraint(equalTo: fields.topAnchor, constant: 4),
            form.leadingAnchor.constraint(equalTo: fields.leadingAnchor),
            form.trailingAnchor.constraint(equalTo: fields.trailingAnchor),
            scriptLabel.topAnchor.constraint(equalTo: form.bottomAnchor, constant: 8),
            scriptLabel.leadingAnchor.constraint(equalTo: fields.leadingAnchor, constant: SettingsStyle.inset),
            script.topAnchor.constraint(equalTo: scriptLabel.bottomAnchor, constant: 6),
            script.leadingAnchor.constraint(equalTo: fields.leadingAnchor, constant: SettingsStyle.inset),
            script.trailingAnchor.constraint(equalTo: fields.trailingAnchor, constant: -SettingsStyle.inset),
            script.bottomAnchor.constraint(equalTo: fields.bottomAnchor, constant: -SettingsStyle.inset),
            script.heightAnchor.constraint(greaterThanOrEqualToConstant: 110),
        ])
        reload()
        if !rows.isEmpty { table.selectRowIndexes([0], byExtendingSelection: false) }
        load()
    }

    static let fieldWidth: CGFloat = 260

    /// Auswahlliste so breit und bündig wie die Textfelder.
    private static func aligned(_ popup: GPopup) -> NSView {
        let box = NSView()
        box.translatesAutoresizingMaskIntoConstraints = false
        popup.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(popup)
        NSLayoutConstraint.activate([
            box.widthAnchor.constraint(equalToConstant: fieldWidth),
            popup.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: -GControl.pad),
            popup.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: GControl.pad),
            popup.topAnchor.constraint(equalTo: box.topAnchor),
            popup.bottomAnchor.constraint(equalTo: box.bottomAnchor),
        ])
        return box
    }

    func filter(_ q: String) {
        commit()
        query = q.trimmingCharacters(in: .whitespaces)
        reload()
        if table.selectedRow < 0, !rows.isEmpty { table.selectRowIndexes([0], byExtendingSelection: false) }
        load()
    }

    /// Liste neu lesen, Auswahl bleibt auf ihrem Workflow.
    private func reload() {
        rows = store.items.filter {
            query.isEmpty || settingsMatches([$0.name, $0.keyword, $0.language.title, $0.script].joined(separator: " "), query)
        }
        empty.isHidden = !rows.isEmpty
        table.reloadData()
        let i = currentID.flatMap { id in rows.firstIndex { $0.id == id } }
        table.selectRowIndexes(i.map { IndexSet(integer: $0) } ?? [], byExtendingSelection: false)
    }

    private var selectedWorkflow: Workflow? {
        let row = table.selectedRow
        return rows.indices.contains(row) ? rows[row] : nil
    }

    /// Felder aus der Auswahl füllen; ohne Auswahl leer und gesperrt.
    private func load() {
        let w = selectedWorkflow
        currentID = w?.id
        active.isOn = w?.enabled ?? false
        name.stringValue = w?.name ?? ""
        keyword.stringValue = w?.keyword ?? ""
        inputSource.selectedID = (w?.input ?? .query).rawValue
        argument.selectedID = (w?.argument ?? .none).rawValue
        language.selectedID = (w?.language ?? .zsh).rawValue
        output.selectedID = (w?.output ?? .notification).rawValue
        itemOutput.selectedID = (w?.itemOutput ?? .clipboard).rawValue
        live.isOn = w?.liveFilter ?? false
        timeout.stringValue = String(w?.timeout ?? 10)
        script.string = w?.script ?? ""
        let on = w != nil
        for c in [active, inputSource, argument, language, output, itemOutput, live] as [GControl] { c.isEnabled = on }
        for f in [name, keyword, timeout] { f.isEnabled = on; f.alphaValue = on ? 1 : 0.45 }
        script.isEditable = on
        name.placeholder = on ? "" : S("wf.none")
        showRows(w)
    }

    /// „Gewählter Eintrag“ nur bei Ausgabe „Ergebnisliste“, Live-Filter auch bei „Abschnitte (JSON)“;
    /// Argument und Live-Filter nur bei Eingabe in gibby.
    private func showRows(_ w: Workflow?) {
        let list = w?.output == .list, query = (w?.input ?? .query) == .query
        for r in listRows { r.isHidden = !list }
        liveRow?.isHidden = !(w?.output.showsRows ?? false)
        if !query { liveRow?.isHidden = true }
        argumentRow?.isHidden = !query
    }

    /// Geänderte Felder des aktuellen Workflows speichern.
    private func commit() {
        guard let id = currentID, let old = store.item(id: id) else { return }
        var new = old
        new.enabled = active.isOn
        new.name = name.stringValue.trimmingCharacters(in: .whitespaces)
        new.keyword = Workflow.cleanKeyword(keyword.stringValue)
        new.input = WorkflowInput(rawValue: inputSource.selectedID) ?? old.input
        new.argument = WorkflowArgument(rawValue: argument.selectedID) ?? old.argument
        new.language = WorkflowLanguage(rawValue: language.selectedID) ?? old.language
        new.output = WorkflowOutput(rawValue: output.selectedID) ?? old.output
        new.itemOutput = WorkflowOutput(rawValue: itemOutput.selectedID) ?? old.itemOutput
        new.liveFilter = live.isOn && new.input == .query
        if let t = Int(timeout.stringValue.trimmingCharacters(in: .whitespaces)) {
            new.timeout = min(Workflow.timeoutRange.upperBound, max(Workflow.timeoutRange.lowerBound, t))
        }
        new.script = script.string
        // Aktives Keyword darf nichts anderes überdecken: Keyword bzw. Einschalten nicht übernehmen
        if new.enabled, new.keyword != old.keyword || !old.enabled, let taken = conflict(new.keyword, id) {
            say(S("wf.kw.conflict", ["keyword": new.keyword, "title": taken]))
            if new.keyword != old.keyword { new.keyword = old.keyword } else { new.enabled = false }
            active.isOn = new.enabled
            keyword.stringValue = new.keyword
        }
        // Ungültige oder begrenzte Werte sichtbar korrigieren
        if keyword.currentEditor() == nil { keyword.stringValue = new.keyword }
        if timeout.currentEditor() == nil { timeout.stringValue = String(new.timeout) }
        showRows(new)
        guard new != old else { return }
        store.save(new)
        if let i = rows.firstIndex(where: { $0.id == id }) {
            rows[i] = new
            table.reloadData(forRowIndexes: [i], columnIndexes: IndexSet(integersIn: 0..<table.numberOfColumns))
        }
    }

    private func select(_ id: String) {
        currentID = id
        query = ""
        reload()
        load()
        if let row = rows.firstIndex(where: { $0.id == id }) { table.scrollRowToVisible(row) }
    }

    @objc private func plus() {
        commit()
        let w = Workflow(name: S("wf.new"), keyword: "")
        store.save(w)
        select(w.id)
        name.window?.makeFirstResponder(name)
        name.currentEditor()?.selectAll(nil)
    }

    @objc private func minus() {
        guard let id = currentID else { return }
        view.window?.makeFirstResponder(table)
        store.remove(id: id)
        let row = rows.firstIndex { $0.id == id } ?? 0
        currentID = nil
        reload()
        if !rows.isEmpty { table.selectRowIndexes([min(row, rows.count - 1)], byExtendingSelection: false) }
        load()
    }

    @objc private func toggled(_ sender: GSwitch) {
        let row = table.row(for: sender)
        guard rows.indices.contains(row), var w = store.item(id: rows[row].id) else { return }
        commit()
        w = store.item(id: w.id) ?? w
        if sender.isOn, let taken = conflict(w.keyword, w.id) {
            say(S("wf.kw.conflict", ["keyword": w.keyword, "title": taken]))
            sender.isOn = false
            return
        }
        w.enabled = sender.isOn
        store.save(w)
        rows[row] = w
        if w.id == currentID { active.isOn = w.enabled }
    }

    // MARK: Import und Export

    private static var packageType: UTType { UTType(filenameExtension: WorkflowPackage.fileExtension) ?? .zip }

    /// Kurzer Hinweis unter der Liste (Fehler oder erledigt), verschwindet nach ein paar Sekunden.
    private func say(_ text: String) {
        message.stringValue = text
        let shown = text
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
            if self?.message.stringValue == shown { self?.message.stringValue = "" }
        }
    }

    private func importPackage() {
        commit()
        guard let window = view.window else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [Self.packageType]
        panel.beginSheetModal(for: window) { [weak self] response in
            MainActor.assumeIsolated {
                guard response == .OK, let url = panel.url else { return }
                self?.preview(url)
            }
        }
    }

    /// Paket prüfen und Inhalt in eigener Ansicht zeigen; gespeichert und aktiviert wird erst per „Importieren“.
    private func preview(_ url: URL) {
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        guard size <= WorkflowPackage.maxSize else { say(S("wf.import.tooLarge")); return }
        var w: Workflow
        do {
            w = try WorkflowPackage.read(try Data(contentsOf: url))
        } catch WorkflowPackage.Failure.tooLarge {
            say(S("wf.import.tooLarge")); return
        } catch {
            say(S("wf.import.invalid")); return
        }
        // Importiert bleibt aus; ein belegtes Keyword wird nicht übernommen
        w.enabled = false
        let taken = conflict(w.keyword, nil)
        let sheet = WorkflowImportSheet(w, conflict: taken) { [weak self] accepted in
            guard let self else { return }
            var w = accepted
            if taken != nil { w.keyword = "" }
            self.store.save(w)
            self.select(w.id)
            self.say(S("wf.import.done", ["name": w.name]))
        }
        view.window?.contentViewController?.presentAsSheet(sheet)
    }

    private func exportPackage() {
        commit()
        guard let id = currentID, let w = store.item(id: id), let window = view.window else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [Self.packageType]
        panel.nameFieldStringValue = (w.name.isEmpty ? "workflow" : w.name) + "." + WorkflowPackage.fileExtension
        panel.beginSheetModal(for: window) { [weak self] response in
            MainActor.assumeIsolated {
                guard response == .OK, let url = panel.url else { return }
                let ok = (try? WorkflowPackage.export(w).write(to: url, options: .atomic)) != nil
                self?.say(ok ? S("wf.export.done", ["name": w.name]) : S("wf.export.failed"))
            }
        }
    }

    // MARK: Tabelle und Felder

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { HoverRowView() }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let id = tableColumn?.identifier.rawValue else { return nil }
        let w = rows[row]
        if id == "enabled" {
            let cell = SettingsList.checkCell(tableView, id: id, target: self, action: #selector(toggled(_:)))
            cell.box.isOn = w.enabled
            cell.box.setAccessibilityLabel(w.name)
            return cell
        }
        let ident = NSUserInterfaceItemIdentifier(id)
        let cell = tableView.makeView(withIdentifier: ident, owner: nil) as? NSTableCellView ?? {
            let c = NSTableCellView()
            c.identifier = ident
            let l = SettingsStyle.label("", size: 12.5, color: id == "keyword" ? GStyle.secondary : GStyle.text)
            if id == "keyword" { l.font = .monospacedSystemFont(ofSize: 11.5, weight: .regular) }
            l.lineBreakMode = .byTruncatingTail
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
        // Keyword schon belegt (eingebaut, z. B. Musik oder Kontakte, oder anderer Workflow): „belegt“ vor dem Namen,
        // vorn, damit es bei schmaler Spalte nicht abgeschnitten wird
        let taken = w.enabled && conflict(w.keyword, w.id) != nil
        cell.textField?.stringValue = id == "keyword" ? w.keyword : taken ? S("wf.kw.taken") + " · " + w.name : w.name
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        commit()
        load()
    }

    func controlTextDidEndEditing(_ obj: Notification) { commit() }

    func textDidEndEditing(_ notification: Notification) { commit() }
}

/// Inhalt eines Pakets vor dem Import: Daten, Sprache und Skript (nur lesen). „Importieren“ übernimmt, sonst nichts.
@MainActor
final class WorkflowImportSheet: NSViewController {
    private let workflow: Workflow
    private let conflict: String?
    private let onImport: (Workflow) -> Void

    /// `conflict`: Titel dessen, was das Keyword schon belegt (wird dann nicht übernommen).
    init(_ workflow: Workflow, conflict: String? = nil, onImport: @escaping (Workflow) -> Void) {
        self.workflow = workflow
        self.conflict = conflict
        self.onImport = onImport
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let w = workflow
        let root = GBackground { GStyle.background }
        let title = SettingsStyle.label(S("wf.import.title"), size: 15, weight: .semibold)
        let group = FormGroup()
        var pairs: [(String, String, Bool)] = [
            (S("wf.name"), w.name, false), (S("wf.kw"), w.keyword, true), (S("wf.input"), S("wf.in." + w.input.rawValue), false),
            (S("wf.argument"), S("wf.arg." + w.argument.rawValue), false),
            (S("wf.language"), w.language.title, false), (S("wf.output"), S("wf.out." + w.output.rawValue), false),
        ]
        if w.output == .list {
            pairs += [(S("wf.itemOutput"), S("wf.out." + w.itemOutput.rawValue), false),
                      (S("wf.live"), S(w.liveFilter ? "wf.on" : "wf.off"), false)]
        }
        pairs.append((S("wf.timeout"), "\(w.timeout)", false))
        for (label, value, mono) in pairs {
            let v = SettingsStyle.label(value, color: GStyle.secondary)
            if mono { v.font = .monospacedSystemFont(ofSize: 12, weight: .regular) }
            v.lineBreakMode = .byTruncatingTail
            var control: NSView = v
            if mono, let conflict {
                let hint = SettingsStyle.label(S("wf.kw.conflict.import", ["title": conflict]), size: 12, color: .systemOrange)
                hint.lineBreakMode = .byTruncatingTail
                v.textColor = .systemOrange
                let line = NSStackView(views: [v, hint])
                line.spacing = 8
                control = line
            }
            let r = FormRow(label: label, control: control)
            r.highlightsOnHover = false
            r.heightAnchor.constraint(equalToConstant: SettingsStyle.rowHeight).isActive = true
            group.add(r)
        }
        let scriptLabel = SettingsStyle.label(S("wf.script"))
        let script = GTextArea(mono: true)
        script.string = w.script
        script.isEditable = false
        script.alphaValue = 1
        script.setAccessibilityLabel(S("wf.script"))
        let cancel = GButton(S("cancel")) { [weak self] in self?.dismiss(nil) }
        let ok = GButton(S("wf.import.confirm"), symbol: "square.and.arrow.down", style: .primary) { [weak self] in
            guard let self else { return }
            self.dismiss(nil)
            self.onImport(self.workflow)
        }
        let buttons = NSStackView(views: [NSView(), cancel, ok])
        buttons.spacing = 10
        for v in [title, group, scriptLabel, script, buttons] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(v)
        }
        NSLayoutConstraint.activate([
            root.widthAnchor.constraint(equalToConstant: 620),
            root.heightAnchor.constraint(equalToConstant: 700),
            title.topAnchor.constraint(equalTo: root.topAnchor, constant: 18),
            title.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            group.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 14),
            group.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            group.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
            scriptLabel.topAnchor.constraint(equalTo: group.bottomAnchor, constant: 14),
            scriptLabel.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            script.topAnchor.constraint(equalTo: scriptLabel.bottomAnchor, constant: 6),
            script.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            script.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
            script.bottomAnchor.constraint(equalTo: buttons.topAnchor, constant: -14),
            script.heightAnchor.constraint(greaterThanOrEqualToConstant: 140),
            buttons.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            buttons.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
            buttons.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -16),
        ])
        view = root
    }

    override func cancelOperation(_ sender: Any?) { dismiss(nil) }
}
