import AppKit
import GibbyCore

private var dataDirectory: URL { EngineConfig.default.dataDirectory }

/// Öffnet eine Datei im Datenordner. Fehlt sie, wird sie vorher angelegt (`create`).
@MainActor
private func edit(_ name: String, create: () -> Void) {
    let url = dataDirectory.appendingPathComponent(name)
    if !FileManager.default.fileExists(atPath: url.path) { create() }
    NSWorkspace.shared.open(FileManager.default.fileExists(atPath: url.path) ? url : dataDirectory)
}

// MARK: Allgemein

final class GeneralPage: FormPage {
    override func build() {
        header(.general, S("general.subtitle"))
        section(S("general.start"))
        row(S("general.hotkey"), HotKeyRecorder(binder), icon: SettingsStyle.badge("command", .systemGray, size: 22),
            hint: S("general.hotkey.hint"), terms: "Hotkey Shortcut")
        row(S("general.login"), binder.toggle(\.launchAtLogin),
            icon: SettingsStyle.badge("power", .systemGreen, size: 22), hint: S("general.login.hint"), terms: "Login Autostart Anmeldeobjekte Login Items")
        row(S("general.updates"), binder.toggle(\.checkUpdates),
            icon: SettingsStyle.badge("arrow.triangle.2.circlepath", .systemBlue, size: 22),
            hint: S("general.updates.hint"), terms: "Update Version")

        section()
        let languages = L10n.available.map { (id: $0.code, title: $0.name, image: NSImage?.none) }
        row(S("general.language"), binder.popup(languages, width: 180, { $0.language }, { $0.language = $1 }),
            icon: SettingsStyle.badge("character.bubble.fill", .systemPurple, size: 22),
            hint: S("general.language.hint"), terms: "Language Deutsch English")
    }
}

// MARK: Aussehen

final class AppearancePage: FormPage {
    override func build() {
        header(.appearance, S("appearance.subtitle"))
        section(S("appearance.themes"))
        let gallery = ThemeGallery(binder)
        block(gallery, padding: 14) { q in gallery.names.contains { settingsMatches($0, q) } }
        row(S("appearance.custom"), binder.button(S("appearance.edit"), symbol: "pencil") {
            edit("theme.json") {
                try? FileManager.default.createDirectory(at: dataDirectory, withIntermediateDirectories: true)
                try? Data("{}\n".utf8).write(to: dataDirectory.appendingPathComponent("theme.json"))
            }
        }, icon: SettingsStyle.badge("doc.badge.gearshape", .systemIndigo, size: 22),
            hint: S("appearance.custom.hint"), terms: "theme.json custom")
    }
}

/// Galerie der Theme-Vorlagen als Mini-Vorschau der Suchleiste. Klick wählt, Auswahl mit Rahmen.
@MainActor
final class ThemeGallery: NSStackView {
    private static let columns = 3
    private(set) var names: [String] = []

    init(_ binder: SettingsBinder) {
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 14
        let custom = Theme.load(from: dataDirectory.appendingPathComponent("theme.json"))
        let items = Theme.presets + [(id: "custom", name: S("appearance.customName"), theme: custom)]
        names = items.map(\.name)
        let cards = items.map { item in
            let card = ThemeCard(item.theme, name: item.name)
            let id = item.id
            card.onClick = { ConfigStore.shared.update { $0.theme = id } }
            binder.bind { [weak card] in card?.selected = ConfigStore.shared.config.theme == id }
            return card
        }
        for start in stride(from: 0, to: cards.count, by: Self.columns) {
            var chunk: [NSView] = Array(cards[start..<min(start + Self.columns, cards.count)])
            while chunk.count < Self.columns { chunk.append(NSView()) }
            let row = NSStackView(views: chunk)
            row.distribution = .fillEqually
            row.spacing = 14
            addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
        }
    }

    required init?(coder: NSCoder) { fatalError() }
}

@MainActor
private final class ThemeCard: HoverView {
    var selected = false {
        didSet {
            guard oldValue != selected else { return }
            SettingsStyle.animate(0.18) { self.check.animator().alphaValue = self.selected ? 1 : 0 }
            needsDisplay = true
            setAccessibilityValue(selected ? "1" : "0")
        }
    }
    private static let previewHeight: CGFloat = 112
    private let check = SettingsStyle.imageView(SettingsStyle.symbol("checkmark.circle.fill", size: 13, weight: .semibold), size: 16)

