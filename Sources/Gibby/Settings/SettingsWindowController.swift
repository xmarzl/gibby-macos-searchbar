import AppKit
import GibbyCore

/// Seiten der Seitenleiste. Raw-Werte = Seiten-IDs aus `SettingsPage.all` (Kern), Titel `page.<id>`.
enum SettingsPane: String, CaseIterable {
    case overview, general, features, terminal, workflows, contacts, mail, translation, music, passwords, exclusions, appearance, advanced, info

    var title: String { L10n.t("page." + rawValue) }

    var symbol: String {
        switch self {
        case .overview: "square.grid.2x2.fill"
        case .general: "gearshape.fill"
        case .features: "bolt.fill"
        case .terminal: "terminal.fill"
        case .workflows: "arrow.triangle.branch"
        case .contacts: "person.crop.circle.fill"
        case .mail: "envelope.fill"
        case .translation: "translate"
        case .music: "music.note"
        case .passwords: "key.fill"
        case .exclusions: "hand.raised.fill"
        case .appearance: "paintpalette.fill"
        case .advanced: "wrench.and.screwdriver.fill"
        case .info: "info"
        }
    }

    var color: NSColor {
        switch self {
        case .overview: .systemBlue
        case .general: .systemGray
        case .features: .systemOrange
        case .terminal: NSColor(white: 0.25, alpha: 1)
        case .workflows: .systemPurple
        case .contacts: .systemBrown
        case .mail: .systemBlue
        case .translation: .systemCyan
        case .music: .systemPink
        case .passwords: .systemYellow
        case .exclusions: .systemRed
        case .appearance: .systemIndigo
        case .advanced: .systemTeal
        case .info: .systemGreen
        }
    }

    @MainActor func makePage(open: @escaping (String) -> Void) -> SettingsPageController {
        switch self {
        case .overview:
            let o = OverviewPage()
            o.openPage = open
            return o
        case .general: return GeneralPage()
        case .features: return FeaturesPage()
        case .terminal: return TerminalPage()
        case .workflows: return WorkflowsPage()
        case .contacts: return ContactsPage()
        case .mail: return MailPage()
        case .translation: return TranslationPage()
        case .music: return MusicPage()
        case .passwords: return PasswordsPage()
        case .exclusions: return ExclusionsPage()
        case .appearance: return AppearancePage()
        case .advanced: return AdvancedPage()
        case .info: return InfoPage()
        }
    }
}

/// Einstellungsfenster. `show(page:)` nimmt Seiten-ID oder Titel, z. B. "websearch" oder "Websuche".
@MainActor
final class SettingsWindowController: NSWindowController {
    static let shared = SettingsWindowController()
    /// Name des gespeicherten Fensterrahmens; scripts/check-window.sh setzt "" (nichts in die Benutzer-Defaults).
    static var frameName = "GibbySettings"

    private let frame = SettingsFrameController()
    private var root: SettingsRootController { frame.root }

