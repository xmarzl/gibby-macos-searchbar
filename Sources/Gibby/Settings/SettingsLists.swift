import AppKit
import GibbyCore
import UniformTypeIdentifiers

/// Bausteine für Listen in Gruppen: Tabelle mit fester Höhe und Leiste „+ −“ (Hover-Rahmen).

@MainActor
enum SettingsList {
    /// Tabelle ohne eigenen Hintergrund für eine abgerundete Gruppe.
    static func table(_ columns: [(id: String, title: String, width: CGFloat, flexible: Bool)],
                      header: Bool = true, rowHeight: CGFloat = 28) -> NSTableView {
        let table = NSTableView()
        for c in columns {
            let col = NSTableColumn(identifier: .init(c.id))
            col.headerCell = GHeaderCell(textCell: c.title)
            col.width = c.width
            col.minWidth = c.flexible ? 60 : c.width
            if !c.flexible { col.maxWidth = c.width }
            col.resizingMask = c.flexible ? .autoresizingMask : []
            table.addTableColumn(col)
        }
        if !header { table.headerView = nil }
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.style = .plain
        table.backgroundColor = .clear
        table.rowHeight = rowHeight
        table.intercellSpacing = NSSize(width: 8, height: 2)
        table.allowsMultipleSelection = true
        table.usesAutomaticRowHeights = false
        return table
    }

    /// Tabelle, Leiste darunter. Feste Höhe, die Tabelle scrollt selbst.
    static func box(_ table: NSTableView, height: CGFloat, bar: NSView) -> NSView {
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        let line = NSBox()
        line.boxType = .separator
        let box = NSView()
        for v in [scroll, line, bar] {
            v.translatesAutoresizingMaskIntoConstraints = false
            box.addSubview(v)
        }
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: box.topAnchor, constant: 4),
            scroll.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 4),
            scroll.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -4),
            scroll.heightAnchor.constraint(equalToConstant: height),
            line.topAnchor.constraint(equalTo: scroll.bottomAnchor),
            line.leadingAnchor.constraint(equalTo: box.leadingAnchor),
            line.trailingAnchor.constraint(equalTo: box.trailingAnchor),
            bar.topAnchor.constraint(equalTo: line.bottomAnchor, constant: 4),
            bar.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 6),
            bar.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -8),
            bar.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -4),
        ])
        return box
    }

    /// Kleiner Symbol-Button, Rahmen nur beim Hover.
    static func iconButton(_ symbol: String, _ label: String, target: AnyObject, action: Selector) -> GButton {
        let b = GButton("", symbol: symbol, style: .plain)
        b.target = target
        b.action = action
        b.setAccessibilityLabel(label)
        b.widthAnchor.constraint(equalToConstant: 28).isActive = true
        return b
    }

    /// „+ −“ links, optional etwas rechts (z. B. Filterfeld oder Hinweis).
    /// `confirm`: „−“ fragt erst in der Leiste nach (Abbrechen / Entfernen), statt sofort zu löschen.
    static func bar(target: AnyObject, add: Selector, remove: Selector, trailing: NSView? = nil,
                    confirm: Bool = false) -> NSView {
        let minus = iconButton("minus", S("list.remove"), target: target, action: remove)
        let views: [NSView] = [iconButton("plus", S("list.add"), target: target, action: add), minus]
        let stack = NSStackView(views: views)
        stack.spacing = 2
        if confirm {
            let question = SettingsStyle.label(S("list.remove.ask"), color: GStyle.secondary)
            let cancel = GButton(S("cancel"))
            let ok = GButton(S("list.remove"), style: .destructive)
            let ask = NSStackView(views: [question, cancel, ok])
            ask.spacing = 8
            ask.isHidden = true
            stack.addView(ask, in: .leading)
            stack.setCustomSpacing(10, after: minus)
            minus.action = nil
            // Während der Rückfrage weicht der rechte Teil (Platz in schmalen Listen)
            func asking(_ on: Bool) { ask.isHidden = !on; trailing?.isHidden = on }
            minus.onAction = { asking(true) }
            cancel.onAction = { asking(false) }
            ok.onAction = { [weak target, weak ok] in
                asking(false)
                NSApp.sendAction(remove, to: target, from: ok)
            }
        }
        if let trailing {
            stack.addView(trailing, in: .trailing)
        }
        stack.heightAnchor.constraint(equalToConstant: 28).isActive = true
        return stack
    }

    /// Zelle mit Icon und zwei Zeilen Text (wiederverwendbar).
    static func iconCell(_ table: NSTableView, id: String) -> IconCell {
        let ident = NSUserInterfaceItemIdentifier(id)
        if let c = table.makeView(withIdentifier: ident, owner: nil) as? IconCell { return c }
        let c = IconCell()
        c.identifier = ident
        return c
    }

    /// Logo 16 pt, zentriert (wiederverwendbar).
    static func logoCell(_ table: NSTableView) -> NSTableCellView {
        let ident = NSUserInterfaceItemIdentifier("logo")
        if let c = table.makeView(withIdentifier: ident, owner: nil) as? NSTableCellView { return c }
        let c = NSTableCellView()
        c.identifier = ident
        let image = SettingsStyle.imageView(nil, size: 16)
        image.contentTintColor = GStyle.secondary
        c.addSubview(image)
        c.imageView = image
        NSLayoutConstraint.activate([
            image.centerXAnchor.constraint(equalTo: c.centerXAnchor),
            image.centerYAnchor.constraint(equalTo: c.centerYAnchor),
        ])
        return c
    }

    /// Editierbare Textzelle (wiederverwendbar).
    static func textCell(_ table: NSTableView, id: String, delegate: NSTextFieldDelegate, mono: Bool = false,
                         placeholder: String = "") -> NSTableCellView {
        let ident = NSUserInterfaceItemIdentifier(id)
        if let c = table.makeView(withIdentifier: ident, owner: nil) as? NSTableCellView { return c }
        let c = NSTableCellView()
        c.identifier = ident
        let field = NSTextField(string: "")
        field.identifier = ident
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.textColor = GStyle.text
        field.lineBreakMode = .byTruncatingTail
        field.placeholderAttributedString = NSAttributedString(string: placeholder, attributes: [
            .foregroundColor: GStyle.secondary, .font: NSFont.systemFont(ofSize: NSFont.systemFontSize),
        ])
        field.delegate = delegate
        if mono { field.font = .monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .regular) }
        field.translatesAutoresizingMaskIntoConstraints = false
        c.addSubview(field)
        c.textField = field
        NSLayoutConstraint.activate([
            field.leadingAnchor.constraint(equalTo: c.leadingAnchor, constant: 2),
            field.trailingAnchor.constraint(equalTo: c.trailingAnchor, constant: -2),
            field.centerYAnchor.constraint(equalTo: c.centerYAnchor),
        ])
        return c
    }

    /// Schalter-Zelle (wiederverwendbar).
    static func checkCell(_ table: NSTableView, id: String, target: AnyObject, action: Selector) -> CheckCell {
        let ident = NSUserInterfaceItemIdentifier(id)
        if let c = table.makeView(withIdentifier: ident, owner: nil) as? CheckCell { return c }
        let c = CheckCell(target: target, action: action)
        c.identifier = ident
        return c
    }

    /// Ordner/Apps per Drag & Drop als Datei-URLs.
    static func droppedURLs(_ info: NSDraggingInfo) -> [URL] {
        info.draggingPasteboard.readObjects(forClasses: [NSURL.self],
                                            options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    }
}