    init(_ theme: Theme, name: String) {
        super.init(frame: .zero)
        highlightInset = NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0)
        translatesAutoresizingMaskIntoConstraints = false
        let preview = ThemePreview(theme)
        let label = SettingsStyle.label(name, size: 12)
        label.alignment = .center
        check.contentTintColor = GStyle.accent
        check.alphaValue = 0
        for v in [preview, label, check] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        NSLayoutConstraint.activate([
            preview.topAnchor.constraint(equalTo: topAnchor, constant: 3),
            preview.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 3),
            preview.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -3),
            preview.heightAnchor.constraint(equalToConstant: Self.previewHeight),
            label.topAnchor.constraint(equalTo: preview.bottomAnchor, constant: 8),
            label.centerXAnchor.constraint(equalTo: centerXAnchor),
            label.leadingAnchor.constraint(greaterThanOrEqualTo: check.trailingAnchor, constant: 4),
            label.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2),
            check.trailingAnchor.constraint(equalTo: label.leadingAnchor, constant: -4),
            check.centerYAnchor.constraint(equalTo: label.centerYAnchor),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.radioButton)
        setAccessibilityLabel(name)
        isFocusable = true
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        guard selected else { return }
        let h = Self.previewHeight + 5
        let path = NSBezierPath(roundedRect: NSRect(x: 0.5, y: bounds.height - h - 0.5, width: bounds.width - 1, height: h),
                                xRadius: 10, yRadius: 10)
        GStyle.accent.setStroke()
        path.lineWidth = 2.5
        path.stroke()
    }
}

/// Mini-Vorschau der Suchleiste mit den Farben und Schriftgrößen eines Themes.
@MainActor
private final class ThemePreview: NSView {
    private let theme: Theme

    init(_ theme: Theme) {
        self.theme = theme
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let ap = theme.nsAppearance ?? effectiveAppearance
        ap.performAsCurrentDrawingAppearance { self.paint(dark: ap.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua) }
    }

    private func paint(dark: Bool) {
        let t = theme
        let card = NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8)
        let wall = dark ? [NSColor(srgbRed: 0.16, green: 0.19, blue: 0.35, alpha: 1), NSColor(srgbRed: 0.33, green: 0.18, blue: 0.36, alpha: 1)]
                        : [NSColor(srgbRed: 0.62, green: 0.76, blue: 0.95, alpha: 1), NSColor(srgbRed: 0.93, green: 0.74, blue: 0.83, alpha: 1)]
        NSGradient(colors: wall)?.draw(in: card, angle: -60)

        let k: CGFloat = 0.4
        let inputH = max(18, t.inputHeight * k)
        let rowH = max(16, t.rowHeight * k)
        let panel = NSRect(x: 10, y: 10, width: bounds.width - 20, height: min(bounds.height - 16, inputH + 2 * rowH + 10))
        let shape = NSBezierPath(roundedRect: panel, xRadius: t.panelRadius * 0.6, yRadius: t.panelRadius * 0.6)
        (dark ? NSColor(white: 0.16, alpha: 0.97) : NSColor(white: 0.97, alpha: 0.97)).setFill()
        shape.fill()
        t.panelTint.color.setFill()
        shape.fill()

        let input = t.font(max(9, t.inputSize * k))
        ("gibby" as NSString).draw(at: NSPoint(x: panel.minX + 9, y: panel.minY + (inputH - input.pointSize * 1.25) / 2 + 2),
                                   withAttributes: [.font: input, .foregroundColor: t.textPrimary.color])

        let title = t.font(max(8, t.titleSize * 0.55), .medium)
        let sub = t.font(max(7, t.subtitleSize * 0.55))
        let rows: [(String, String, Bool)] = [("gibby", S("appearance.preview.settings"), true), ("GitHub", "github.com", false)]
        for (i, r) in rows.enumerated() {
            let rect = NSRect(x: panel.minX + 5, y: panel.minY + inputH + 2 + CGFloat(i) * rowH,
                              width: panel.width - 10, height: rowH - 2)
            if r.2 {
                t.selectionBg.color.setFill()
                NSBezierPath(roundedRect: rect, xRadius: t.rowRadius * 0.6, yRadius: t.rowRadius * 0.6).fill()
            }
            let icon = NSRect(x: rect.minX + 5, y: rect.midY - 6, width: 12, height: 12)
            (r.2 ? t.foreground(t.selectionText).withAlphaComponent(0.85) : NSColor.systemBlue).setFill()
            NSBezierPath(roundedRect: icon, xRadius: 3, yRadius: 3).fill()
            let x = icon.maxX + 6
            let lineH = title.pointSize * 1.2 + sub.pointSize * 1.2
            let y = rect.midY - lineH / 2
            (r.0 as NSString).draw(at: NSPoint(x: x, y: y), withAttributes: [
                .font: title, .foregroundColor: r.2 ? t.foreground(t.selectionText) : t.textPrimary.color])
            (r.1 as NSString).draw(at: NSPoint(x: x, y: y + title.pointSize * 1.2), withAttributes: [
                .font: sub, .foregroundColor: r.2 ? t.foreground(t.selectionSubtext) : t.textSecondary.color])
        }
        t.panelBorder.color.setStroke()
        shape.lineWidth = max(1, t.borderWidth * 0.8)
        shape.stroke()
    }
}