    private init() {
        let window = SettingsWindow(
            contentRect: NSRect(x: 0, y: 0, width: 920, height: 640),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.toolbarStyle = .unified
        window.titlebarAppearsTransparent = true
        window.contentViewController = frame
        window.setContentSize(NSSize(width: 920, height: 640))
        // Reiter der Funktionen kürzen nie: Platz für alle Titel (de) neben der Seitenleiste; Höhe plus Fußleiste
        window.minSize = NSSize(width: 860, height: 480 + SettingsFooter.height)
        window.center()
        window.setFrameAutosaveName(Self.frameName)
        super.init(window: window)
        fitFrame()

        window.onFind = { [weak self] in self?.root.focusSearch() }
        let toolbar = NSToolbar(identifier: "gibby.settings")
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false
        window.toolbar = toolbar
        root.onTitle = { [weak window] in window?.title = $0 }
        root.updateTitle()

        let center = NotificationCenter.default
        center.addObserver(forName: ConfigStore.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.root.refresh() }
        }
        center.addObserver(forName: WorkflowStore.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.root.refresh() }
        }
        center.addObserver(forName: L10n.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.root.languageChanged()
                self?.frame.footer.reload()
            }
        }
        center.addObserver(forName: Theme.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.applyTheme(rebuild: true) }
        }
        applyTheme(rebuild: false)
    }

    /// Gelerntes: Suche der App (setzt main.swift). Ohne Engine bleibt die Tabelle leer.
    static var engine: SearchEngine?

    /// Theme auf das ganze Fenster anwenden: Erscheinungsbild, Grund, alle Seiten neu zeichnen.
    private func applyTheme(rebuild: Bool) {
        GStyle.reload()
        window?.appearance = GStyle.theme.nsAppearance
        window?.backgroundColor = GStyle.background
        if rebuild {
            root.languageChanged()
            frame.footer.reload()
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Gespeicherter Rahmen (auch einer älteren Version): mindestens `minSize`, ganz im sichtbaren Bildschirmbereich.
    func fitFrame() {
        guard let window, let screen = window.screen ?? NSScreen.main else { return }
        let vis = screen.visibleFrame
        var f = window.frame
        f.size.width = min(max(f.width, window.minSize.width), vis.width)
        f.size.height = min(max(f.height, window.minSize.height), vis.height)
        f.origin.x = min(max(f.minX, vis.minX), vis.maxX - f.width)
        f.origin.y = min(max(f.minY, vis.minY), vis.maxY - f.height)
        if f != window.frame { window.setFrame(f, display: false) }
    }

    func show(page: String?) {
        if let page, !page.isEmpty { root.select(page) }
        fitFrame()
        NSApp.activate()
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }
}

/// Fensterinhalt: Seitenleiste und Seiten (oben), feste Fußleiste über die volle Breite (unten).
@MainActor
final class SettingsFrameController: NSViewController {
    let root = SettingsRootController()
    let footer = SettingsFooterView()

    init() { super.init(nibName: nil, bundle: nil) }

    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let v = NSView()
        addChild(root)
        for sub in [root.view, footer] {
            sub.translatesAutoresizingMaskIntoConstraints = false
            v.addSubview(sub)
        }
        NSLayoutConstraint.activate([
            root.view.topAnchor.constraint(equalTo: v.topAnchor),
            root.view.leadingAnchor.constraint(equalTo: v.leadingAnchor),
            root.view.trailingAnchor.constraint(equalTo: v.trailingAnchor),
            root.view.bottomAnchor.constraint(equalTo: footer.topAnchor),
            footer.leadingAnchor.constraint(equalTo: v.leadingAnchor),
            footer.trailingAnchor.constraint(equalTo: v.trailingAnchor),
            footer.bottomAnchor.constraint(equalTo: v.bottomAnchor),
        ])
        view = v
    }
}

/// Cmd+W schließt, Cmd+F sucht (die App hat kein sichtbares Menü).
final class SettingsWindow: NSWindow {
    var onFind: () -> Void = {}

    override func sendEvent(_ event: NSEvent) {
        Self.endEditingOnOutsideClick(self, event)
        super.sendEvent(event)
    }

    /// Klick neben ein Textfeld (freie Fläche oder anderes Control) beendet die Eingabe und übernimmt den Wert.
    /// Auch für Sheets (`ListSheet`).
    static func endEditingOnOutsideClick(_ window: NSWindow, _ event: NSEvent) {
        guard event.type == .leftMouseDown, event.window === window, let editor = window.firstResponder as? NSTextView,
              editor.isFieldEditor, let field = editor.delegate as? NSTextField, let content = window.contentView else { return }
        let hit = content.hitTest(content.superview?.convert(event.locationInWindow, from: nil) ?? event.locationInWindow)
        if let hit, !(hit === field || hit.isDescendant(of: field)), !(hit is NSTextView || (hit as? NSTextField)?.isEditable == true) {
            window.makeFirstResponder(nil)
        }
    }

    /// Wechsel in ein anderes Fenster (z. B. Suchleiste) übernimmt eine laufende Eingabe. Nur der Feld-Editor
    /// endet; ein anderes Control (Dropdown, Button) behält den Tastaturfokus.
    override func resignKey() {
        if let editor = firstResponder as? NSTextView, editor.isFieldEditor { makeFirstResponder(nil) }
        super.resignKey()
    }

    /// Schließen übernimmt eine laufende Eingabe (Cmd+W, Schließknopf).
    override func close() {
        makeFirstResponder(nil)
        super.close()
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if let recorder = firstResponder as? HotKeyRecorder, recorder.isRecording {
            return recorder.record(event)
        }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags == .command, let key = event.charactersIgnoringModifiers?.lowercased() {
            if key == "w" { performClose(nil); return true }
            if key == "f" { onFind(); return true }
        }
        return super.performKeyEquivalent(with: event)
    }
}