@MainActor
final class IconCell: NSTableCellView {
    let icon = SettingsStyle.imageView(nil, size: 20)
    let title = SettingsStyle.label("")
    let detail = SettingsStyle.label("", size: 11, color: GStyle.secondary)

    init() {
        super.init(frame: .zero)
        let text = NSStackView(views: [title, detail])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 0
        let stack = NSStackView(views: [icon, text])
        stack.spacing = 8
        stack.alignment = .centerY
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        imageView = icon
        textField = title
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -4),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    func set(_ image: NSImage?, _ title: String, _ detail: String = "") {
        icon.image = image
        self.title.stringValue = title
        self.detail.stringValue = detail
        self.detail.isHidden = detail.isEmpty
    }
}

@MainActor
final class CheckCell: NSTableCellView {
    let box = GSwitch()

    init(target: AnyObject, action: Selector) {
        super.init(frame: .zero)
        box.target = target
        box.action = action
        addSubview(box)
        NSLayoutConstraint.activate([
            box.centerXAnchor.constraint(equalTo: centerXAnchor),
            box.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }
}

/// Liste von Apps oder Ordnern mit „+ −“ und Drag & Drop. Liest und schreibt über `get`/`set`.
@MainActor
final class PathListEditor: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    enum Kind { case apps, folders }

    private let kind: Kind
    private let get: (GibbyConfig) -> [String]
    private let set: (inout GibbyConfig, [String]) -> Void
    private let table = SettingsList.table([("item", "", 300, true)], header: false, rowHeight: 34)
    private let empty: NSTextField
    private var items: [String] = []
    private(set) var view = NSView()

    init(_ kind: Kind, empty: String, height: CGFloat = 116, get: @escaping (GibbyConfig) -> [String],
         set: @escaping (inout GibbyConfig, [String]) -> Void) {
        self.kind = kind
        self.get = get
        self.set = set
        self.empty = SettingsStyle.label(empty, size: 12, color: GStyle.secondary)
        super.init()
        table.dataSource = self
        table.delegate = self
        table.registerForDraggedTypes([.fileURL])
        table.setDraggingSourceOperationMask(.copy, forLocal: false)
        view = SettingsList.box(table, height: height, bar: SettingsList.bar(target: self, add: #selector(plus),
                                                                           remove: #selector(minus)))
        self.empty.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(self.empty)
        NSLayoutConstraint.activate([
            self.empty.centerXAnchor.constraint(equalTo: table.enclosingScrollView!.centerXAnchor),
            self.empty.centerYAnchor.constraint(equalTo: table.enclosingScrollView!.centerYAnchor),
        ])
        reload()
    }

    func reload() {
        items = get(ConfigStore.shared.config)
        empty.isHidden = !items.isEmpty
        table.reloadData()
    }

    func matches(_ query: String) -> Bool {
        items.contains { settingsMatches($0 + " " + display($0).title, query) }
    }

    private func store(_ list: [String]) {
        ConfigStore.shared.update { set(&$0, list) }
        reload()
    }

    /// Bundle-ID bzw. Pfad mit ~ aus einer URL.
    private func value(_ url: URL) -> String? {
        switch kind {
        case .apps: Bundle(url: url)?.bundleIdentifier
        case .folders: (url.path as NSString).abbreviatingWithTildeInPath
        }
    }

    private func add(_ urls: [URL]) {
        var list = items
        for v in urls.compactMap(value) where !list.contains(v) { list.append(v) }
        if list != items { store(list) }
    }

    @objc private func plus() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        switch kind {
        case .apps:
            panel.canChooseFiles = true
            panel.canChooseDirectories = false
            panel.allowedContentTypes = [.application]
            panel.directoryURL = URL(fileURLWithPath: "/Applications")
        case .folders:
            panel.canChooseFiles = false
            panel.canChooseDirectories = true
        }
        guard let window = table.window else { return }
        panel.beginSheetModal(for: window) { [weak self] response in
            MainActor.assumeIsolated {
                guard response == .OK else { return }
                self?.add(panel.urls)
            }
        }
    }

    @objc private func minus() {
        let rows = table.selectedRowIndexes
        guard !rows.isEmpty else { return }
        store(items.enumerated().filter { !rows.contains($0.offset) }.map(\.element))
    }

    private func display(_ value: String) -> (title: String, detail: String, icon: NSImage?) {
        switch kind {
        case .apps where value == "local.gibby" || value == Bundle.main.bundleIdentifier:
            return ("gibby", value, NSApp.applicationIconImage)
        case .apps:
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: value) {
                return (AppScanner.displayName(atPath: url.path),
                        value, NSWorkspace.shared.icon(forFile: url.path))
            }
            return (value, S("list.notInstalled"), NSWorkspace.shared.icon(for: .application))
        case .folders:
            let path = (value as NSString).expandingTildeInPath
            let name = (path as NSString).lastPathComponent
            return (name.isEmpty ? value : name, value, NSWorkspace.shared.icon(forFile: path))
        }
    }

    // MARK: Tabelle

    func numberOfRows(in tableView: NSTableView) -> Int { items.count }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { HoverRowView() }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let cell = SettingsList.iconCell(tableView, id: "item")
        let d = display(items[row])
        cell.set(d.icon, d.title, d.detail)
        return cell
    }

    func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int,
                   proposedDropOperation op: NSTableView.DropOperation) -> NSDragOperation {
        let ok = SettingsList.droppedURLs(info).contains { value($0) != nil && (kind == .apps || $0.hasDirectoryPath) }
        if ok { tableView.setDropRow(-1, dropOperation: .on) }
        return ok ? .copy : []
    }

    func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int,
                   dropOperation: NSTableView.DropOperation) -> Bool {
        let urls = SettingsList.droppedURLs(info).filter { kind == .apps || $0.hasDirectoryPath }
        add(urls)
        return !urls.isEmpty
    }
}