// MARK: Erweitert

final class AdvancedPage: FormPage {
    override func build() {
        header(.advanced, S("advanced.subtitle"))
        section(S("advanced.files"))
        row(S("advanced.config"), binder.button(S("advanced.config.edit"), symbol: "pencil") {
            edit("config.json") { ConfigStore.shared.update { _ in } }
        }, icon: SettingsStyle.badge("doc.text.fill", .systemBlue, size: 22), hint: S("advanced.config.hint"),
            terms: "config.json")
        row(S("advanced.language"), binder.button(S("advanced.language.edit"), symbol: "pencil") {
            if let url = try? L10n.exportFile(code: L10n.language) { NSWorkspace.shared.open(url) }
        }, icon: SettingsStyle.badge("character.bubble.fill", .systemPurple, size: 22), hint: S("advanced.language.hint"),
            terms: "lang json")
        row(S("advanced.folder"), binder.button(S("advanced.folder.open"), symbol: "folder") {
            try? FileManager.default.createDirectory(at: dataDirectory, withIntermediateDirectories: true)
            NSWorkspace.shared.open(dataDirectory)
        }, icon: SettingsStyle.badge("folder.fill", .systemCyan, size: 22), hint: S("advanced.folder.hint"),
            terms: "Application Support")

        section(S("advanced.learning"))
        row(S("learn.enabled"), binder.toggle(\.learning.enabled),
            icon: SettingsStyle.badge("brain.head.profile", .systemPink, size: 22), hint: S("learn.hint"),
            terms: "knowledge Frecency")
        row(S("learn.days"), binder.number(0...3650, { $0.learning.retentionDays }, { $0.learning.retentionDays = $1 }),
            icon: SettingsStyle.badge("calendar", .systemPink, size: 22), hint: S("learn.days.hint"), terms: "retentionDays")
        row(S("learn.size"), binder.number(0...1000, { $0.learning.maxSizeMB }, { $0.learning.maxSizeMB = $1 }),
            icon: SettingsStyle.badge("internaldrive.fill", .systemPink, size: 22), hint: S("learn.size.hint"), terms: "maxSizeMB")
        row(S("learn.suggest"), binder.number(1...20, { $0.learning.suggestionCount }, { $0.learning.suggestionCount = $1 }),
            icon: SettingsStyle.badge("sparkles", .systemPink, size: 22), hint: S("learn.suggest.hint"),
            terms: "suggestWhenEmpty suggestionCount", toggle: binder.toggle(\.learning.suggestWhenEmpty))
        let clearHistory = ConfirmControl(binder, button: S("learn.history.clear"), symbol: "trash",
                                          ask: S("learn.history.ask"), confirm: S("learn.history.confirm"),
                                          done: S("learn.history.done")) {
            SettingsWindowController.engine?.history.clear()
        }
        row(S("learn.history"), clearHistory, icon: SettingsStyle.badge("clock.arrow.circlepath", .systemPink, size: 22),
            hint: S("learn.history.hint"), terms: "searchHistory Suchverlauf history Verlauf",
            toggle: binder.toggle(\.learning.searchHistory))
        // Tabelle nicht inline (wächst): Anzahl und „Anzeigen“ öffnet ein Sheet mit Filter und Tabelle.
        let count = SettingsStyle.label("", color: GStyle.secondary)
        binder.bind { [weak count] in
            count?.stringValue = S("learn.count", ["n": String(SettingsWindowController.engine?.learnedEntries().count ?? 0)])
        }
        let show = binder.button(S("learn.show"), symbol: "list.bullet") { [weak self] in
            let learned = LearnedTable()
            self?.presentAsSheet(ListSheet(title: S("advanced.reset"), owner: learned, body: learned.view,
                                           filter: { learned.filter($0) }) { [weak self] in self?.binder.refresh() })
        }
        let line = NSStackView(views: [count, show])
        line.spacing = 12
        row(S("advanced.reset"), line, icon: SettingsStyle.badge("list.bullet.rectangle.fill", .systemPink, size: 22),
            hint: S("learn.show.hint"), terms: "knowledge Frecency Tabelle table " + S("learn.hint"))
        let reset = ConfirmControl(binder, button: S("advanced.reset.button"), symbol: "arrow.counterclockwise",
                                   ask: S("advanced.reset.ask"), confirm: S("advanced.reset.confirm"),
                                   done: S("advanced.reset.done")) { [weak self] in
            // knowledge.json löschen und melden, damit die Suche ihren Speicher leert
            try? FileManager.default.removeItem(at: dataDirectory.appendingPathComponent("knowledge.json"))
            NotificationCenter.default.post(name: Notification.Name("GibbyKnowledgeDidReset"), object: nil)
            DispatchQueue.main.async { self?.binder.refresh() }
        }
        row(S("learn.forgetAll"), reset,
            icon: SettingsStyle.badge("trash.fill", .systemRed, size: 22), hint: S("learn.forgetAll.hint"),
            terms: "knowledge Frecency reset " + S("advanced.reset.hint"))
    }

}