/// Seitenleiste (Suche + Seiten mit farbigen Icons) und Inhaltsbereich mit Crossfade.
@MainActor
final class SettingsRootController: NSSplitViewController, NSTableViewDataSource, NSTableViewDelegate,
    NSSearchFieldDelegate {
    var onTitle: (String) -> Void = { _ in }

    private let table = NSTableView()
    private let search = GTextField(placeholder: S("search"))
    /// Leerzustand der Suche: „Keine Treffer für …“.
    private let noResults = SettingsStyle.label("", size: 12, color: GStyle.secondary)
    private let content = NSViewController()
    /// Seiten werden erst beim ersten Öffnen gebaut.
    private var pages: [SettingsPane: SettingsPageController] = [:]
    private var visible = SettingsPane.allCases
    private var current = SettingsPane.overview
    private var query = ""
    private var languagePending = false

    override func viewDidLoad() {
        super.viewDidLoad()
        table.addTableColumn(NSTableColumn(identifier: .init("page")))
        table.headerView = nil
        // Auswahl selbst zeichnen (HoverRowView): Akzentfarbe im Key-Fenster, sonst Grau. Kein Source-List-Material,
        // damit Auswahl und Text in jedem Zustand gleich lesbar sind.
        table.style = .plain
        table.selectionHighlightStyle = .regular
        table.backgroundColor = .clear
        table.rowHeight = 32
        table.intercellSpacing = NSSize(width: 0, height: 2)
        table.dataSource = self
        table.delegate = self
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true

        search.delegate = self
        search.setAccessibilityLabel(S("search"))
        noResults.isHidden = true
        noResults.lineBreakMode = .byWordWrapping
        noResults.maximumNumberOfLines = 0

        let side = GBackground { GStyle.surface }
        for v in [search, scroll, noResults] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            side.addSubview(v)
        }
        NSLayoutConstraint.activate([
            search.topAnchor.constraint(equalTo: side.safeAreaLayoutGuide.topAnchor, constant: 6),
            search.leadingAnchor.constraint(equalTo: side.leadingAnchor, constant: 10),
            search.trailingAnchor.constraint(equalTo: side.trailingAnchor, constant: -10),
            scroll.topAnchor.constraint(equalTo: search.bottomAnchor, constant: 8),
            scroll.leadingAnchor.constraint(equalTo: side.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: side.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: side.bottomAnchor),
            noResults.topAnchor.constraint(equalTo: search.bottomAnchor, constant: 14),
            noResults.leadingAnchor.constraint(equalTo: side.leadingAnchor, constant: 16),
            noResults.trailingAnchor.constraint(lessThanOrEqualTo: side.trailingAnchor, constant: -12),
        ])
        let sidebar = NSViewController()
        sidebar.view = side

        content.view = GBackground { GStyle.background }
        content.view.wantsLayer = true
        let sideItem = NSSplitViewItem(viewController: sidebar)
        sideItem.minimumThickness = 210
        sideItem.maximumThickness = 240
        sideItem.canCollapse = false
        addSplitViewItem(sideItem)
        addSplitViewItem(NSSplitViewItem(viewController: content))
        show(current, animated: false)
    }

    func focusSearch() {
        view.window?.makeFirstResponder(search)
    }

    func select(_ name: String) {
        _ = view
        let key = Self.normalize(name)
        let id = SettingsPage.all.first { $0.id == key || Self.normalize($0.title) == key }?.id ?? key
        // Universal Actions stehen auf der Seite Workflows, Wörterbuch und DeepL auf der Seite Übersetzung
        if let pane = SettingsPane(rawValue: Self.aliases[id] ?? id) {
            show(pane)
        } else if let section = FeatureSection(id) {
            show(.features)
            (page(.features) as? FeaturesPage)?.show(section)
        }
    }

    private static let aliases = ["actions": SettingsPane.workflows.rawValue, "dictionary": SettingsPane.translation.rawValue,
                                  "deepl": SettingsPane.translation.rawValue]

    private static func normalize(_ s: String) -> String {
        s.trimmingCharacters(in: .whitespaces).lowercased()
            .replacingOccurrences(of: "ä", with: "ae")
            .replacingOccurrences(of: "ö", with: "oe")
            .replacingOccurrences(of: "ü", with: "ue")
            .replacingOccurrences(of: "ß", with: "ss")
    }

    private func page(_ pane: SettingsPane) -> SettingsPageController {
        if let p = pages[pane] { return p }
        let p = pane.makePage { [weak self] in self?.select($0) }
        pages[pane] = p
        if !query.isEmpty { _ = p.filter(query) }
        return p
    }

    private func show(_ pane: SettingsPane, animated: Bool = true) {
        current = pane
        let vc = page(pane)
        if vc.parent !== content {
            settingsEndEditing(in: content.view)
            if animated { SettingsStyle.crossfade(content.view) }
            content.children.forEach { $0.removeFromParent() }
            content.view.subviews.forEach { $0.removeFromSuperview() }
            content.addChild(vc)
            vc.view.translatesAutoresizingMaskIntoConstraints = false
            content.view.addSubview(vc.view)
            NSLayoutConstraint.activate([
                vc.view.topAnchor.constraint(equalTo: content.view.topAnchor),
                vc.view.bottomAnchor.constraint(equalTo: content.view.bottomAnchor),
                vc.view.leadingAnchor.constraint(equalTo: content.view.leadingAnchor),
                vc.view.trailingAnchor.constraint(equalTo: content.view.trailingAnchor),
            ])
        }
        if let i = visible.firstIndex(of: pane), table.selectedRow != i {
            table.selectRowIndexes([i], byExtendingSelection: false)
        }
        updateTitle()
    }

    func updateTitle() { onTitle(current.title) }

    func filter(_ query: String) {
        _ = view
        self.query = query.trimmingCharacters(in: .whitespaces)
        let q = self.query
        visible = SettingsPane.allCases.filter { pane in
            let byTitle = !q.isEmpty && settingsMatches(pane.title, q)
            let hit = page(pane).filter(byTitle ? "" : q)
            return byTitle || hit
        }
        table.reloadData()
        noResults.stringValue = S("search.none", ["q": q])
        noResults.isHidden = !visible.isEmpty
        content.view.isHidden = visible.isEmpty
        if visible.isEmpty {
            NSAccessibility.post(element: noResults, notification: .announcementRequested, userInfo: [
                .announcement: noResults.stringValue, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
        }
        if let first = visible.first, !visible.contains(current) { show(first) } else { show(current, animated: false) }
    }

    func controlTextDidChange(_ obj: Notification) { filter(search.stringValue) }

    func refresh() { pages.values.forEach { $0.refresh() } }

    /// Sprache gewechselt: alle Seiten neu bauen (einmal pro Runloop-Durchgang).
    func languageChanged() {
        guard !languagePending else { return }
        languagePending = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.languagePending = false
            settingsEndEditing(in: self.content.view)
            self.content.children.forEach { $0.removeFromParent() }
            self.content.view.subviews.forEach { $0.removeFromSuperview() }
            self.pages = [:]
            self.search.placeholder = S("search")
            self.search.setAccessibilityLabel(S("search"))
            self.table.reloadData()
            self.view.needsDisplay = true
            self.view.subviews.forEach { $0.needsDisplay = true }
            self.filter(self.search.stringValue)
            self.show(self.current, animated: true)
        }
    }

    // MARK: Seitenleiste

    func numberOfRows(in tableView: NSTableView) -> Int { visible.count }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { HoverRowView() }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let pane = visible[row]
        let id = NSUserInterfaceItemIdentifier("pane")
        let cell = tableView.makeView(withIdentifier: id, owner: nil) as? NSTableCellView ?? {
            let c = NSTableCellView()
            c.identifier = id
            let image = SettingsStyle.imageView(nil, size: 22)
            let text = SettingsStyle.label("", size: 13)
            let stack = NSStackView(views: [image, text])
            stack.spacing = 9
            stack.translatesAutoresizingMaskIntoConstraints = false
            c.addSubview(stack)
            c.textField = text
            c.imageView = image
            NSLayoutConstraint.activate([
                stack.leadingAnchor.constraint(equalTo: c.leadingAnchor, constant: 16),
                stack.trailingAnchor.constraint(lessThanOrEqualTo: c.trailingAnchor, constant: -12),
                stack.centerYAnchor.constraint(equalTo: c.centerYAnchor),
            ])
            return c
        }()
        cell.imageView?.image = SettingsStyle.badge(pane.symbol, pane.color, size: 22)
        cell.textField?.stringValue = pane.title
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        let i = table.selectedRow
        if visible.indices.contains(i), visible[i] != current { show(visible[i]) }
    }
}