/// Ansicht per Button (Sheet) für wachsende Listen: Zurück, Titel, optional Filterfeld, Inhalt.
/// `grouped`: Inhalt in einer abgerundeten Gruppe. `owner` hält Tabellen-Objekte am Leben.
@MainActor
final class ListSheet: NSViewController, NSTextFieldDelegate {
    private let titleText: String
    private let size: NSSize
    private let owner: AnyObject?
    private let body: NSView
    private let grouped: Bool
    private let onFilter: ((String) -> Void)?
    private let onClose: () -> Void
    private let filter = GTextField(placeholder: S("web.filter"))
    /// Klick neben ein Textfeld im Sheet beendet die Eingabe (wie im Einstellungsfenster).
    private var clickMonitor: Any?

    init(title: String, size: NSSize = NSSize(width: 640, height: 440), owner: AnyObject? = nil, body: NSView,
         grouped: Bool = true, filter: ((String) -> Void)? = nil, onClose: @escaping () -> Void = {}) {
        titleText = title
        self.size = size
        self.owner = owner
        self.body = body
        self.grouped = grouped
        onFilter = filter
        self.onClose = onClose
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let root = GBackground { GStyle.background }
        let back = GButton(S("back"), symbol: "chevron.left", style: .plain) { [weak self] in self?.close() }
        back.keyEquivalent = "\u{1b}"
        let title = SettingsStyle.label(titleText, size: 15, weight: .semibold)
        var views: [NSView] = [back, title, NSView()]
        if onFilter != nil {
            filter.delegate = self
            filter.widthAnchor.constraint(equalToConstant: 200).isActive = true
            views.append(filter)
        }
        let bar = NSStackView(views: views)
        bar.spacing = 10
        let content: NSView = grouped ? FormGroup() : NSView()
        for v in [bar, content] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(v)
        }
        body.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(body)
        // Inhalt mit fester Höhe (z. B. Liste mit Leiste) darf kürzer sein als das Sheet
        let bottom = body.bottomAnchor.constraint(equalTo: content.bottomAnchor)
        bottom.priority = .defaultHigh
        NSLayoutConstraint.activate([
            root.widthAnchor.constraint(equalToConstant: size.width),
            root.heightAnchor.constraint(equalToConstant: size.height),
            bar.topAnchor.constraint(equalTo: root.topAnchor, constant: 14),
            bar.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 14),
            bar.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
            content.topAnchor.constraint(equalTo: bar.bottomAnchor, constant: 12),
            content.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            content.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
            content.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -16),
            body.topAnchor.constraint(equalTo: content.topAnchor),
            body.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            body.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            body.bottomAnchor.constraint(lessThanOrEqualTo: content.bottomAnchor),
            bottom,
        ])
        view = root
    }

    func controlTextDidChange(_ obj: Notification) {
        if obj.object as? NSTextField === filter { onFilter?(filter.stringValue) }
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        filter.setAccessibilityLabel(S("web.filter"))
        guard clickMonitor == nil else { return }
        clickMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
            MainActor.assumeIsolated {
                if let w = self?.view.window { SettingsWindow.endEditingOnOutsideClick(w, event) }
            }
            return event
        }
    }

    override func viewWillDisappear() {
        super.viewWillDisappear()
        if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
        clickMonitor = nil
    }

    /// Laufende Eingabe übernehmen, dann schließen.
    private func close() {
        view.window?.makeFirstResponder(nil)
        dismiss(nil)
        onClose()
    }

    override func cancelOperation(_ sender: Any?) { close() }
}

/// Gelernte Treffer: Icon und Treffer, Eingaben, Anzahl, zuletzt, Löschen je Zeile.
@MainActor
final class LearnedTable: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    private enum Column: String, CaseIterable {
        case item, queries, count, last, delete
        var width: CGFloat {
            switch self {
            case .item: 180
            case .queries: 140
            case .count: 56
            case .last: 90
            case .delete: 32
            }
        }
    }

    private let table = SettingsList.table(Column.allCases.map {
        (id: $0.rawValue, title: $0 == .delete ? "" : S("learn.col." + $0.rawValue), width: $0.width,
         flexible: $0 == .item || $0 == .queries)
    }, rowHeight: 30)
    private let empty = SettingsStyle.label(S("learn.empty"), size: 12, color: GStyle.secondary)
    private var all: [LearnedEntry] = []
    private var entries: [LearnedEntry] = []
    private var query = ""
    private(set) var view = NSView()
    private static let date: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .short
        f.timeStyle = .none
        f.doesRelativeDateFormatting = true
        return f
    }()

    override init() {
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
        reload()
    }

    func reload() {
        all = SettingsWindowController.engine?.learnedEntries() ?? []
        filter(query)
    }

    func filter(_ q: String) {
        query = q.trimmingCharacters(in: .whitespaces)
        entries = query.isEmpty ? all : all.filter { settingsMatches(([$0.title] + $0.queries).joined(separator: " "), query) }
        empty.isHidden = !entries.isEmpty
        table.reloadData()
    }

    func matches(_ q: String) -> Bool {
        all.contains { settingsMatches(([$0.title] + $0.queries).joined(separator: " "), q) }
    }

    @objc private func forget(_ sender: GButton) {
        let row = table.row(for: sender)
        guard entries.indices.contains(row) else { return }
        let id = entries[row].id
        SettingsWindowController.engine?.forget(itemID: id)
        entries.remove(at: row)
        all.removeAll { $0.id == id }
        SettingsStyle.animate { self.table.removeRows(at: [row], withAnimation: .effectFade) }
        empty.isHidden = !entries.isEmpty
    }

    private static func icon(_ id: String) -> NSImage? {
        id.hasPrefix("/") ? NSWorkspace.shared.icon(forFile: id) : SettingsStyle.symbol("sparkle", size: 13)
    }

    func numberOfRows(in tableView: NSTableView) -> Int { entries.count }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { HoverRowView() }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let id = tableColumn?.identifier.rawValue, let column = Column(rawValue: id) else { return nil }
        let e = entries[row]
        switch column {
        case .item:
            let cell = SettingsList.iconCell(tableView, id: id)
            cell.set(Self.icon(e.id), e.title)
            return cell
        case .queries, .count, .last:
            let ident = NSUserInterfaceItemIdentifier(id)
            let cell = tableView.makeView(withIdentifier: ident, owner: nil) as? NSTableCellView ?? {
                let c = NSTableCellView()
                c.identifier = ident
                let l = SettingsStyle.label("", size: 12, color: column == .queries ? GStyle.text : GStyle.secondary)
                if column == .queries { l.font = .monospacedSystemFont(ofSize: 11.5, weight: .regular) }
                l.alignment = column == .count ? .right : .left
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
            switch column {
            case .queries: cell.textField?.stringValue = e.queries.joined(separator: ", ")
            case .count: cell.textField?.stringValue = String(e.count)
            default: cell.textField?.stringValue = Self.date.string(from: e.lastUsed)
            }
            return cell
        case .delete:
            let ident = NSUserInterfaceItemIdentifier(id)
            if let c = tableView.makeView(withIdentifier: ident, owner: nil) { return c }
            let c = NSTableCellView()
            c.identifier = ident
            let b = GButton("", symbol: "trash", style: .plain)
            b.target = self
            b.action = #selector(forget(_:))
            b.setAccessibilityLabel(S("learn.forget"))
            c.addSubview(b)
            NSLayoutConstraint.activate([
                b.centerXAnchor.constraint(equalTo: c.centerXAnchor),
                b.centerYAnchor.constraint(equalTo: c.centerYAnchor),
            ])
            return c
        }
    }
}