/// Tabellenzeile mit weicher Hover-Fläche (nicht bei Auswahl).
@MainActor
final class HoverRowView: NSTableRowView {
    private var hovered = false {
        didSet { if oldValue != hovered { needsDisplay = true } }
    }
    private var area: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area { removeTrackingArea(area) }
        let a = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
                               owner: self, userInfo: nil)
        addTrackingArea(a)
        area = a
    }

    override func drawSelection(in dirtyRect: NSRect) {
        GStyle.accent.setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 8, dy: 1), xRadius: 7, yRadius: 7).fill()
    }

    override var isSelected: Bool {
        didSet { updateText() }
    }

    override func didAddSubview(_ subview: NSView) {
        super.didAddSubview(subview)
        updateText()
    }

    /// Text der gewählten Zeile in Auswahlfarbe des Themes.
    private func updateText() {
        for case let cell as NSTableCellView in subviews {
            cell.textField?.textColor = isSelected ? GStyle.selectionText : GStyle.text
        }
    }

    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }

    override func drawBackground(in dirtyRect: NSRect) {
        super.drawBackground(in: dirtyRect)
        guard hovered, !isSelected else { return }
        SettingsStyle.hoverFill.setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 8, dy: 1), xRadius: 7, yRadius: 7).fill()
    }
}