/// Gefährliche Aktion mit Rückfrage in der Zeile statt Alert (Gelerntes zurücksetzen, Verlauf leeren).
@MainActor
final class ConfirmControl: NSStackView {
    private let binder: SettingsBinder
    private let button: String, symbol: String, ask: String, confirm: String, done: String
    private let action: () -> Void

    init(_ binder: SettingsBinder, button: String, symbol: String, ask: String, confirm: String, done: String,
         action: @escaping () -> Void) {
        self.binder = binder
        self.button = button
        self.symbol = symbol
        self.ask = ask
        self.confirm = confirm
        self.done = done
        self.action = action
        super.init(frame: .zero)
        spacing = 8
        alignment = .centerY
        wantsLayer = true
        idle()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func swap(_ views: [NSView]) {
        SettingsStyle.crossfade(self, duration: 0.15)
        setViews(views, in: .trailing)
    }

    private func idle() {
        swap([binder.button(button, symbol: symbol) { [weak self] in self?.askNow() }])
    }

    private func askNow() {
        let question = SettingsStyle.label(ask, color: GStyle.secondary)
        let cancel = binder.button(S("cancel")) { [weak self] in self?.idle() }
        let ok = binder.button(confirm, style: .destructive) { [weak self] in self?.run() }
        swap([question, cancel, ok])
    }

    private func run() {
        action()
        let mark = SettingsStyle.imageView(SettingsStyle.symbol("checkmark.circle.fill", size: 13), size: 16)
        mark.contentTintColor = GStyle.on
        swap([mark, SettingsStyle.label(done, color: GStyle.secondary)])
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in self?.idle() }
    }
}

// MARK: Info

final class InfoPage: FormPage {
    static let repository = URL(string: "https://github.com/xmarzl/gibby-macos-searchbar")!

    /// „Zeit: Ursache“ des letzten Fehlschlags der Anzeige-Prüfung, nil ohne Fehlschlag.
    static func lastShowFailure() -> String? {
        let d = UserDefaults.standard
        guard let cause = d.string(forKey: LauncherController.lastFailureCauseKey),
              PanelHealth.Problem(rawValue: cause) != nil else { return nil }
        let at = Date(timeIntervalSince1970: d.double(forKey: LauncherController.lastFailureAtKey))
        let time = DateFormatter.localizedString(from: at, dateStyle: .short, timeStyle: .short)
        return S("info.lastShow.value", ["time": time, "cause": S("info.lastShow." + cause)])
    }

    private var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "–"
    }

    override func build() {
        add(hero(), spacing: 0)
        section(S("info.updates"))
        let status = StatusView()
        binder.bind { [weak status] in status?.show(Updater.shared.status) }
        let check = binder.button(S("info.check"), symbol: "arrow.clockwise") { Updater.shared.checkNow() }
        // Wartet ein geprüftes Update, steht „Jetzt installieren“ an dieser Stelle (passt so auch in die Mindestbreite)
        binder.bind { [weak check] in
            check?.isEnabled = Updater.shared.status != .checking
            check?.isHidden = Updater.shared.readyVersion != nil
        }
        let install = binder.button(S("info.install"), symbol: "arrow.down.to.line") { Updater.shared.approve() }
        binder.bind { [weak install] in install?.isHidden = Updater.shared.readyVersion == nil }
        row(S("info.status"), NSStackView(views: [status, check, install]),
            icon: SettingsStyle.badge("arrow.down.circle.fill", .systemBlue, size: 22), hint: S("info.status.hint"),
            terms: "Update")
        // Nur lesbar: der Schalter steht unter Berechtigungen (eine Quelle, kein zweiter Schalter)
        let mode = SettingsStyle.label("", color: GStyle.secondary)
        binder.bind { [weak mode] in
            mode?.stringValue = S(ConfigStore.shared.config.autoInstallUpdates ? "info.installMode.auto" : "info.installMode.ask")
        }
        row(S("info.installMode"), mode, icon: SettingsStyle.badge("hand.raised.fill", .systemGray, size: 22),
            hint: S("info.installMode.hint"), terms: "Update Installation " + S("info.autoInstall"))

        section(S("info.about"))
        row(S("info.source"), binder.button("GitHub", symbol: "arrow.up.right") { NSWorkspace.shared.open(Self.repository) },
            icon: SettingsStyle.badge("chevron.left.forwardslash.chevron.right", .systemGray, size: 22),
            hint: S("info.source.hint"), terms: "Repository GitHub " + S("info.version") + " " + version)
        // Nur nach einem Fehlschlag der Prüfung beim Öffnen der Suchleiste (Zeitpunkt und kurze Ursache)
        if let last = Self.lastShowFailure() {
            row(S("info.lastShow"), SettingsStyle.label(last, size: 12, color: GStyle.secondary),
                icon: SettingsStyle.badge("eye.trianglebadge.exclamationmark", .systemOrange, size: 22),
                hint: S("info.lastShow.hint"), terms: "Suchleiste Panel Anzeige sichtbar visible")
        }

        // Gleicher Schalter wie unter Allgemein (beide über config.launchAtLogin), darunter der Zustand laut macOS
        section(S("general.start"))
        row(S("info.login"), binder.toggle(\.launchAtLogin),
            icon: SettingsStyle.badge("power", .systemGreen, size: 22), hint: S("general.login.hint"),
            terms: "Login Autostart Anmeldeobjekte Login Items")
        row(S("info.login.status"), loginStatus(),
            icon: SettingsStyle.badge("person.crop.circle.badge.checkmark", .systemGray, size: 22),
            hint: S("info.login.status.hint"), terms: "Login Autostart Anmeldeobjekte Login Items")

        // Alle Rechte, auch die optionaler Funktionen. Anzeigen fragt nie nach; nur „Erlauben“ löst etwas aus.
        section(S("info.permissions"))
        for p in Permission.allCases {
            row(p.name, permission(p), icon: SettingsStyle.badge(p.symbol, p.color, size: 22), hint: p.purpose,
                terms: "Berechtigungen Permissions")
        }
        row(S("info.autoInstall"), binder.toggle(\.autoInstallUpdates),
            icon: SettingsStyle.badge("arrow.down.circle.fill", .systemBlue, size: 22), hint: S("info.autoInstall.hint"),
            terms: "Update Berechtigungen Permissions Installation")
        row(S("info.setup"), GButton(S("general.setup.open")) {
                NotificationCenter.default.post(name: SetupAssistant.openRequest, object: nil)
            },
            icon: SettingsStyle.badge("checkmark.shield.fill", .systemTeal, size: 22), hint: S("info.setup.hint"),
            terms: "Setup Berechtigungen Permissions Assistent Assistant")

        NotificationCenter.default.removeObserver(self, name: Updater.statusDidChange, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(statusChanged),
                                               name: Updater.statusDidChange, object: nil)
        NotificationCenter.default.removeObserver(self, name: LoginItem.didChange, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(statusChanged),
                                               name: LoginItem.didChange, object: nil)
        NotificationCenter.default.removeObserver(self, name: NSWindow.didBecomeKeyNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(windowBecameKey(_:)),
                                               name: NSWindow.didBecomeKeyNotification, object: nil)
    }

    @objc private func statusChanged() { binder.refresh() }

    // MARK: Berechtigungen

    /// Letzter geprüfter Stand, leer bis zur ersten Prüfung.
    private var granted: [Permission: Bool] = [:]
    private var checking = false

    override func viewWillAppear() {
        super.viewWillAppear()
        checkPermissions()
    }

    @objc private func windowBecameKey(_ note: Notification) {
        guard isViewLoaded, let w = view.window, note.object as? NSWindow === w else { return }
        checkPermissions()
    }

    /// Prüft im Hintergrund (Automation nur ohne Abfrage, aber nicht auf dem Hauptthread).
    private func checkPermissions() {
        guard !checking else { return }
        checking = true
        DispatchQueue.global(qos: .userInitiated).async {
            let states = Dictionary(uniqueKeysWithValues: Permission.allCases.map { ($0, $0.isGranted) })
            DispatchQueue.main.async {
                MainActor.assumeIsolated { [weak self] in
                    guard let self else { return }
                    self.checking = false
                    self.granted = states
                    self.binder.refresh()
                }
            }
        }
    }

    /// Zustand des Anmeldeobjekts mit Symbol und Wort; bei nötiger Freigabe Knopf zu den Anmeldeobjekten.
    private func loginStatus() -> NSView {
        let icon = SettingsStyle.imageView(nil, size: 16)
        let label = SettingsStyle.label("", color: GStyle.secondary)
        // Freigabe-Text ist lang: umbrechen statt abschneiden
        label.maximumNumberOfLines = 3
        label.lineBreakMode = .byWordWrapping
        label.cell?.wraps = true
        label.preferredMaxLayoutWidth = 190
        label.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        let open = binder.button(S("info.login.open")) { NSWorkspace.shared.open(LoginItem.settingsURL) }
        binder.bind { [weak icon, weak label, weak open] in
            let error = LoginItem.lastError
            let line = LaunchAtLogin.line(LoginItem.status(), error: error)
            let symbol = line.ok ? "checkmark.circle.fill" : line.key == "info.login.off" ? "minus.circle.fill"
                : "exclamationmark.circle.fill"
            icon?.image = SettingsStyle.symbol(symbol, size: 14, weight: .semibold)
            icon?.contentTintColor = line.ok ? GStyle.on : line.key == "info.login.off" ? GStyle.secondary : .systemOrange
            label?.stringValue = S(line.key, ["error": error ?? ""])
            label?.toolTip = label?.stringValue
            open?.isHidden = !line.approval
        }
        let stack = NSStackView(views: [icon, label, open])
        stack.spacing = 6
        stack.alignment = .centerY
        stack.setCustomSpacing(12, after: label)
        return stack
    }

    /// Status mit Symbol und Wort (nicht nur Farbe), bei fehlendem Recht „Erlauben“ wie im Assistenten.
    private func permission(_ p: Permission) -> NSView {
        let icon = SettingsStyle.imageView(nil, size: 16)
        let label = SettingsStyle.label("", color: GStyle.secondary)
        let allow = binder.button(L10n.t("app.setup.allow")) { [weak self] in
            PermissionRequest.start(p) { self?.checkPermissions() }
        }
        allow.setAccessibilityLabel(L10n.t("app.setup.allowLabel", ["name": p.name]))
        binder.bind { [weak self, weak icon, weak label, weak allow] in
            let on = self?.granted[p]
            icon?.isHidden = on == nil
            icon?.image = on.flatMap {
                SettingsStyle.symbol($0 ? "checkmark.circle.fill" : "exclamationmark.circle.fill", size: 14, weight: .semibold)
            }
            icon?.contentTintColor = on == true ? GStyle.on : GStyle.off
            label?.stringValue = on.map { L10n.t($0 ? "app.setup.granted" : "app.setup.missing") } ?? ""
            allow?.isHidden = on != false
        }
        let line = NSStackView(views: [icon, label, allow])
        line.spacing = 6
        line.alignment = .centerY
        line.setCustomSpacing(12, after: label)
        return line
    }

    private func hero() -> NSView {
        let icon = SettingsStyle.imageView(NSApp.applicationIconImage, size: 64)
        let name = SettingsStyle.label("gibby", size: 22, weight: .bold)
        let ver = SettingsStyle.label(S("info.version") + " " + version, size: 12, color: GStyle.secondary)
        let text = NSStackView(views: [name, ver])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 2
        let stack = NSStackView(views: [icon, text])
        stack.spacing = 14
        stack.alignment = .centerY
        return stack
    }
}

/// Update-Status mit Icon (Form und Farbe unterscheiden sich, nicht nur die Farbe).
@MainActor
private final class StatusView: NSStackView {
    private let icon = SettingsStyle.imageView(nil, size: 16)
    private let spinner = NSProgressIndicator()
    private let text = SettingsStyle.label("", color: GStyle.secondary)

    init() {
        super.init(frame: .zero)
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isHidden = true
        setViews([icon, spinner, text], in: .leading)
        spacing = 6
        alignment = .centerY
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    }

    required init?(coder: NSCoder) { fatalError() }

    func show(_ status: Updater.Status) {
        let (symbol, color, message): (String?, NSColor, String) = switch status {
        case .unknown: ("questionmark.circle", GStyle.secondary, S("info.status.unknown"))
        case .checking: (nil, GStyle.secondary, S("info.status.checking"))
        case .upToDate: ("checkmark.seal.fill", .systemGreen, S("info.status.current"))
        case .available(let v): ("arrow.down.circle.fill", .systemBlue, S("info.status.available", ["version": v]))
        case .ready(let v): ("shippingbox.fill", .systemBlue, S("info.status.ready", ["version": v]))
        case .failed(let why): ("exclamationmark.triangle.fill", .systemOrange, S("info.status.failed", ["reason": why]))
        }
        icon.isHidden = symbol == nil
        icon.image = symbol.flatMap { SettingsStyle.symbol($0, size: 14, weight: .semibold) }
        icon.contentTintColor = color
        spinner.isHidden = symbol != nil
        if symbol == nil { spinner.startAnimation(nil) } else { spinner.stopAnimation(nil) }
        text.stringValue = message
    }
}
