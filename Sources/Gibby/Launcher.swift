import AppKit
import GibbyCore
import os

/// Rahmenloses, nicht-aktivierendes Panel. Nimmt Tastatur an, ohne die App zu aktivieren.
final class LauncherPanel: NSPanel {
    var keyHandler: ((NSEvent) -> Bool)?
    /// Cmd+C vor dem Bearbeiten-Menü; false = normales Kopieren im Suchfeld.
    var copyHandler: (() -> Bool)?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, keyHandler?(event) == true { return }
        super.sendEvent(event)
    }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.type == .keyDown, event.keyCode == 8, event.modifierFlags.intersection([.command, .option, .control, .shift]) == [.command],
           copyHandler?() == true { return true }
        return super.performKeyEquivalent(with: event)
    }
}

/// Trägt ein fertig geladenes Icon vom Lade-Thread zum Hauptthread; danach fasst nur noch der Hauptthread es an.
private struct IconBox: @unchecked Sendable { let image: NSImage }

@MainActor
final class LauncherController: NSObject, NSTextFieldDelegate, NSWindowDelegate {
    private let engine: SearchEngine
    private let theme: Theme
    private let panel: LauncherPanel
    private let shadowView = PanelShadowView()
    private let glass = NSVisualEffectView()
    private let frameView = PanelFrameView()
    private let content = FlippedView()
    private let input = NSTextField()
    private let status = NSTextField(labelWithString: "")
    private let selection = SelectionView()
    /// Liste der Trefferzeilen (VoiceOver: Liste mit Zeilen), deckungsgleich mit `content`.
    private let list = FlippedView()
    private let updateLine: NoticeLineView
    private var rows: [ResultRowView] = []

    private var results: [SearchResult] = []
    private var selected = 0
    private var statusText: String?
    private var baseStatus: String?
    private var pendingConfirm: String?
    private var lastActionAt = Date.distantPast
    private var searchToken: SearchToken?
    private var generation = 0
    private var movedSelection = false
    var onHide: (() -> Void)?
    /// Offen: Leiste oder große Schrift sichtbar (ein bereitgelegtes Update wartet so lange).
    var isOpen: Bool { panel.isVisible || LargeTypeWindow.shared.isVisible }
    /// Etwas läuft noch, das ein Beenden (Update) abbrechen würde.
    var isBusy: Bool { runningWorkflow != nil || fetchingSecret || unlockBusy }
    private var previousApp: NSRunningApplication?
    /// Markierter Text der vorigen App (nur bei Workflows mit Eingabe „Markierter Text“), nur bis zum Schließen.
    private var selectedText: SelectionRead?
    private var anchor = NSPoint.zero // midX, Oberkante des Panels
    private var iconCache = LRUCache<String, NSImage>(capacity: 200)
    /// Icons, die gerade im Hintergrund geladen werden (Schlüssel wie im Cache).
    private var iconsLoading: Set<String> = []
    private static let iconQueue = DispatchQueue(label: "local.gibby.icons", qos: .userInitiated)
    private let favicons = FaviconLoader()
    private var lastIndex = Date.distantPast
    private var updateAvailable = false

    /// Aktionsliste (Universal Actions) eines Treffers. `apps`: zweite Ebene „Öffnen mit …“.
    /// `query`, `results`, `selected`: Zustand der Trefferliste für den Weg zurück.
    private struct ActionMode {
        let subject: ActionSubject
        let actions: [UniversalAction]
        var apps: [UniversalAction]?
        let query: String
        let results: [SearchResult]
        let selected: Int
        var shown: [UniversalAction] = []
    }
    private var actionMode: ActionMode?
    /// Gerade laufender Workflow: erneute Starts (doppeltes Enter, Auto-Repeat, Cmd+Ziffer) werden ignoriert.
    private var runningWorkflow: String?
    /// Meldung, die bei geschlossener Leiste kam: beim nächsten Öffnen einmal in der Statuszeile.
    private var pendingMessage: String?
    /// Entsperren (Bitwarden): sicheres Feld statt Suchfeld. `unlockBusy`: `bw unlock` läuft.
    private let secureInput = NSSecureTextField()
    /// Logo links in der Eingabezeile (Suchfeld und Entsperrfeld); fehlt es, bleibt der Abstand wie ohne Logo.
    private let logo = InputLogoView(logo: InputLogoView.load())
    private var unlocking: PasswordProviderID?
    private var unlockBusy = false
    /// Geheimnis wird gerade geholt: weitere Enter ignorieren.
    private var fetchingSecret = false
    /// Suchverlauf beim Blättern: Position (nil = nicht am Blättern), Einträge und die eigene Eingabe davor.
    private var historyIndex: Int?
    private var historyItems: [String] = []
    private var historyDraft = ""
    /// Prüfung nach dem Anzeigen (PanelHealth): Zähler je Öffnen/Schließen, damit späte Prüfungen verfallen;
    /// `raised`: Ebene in dieser Anzeige schon erhöht; `failed`: eine Prüfung dieser Anzeige schlug fehl.
    private var showSerial = 0
    private var healRaised = false
    private var healFailed = false
    private static let panelLog = Logger(subsystem: "local.gibby", category: "panel")
    private static let behavior: NSWindow.CollectionBehavior =
        [.canJoinAllSpaces, .canJoinAllApplications, .fullScreenAuxiliary, .ignoresCycle]
    /// Nur für den Moment des Zeigens: holt das Fenster sicher auf den aktiven Space (siehe `show`).
    private static let showBehavior: NSWindow.CollectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .ignoresCycle]
    /// Letzter Fehlschlag der Prüfung (Einstellungen > Info), Schlüssel in den Benutzer-Defaults.
    static let lastFailureAtKey = "panelHealth.lastFailureAt"
    static let lastFailureCauseKey = "panelHealth.lastFailureCause"

    init(engine: SearchEngine, theme: Theme) {
        self.engine = engine
        self.theme = theme
        panel = LauncherPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                              backing: .buffered, defer: true)
        updateLine = NoticeLineView(theme: theme, symbol: "arrow.down.circle.fill")
        super.init()
        setupPanel()
        reindex()
        NotificationCenter.default.addObserver(self, selector: #selector(updateStatusChanged),
                                               name: Updater.statusDidChange, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(updateStatusChanged),
                                               name: L10n.didChange, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(actionFailed(_:)),
                                               name: Actions.didFail, object: nil)
        updateStatusChanged()
    }

    /// Asynchron gescheiterte Aktion (AppleScript, pmset, IOKit, Workflow): Suchleiste mit Fehlermeldung zeigen.
    /// Wann sofort, regelt `ActionFailure.notice` (direkte Nutzeraktion immer, sonst nur kurz nach der Aktion).
    @objc private func actionFailed(_ note: Notification) {
        let info = note.userInfo
        guard let failure = info?["failure"] as? ActionFailure ?? (info?["message"] as? String).map(ActionFailure.text) else { return }
        let notice = failure.notice(direct: info?["direct"] as? Bool ?? false, panelVisible: panel.isVisible,
                                    sinceAction: Date().timeIntervalSince(lastActionAt),
                                    assistantSuppressed: SetupAssistant.suppressed)
        guard notice.showNow else { pendingMessage = notice.message; return }
        if !panel.isVisible { show() }
        pendingConfirm = nil
        present(notice)
    }

    /// Meldung in der Statuszeile; ein Hinweis-Treffer („Automation erlauben“) ersetzt die Trefferliste.
    private func present(_ notice: FailureNotice) {
        showStatus(notice.message)
        guard let hint = notice.hint, actionMode == nil, unlocking == nil else { return }
        searchToken?.cancel()
        generation += 1
        results = [SearchResult(item: hint, score: 1)]
        selected = 0
        movedSelection = false
        refresh()
    }

    /// Update-Zeile über der Trefferliste: „verfügbar“ (Klick öffnet Info) oder „bereit“ (Return installiert, Esc später).
    @objc private func updateStatusChanged() {
        let ready = Updater.shared.readyVersion
        if case .available = Updater.shared.status { updateAvailable = true } else { updateAvailable = ready != nil }
        updateLine.text = ready.map { L10n.t("app.launcher.updateReady", ["version": $0]) } ?? L10n.t("app.launcher.update")
        updateLine.toolTip = ready == nil ? nil : updateLine.text
        updateLine.isHidden = !updateAvailable
        if panel.isVisible { layoutPanel() }
    }

    // MARK: Aufbau

    private func setupPanel() {
        panel.isFloatingPanel = true
        panel.level = .screenSaver
        panel.collectionBehavior = Self.behavior
        panel.hidesOnDeactivate = false
        panel.isMovable = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.isReleasedWhenClosed = false
        panel.delegate = self
        panel.appearance = theme.nsAppearance
        panel.keyHandler = { [weak self] in self?.handleKey($0) ?? false }
        panel.copyHandler = { [weak self] in self?.copyDefinition() ?? false }

        shadowView.theme = theme
        frameView.theme = theme
        glass.material = theme.visualEffectMaterial
        glass.blendingMode = .behindWindow
        glass.state = .active
        glass.alphaValue = theme.materialOpacity
        glass.maskImage = Self.roundedMask(radius: theme.panelRadius)

        input.isBordered = false
        input.drawsBackground = false
        input.focusRingType = .none
        input.font = theme.font(theme.inputSize, .light)
        input.textColor = theme.textPrimary.color
        input.cell?.usesSingleLineMode = true
        input.cell?.isScrollable = true
        input.delegate = self
        input.setAccessibilityLabel(L10n.t("app.launcher.input"))
        // Gleicher Stil wie das Suchfeld, nur während des Entsperrens sichtbar
        secureInput.isBordered = false
        secureInput.drawsBackground = false
        secureInput.focusRingType = .none
        secureInput.font = input.font
        secureInput.textColor = input.textColor
        secureInput.cell?.usesSingleLineMode = true
        secureInput.cell?.isScrollable = true
        secureInput.isHidden = true

        status.font = theme.font(theme.statusSize)
        status.textColor = theme.statusText.color
        status.lineBreakMode = .byTruncatingTail
        status.isHidden = true

        selection.theme = theme
        selection.isHidden = true
        content.addSubview(selection)
        updateLine.isHidden = true
        updateLine.onClick = { [weak self] in
            _ = Actions.run(.openSettings(page: "info"))
            self?.hide(restoreFocus: false)
        }

        list.autoresizingMask = [.width, .height]
        list.setAccessibilityElement(true)
        list.setAccessibilityRole(.list)
        list.setAccessibilityLabel(L10n.t("app.launcher.results"))
        content.addSubview(list)
        for i in 0..<theme.rowCount {
            let row = ResultRowView(theme: theme)
            row.onClick = { [weak self] in self?.perform(i, reveal: false) }
            row.isHidden = true
            rows.append(row)
            list.addSubview(row)
        }
        content.addSubview(logo)
        content.addSubview(input)
        content.addSubview(secureInput)
        content.addSubview(status)
        content.addSubview(updateLine)

        let root = NSView()
        root.wantsLayer = true
        for v in [shadowView, glass, frameView, content] as [NSView] { root.addSubview(v) }
        panel.contentView = root
    }

    private static func roundedMask(radius r: CGFloat) -> NSImage {
        let edge = 2 * r + 1
        let img = NSImage(size: NSSize(width: edge, height: edge), flipped: false) { rect in
            NSColor.black.set()
            NSBezierPath(roundedRect: rect, xRadius: r, yRadius: r).fill()
            return true
        }
        img.capInsets = NSEdgeInsets(top: r, left: r, bottom: r, right: r)
        img.resizingMode = .stretch
        return img
    }

    // MARK: Öffnen / Schließen

    func toggle() { panel.isVisible ? hide(restoreFocus: true) : show() }

    /// Hotkey der Zwischenablage: Leiste im Verlaufsmodus (`clip `). Offen im Verlaufsmodus: schließen.
    func toggleClipboard() {
        let kw = ConfigStore.shared.config.clipboard.keyword
        guard !kw.isEmpty else { return }
        if panel.isVisible {
            guard !unlockBusy else { return }
            if unlocking == nil, input.stringValue.lowercased().hasPrefix(kw.lowercased() + " ") { hide(restoreFocus: true); return }
            // Aus dem Entsperren (Bitwarden) erst zurück ins Suchfeld
            if unlocking != nil { leaveUnlock(); showStatus(baseStatus) }
            complete(kw + " ")
        } else {
            show(query: kw + " ")
        }
    }

    /// `query`: Startinhalt des Suchfelds, z. B. `clip ` für den Verlaufsmodus.
    func show(query: String = "") {
        let front = NSWorkspace.shared.frontmostApplication
        previousApp = front?.processIdentifier == ProcessInfo.processInfo.processIdentifier ? nil : front
        // Vor dem Aktivieren der Leiste, solange die vorige App ihre Markierung noch zeigt
        if previousApp != nil { selectedText = SelectionReader.readIfNeeded(engine.workflows.items) }
        if Date().timeIntervalSince(lastIndex) > 60 { reindex() }
        leaveUnlock()
        input.stringValue = ""
        historyIndex = nil
        actionMode = nil
        input.placeholderAttributedString = nil
        searchToken?.cancel()
        generation += 1
        // Leeres Feld: Vorschläge (falls eingeschaltet) sofort, ohne Nachwachsen der Leiste
        results = query.isEmpty ? engine.search("", limit: theme.rowCount) : []
        selected = 0
        movedSelection = false
        clearConfirm()
        showStatus(pendingMessage ?? baseStatus)
        pendingMessage = nil
        computeAnchor()
        rows.forEach { $0.setHovered(false) }
        refresh()
        panel.alphaValue = 0
        // Löst macOS einen Vollbild-Space auf, hängt ein Fenster „auf allen Spaces“ danach nur noch am Schreibtisch und
        // bleibt auf älteren Vollbild-Spaces unsichtbar (gemessen 10.12.2026, macOS 27.2). Vor dem Zeigen gesetzt holt
        // `moveToActiveSpace` es auf den aktiven Space; danach wieder auf allen Spaces. Am sichtbaren Fenster wirkt es nicht.
        panel.collectionBehavior = Self.showBehavior
        panel.makeKeyAndOrderFront(nil)
        panel.orderFrontRegardless()
        panel.makeFirstResponder(input)
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(100)) { [weak self] in
            MainActor.assumeIsolated { self?.panel.collectionBehavior = Self.behavior }
        }
        if !query.isEmpty { complete(query) }
        animateIn()
        scheduleHealthChecks()
    }

    // MARK: Prüfung nach dem Anzeigen

    /// Nach 150 ms und 600 ms prüfen, ob die Leiste wirklich sichtbar ist; nur bei Fehlschlag eingreifen.
    private func scheduleHealthChecks() {
        showSerial += 1
        healRaised = false
        healFailed = false
        let serial = showSerial
        for ms in [150, 600] {
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(ms)) { [weak self] in
                MainActor.assumeIsolated { self?.checkHealth(serial: serial, after: ms) }
            }
        }
    }

    private func checkHealth(serial: Int, after ms: Int) {
        guard serial == showSerial else { return }   // inzwischen geschlossen oder neu geöffnet
        let m = shadowView.margin
        let target = targetScreen()
        let body = panel.frame.insetBy(dx: m, dy: m)
        let check = PanelHealth.Check(isVisible: panel.isVisible, onActiveSpace: panel.isOnActiveSpace,
                                      occlusionVisible: panel.occlusionState.contains(.visible), body: body,
                                      visible: target?.visibleFrame ?? body, coveredBy: coveringWindows(body),
                                      raised: healRaised)
        let decision = PanelHealth.decide(check)
        let line = PanelHealth.describe(check, level: panel.level.rawValue, after: ms)
        guard let cause = decision.cause else {
            if healFailed { Self.panelLog.notice("panel healed \(line, privacy: .public)") }
            return
        }
        healFailed = true
        Self.panelLog.error("panel check failed cause=\(cause.rawValue, privacy: .public) \(line, privacy: .public)")
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: Self.lastFailureAtKey)
        UserDefaults.standard.set(cause.rawValue, forKey: Self.lastFailureCauseKey)
        for step in decision.steps {
            switch step {
            case .fixFrame(let r):
                // Anker mitziehen, damit spätere Größenänderungen (Treffer) dort bleiben
                anchor = NSPoint(x: r.midX, y: r.maxY)
                panel.setFrame(r.insetBy(dx: -m, dy: -m), display: true)
                Self.panelLog.notice("panel step frame \(Int(r.minX), privacy: .public),\(Int(r.minY), privacy: .public),\(Int(r.width), privacy: .public),\(Int(r.height), privacy: .public)")
            case .raiseLevel:
                healRaised = true
                panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.assistiveTechHighWindow)))
                // Auf den aktiven Space holen (die Leiste kann an einem Vollbild-Space hängen), dann wieder auf allen Spaces
                panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .ignoresCycle]
                panel.orderFrontRegardless()
                panel.makeKey()
                panel.collectionBehavior = Self.behavior
                Self.panelLog.notice("panel step raise level=\(self.panel.level.rawValue, privacy: .public) space=\(self.panel.isOnActiveSpace ? 1 : 0, privacy: .public)")
            case .activate:
                NSApp.activate(ignoringOtherApps: true)
                panel.makeKeyAndOrderFront(nil)
                panel.makeFirstResponder(unlocking == nil ? input : secureInput)
                Self.panelLog.notice("panel step activate space=\(self.panel.isOnActiveSpace ? 1 : 0, privacy: .public)")
            }
        }
    }

    /// Bildschirm der Leiste: der mit dem Anker (beim Öffnen von der Maus gewählt), sonst Maus, sonst Hauptbildschirm.
    private func targetScreen() -> NSScreen? {
        let screens = NSScreen.screens, frames = screens.map(\.frame)
        let i = PanelHealth.screenIndex(containing: anchor, frames: frames)
            ?? PanelHealth.screenIndex(containing: NSEvent.mouseLocation, frames: frames)
        return i.map { screens[$0] } ?? NSScreen.main
    }

    /// Fremde Fenster gleicher Ebene, die vor der Leiste stehen und sie schneiden (CGWindowList, ohne Bildschirmaufnahme-Recht).
    private func coveringWindows(_ body: NSRect) -> Int {
        guard panel.windowNumber > 0,
              let list = CGWindowListCopyWindowInfo([.optionOnScreenAboveWindow], CGWindowID(panel.windowNumber))
                as? [[String: Any]] else { return 0 }
        let above = list.map { w -> PanelHealth.WindowInfo in
            let b = w[kCGWindowBounds as String] as? [String: Any] ?? [:]
            func d(_ k: String) -> Double { (b[k] as? NSNumber)?.doubleValue ?? 0 }
            return PanelHealth.WindowInfo(pid: (w[kCGWindowOwnerPID as String] as? NSNumber)?.intValue ?? 0,
                                          layer: (w[kCGWindowLayer as String] as? NSNumber)?.intValue ?? 0,
                                          bounds: CGRect(x: d("X"), y: d("Y"), width: d("Width"), height: d("Height")),
                                          alpha: (w[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1)
        }
        let primary = NSScreen.screens.first?.frame.height ?? 0
        return PanelHealth.covering(above, panel: PanelHealth.cgRect(body, primaryHeight: primary),
                                    layer: panel.level.rawValue, ownPID: Int(ProcessInfo.processInfo.processIdentifier))
    }

    /// Einblenden: Fade, dazu leichtes Scale (nicht bei „Bewegung reduzieren“).
    private func animateIn() {
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = Motion.fast
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = 1
        }
        guard !Motion.reduced, let root = panel.contentView, let layer = root.layer else { return }
        let c = CGPoint(x: root.bounds.midX, y: root.bounds.midY), k: CGFloat = 0.96
        var from = CATransform3DMakeTranslation(c.x, c.y, 0)
        from = CATransform3DScale(from, k, k, 1)
        from = CATransform3DTranslate(from, -c.x, -c.y, 0)
        let a = CABasicAnimation(keyPath: "transform")
        a.fromValue = NSValue(caTransform3D: from)
        a.toValue = NSValue(caTransform3D: CATransform3DIdentity)
        a.duration = Motion.fast
        a.timingFunction = CAMediaTimingFunction(name: .easeOut)
        layer.add(a, forKey: "gibby.scaleIn")
    }

    /// restoreFocus: vorherige App wieder nach vorn (Esc, Kopieren). Bei Öffnen übernimmt die Ziel-App.
    func hide(restoreFocus: Bool) {
        let prev = previousApp
        previousApp = nil
        selectedText = nil
        showSerial += 1   // ausstehende Prüfungen verfallen
        secureInput.stringValue = ""
        guard panel.isVisible else { return }
        searchToken?.cancel()
        panel.orderOut(nil)
        defer { onHide?() }
        if restoreFocus, let prev, NSWorkspace.shared.frontmostApplication != prev {
            prev.activate(options: [])
        }
    }

    func windowDidResignKey(_ notification: Notification) {
        if panel.isVisible { hide(restoreFocus: false) }
    }

    /// Statuszeile unten (z. B. Update-Hinweis). nil oder leer = versteckt.
    func setStatusLine(_ text: String?) {
        baseStatus = (text?.isEmpty ?? true) ? nil : text
        showStatus(pendingConfirm == nil ? baseStatus : statusText)
    }

    private func showStatus(_ text: String?) {
        let old = statusText
        statusText = (text?.isEmpty ?? true) ? nil : text
        // VoiceOver: Rückfrage, Fehler, „Passwort kopiert“ sofort ansagen
        if let t = statusText, t != old, panel.isVisible {
            NSAccessibility.post(element: status, notification: .announcementRequested, userInfo: [
                .announcement: t, .priority: NSAccessibilityPriorityLevel.high.rawValue])
        }
        status.stringValue = statusText ?? ""
        status.isHidden = statusText == nil
        if panel.isVisible { layoutPanel() }
    }

    private func reindex() {
        lastIndex = Date()
        let engine = self.engine
        DispatchQueue.global(qos: .userInitiated).async { engine.reindexApplications() }
    }

    // MARK: Suche und Anzeige

    func controlTextDidChange(_ obj: Notification) {
        clearConfirm()
        movedSelection = false
        historyIndex = nil
        if actionMode != nil { filterActions() } else { search() }
    }

    private func clearConfirm() {
        guard pendingConfirm != nil else { return }
        pendingConfirm = nil
        showStatus(baseStatus)
    }

    /// Lokale Treffer sofort, Datei-Treffer später. Die Auswahl bleibt auf ihrem Treffer, wenn der Nutzer sie bewegt hat.
    private func search() {
        leaveActions()
        searchToken?.cancel()
        generation += 1
        let gen = generation
        searchToken = engine.searchAsync(input.stringValue, limit: theme.rowCount) { [weak self] res in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.apply(res, generation: gen) } }
        }
    }

    private func apply(_ new: [SearchResult], generation gen: Int) {
        guard gen == generation else { return }
        let keep = movedSelection && results.indices.contains(selected) ? results[selected].item.id : nil
        results = Workflow.previewInputs(Array(new.prefix(theme.rowCount)), workflows: engine.workflows.items,
                                          clipboard: { NSPasteboard.general.string(forType: .string) }, selection: selectedText)
        selected = keep.flatMap { id in results.firstIndex { $0.item.id == id } } ?? 0
        if keep == nil { movedSelection = false }
        refresh()
    }

    /// Neue Treffer blenden weich ein; gleiche Treffer bleiben ruhig.
    private func refresh() {
        let fade = panel.isVisible
        for (i, row) in rows.enumerated() {
            guard i < results.count else { row.isHidden = true; row.itemID = nil; continue }
            let item = results[i].item
            let isNew = row.itemID != item.id
            row.itemID = item.id
            row.isHidden = false
            row.configure(title: item.title, subtitle: item.subtitle, icon: icon(for: item),
                          hint: i == selected ? "↩" : "⌘\(i + 1)", selected: i == selected)
            if fade, isNew {
                row.alphaValue = 0.3
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = Motion.fast
                    row.animator().alphaValue = 1
                }
            }
        }
        layoutPanel()
    }

    private func icon(for item: SearchItem) -> NSImage? {
        if let host = FaviconLoader.host(of: item) {
            if let img = favicons.cachedImage(host: host) { return img }
            // Nur konfigurierte Websuchen und Lesezeichen laden, nie getippte Adressen (Datenschutz)
            if item.kind != .url { favicons.load(host: host) { [weak self] in self?.refresh() } }
            return cached("s:globe") { NSImage(systemSymbolName: "globe", accessibilityDescription: nil) }
        }
        switch item.icon {
        case .file(let path):
            return fileIcon("f:" + path, path: path)
        case .symbol(let name):
            return cached("s:" + name) { NSImage(systemSymbolName: name, accessibilityDescription: nil) }
        case .terminal:
            let id = ConfigStore.shared.config.terminal
            return cached("t:" + id) {
                let ws = NSWorkspace.shared
                return (ws.urlForApplication(withBundleIdentifier: id) ?? ws.urlForApplication(withBundleIdentifier: "com.apple.Terminal"))
                    .map { ws.icon(forFile: $0.path) }
            }
        case .web:
            return cached("s:globe") { NSImage(systemSymbolName: "globe", accessibilityDescription: nil) }
        case .app(let id):
            return cached("a:" + id) {
                NSWorkspace.shared.urlForApplication(withBundleIdentifier: id).map { NSWorkspace.shared.icon(forFile: $0.path) }
                    ?? NSImage(systemSymbolName: "doc.on.clipboard", accessibilityDescription: nil)
            }
        case .password(let p):
            return cached("p:" + p.rawValue) {
                NSWorkspace.shared.urlForApplication(withBundleIdentifier: p.bundleID).map { NSWorkspace.shared.icon(forFile: $0.path) }
                    ?? NSImage(systemSymbolName: "key.fill", accessibilityDescription: nil)
            }
        case .thumbnail(let path):
            // Eigener, begrenzter Cache; bis zum Laden das Symbol
            return Thumbnails.shared.image(path, points: theme.iconSize) { [weak self] in self?.refresh() }
                ?? cached("s:photo") { NSImage(systemSymbolName: "photo", accessibilityDescription: nil) }
        }
    }

    /// Datei- und App-Icon abseits des Hauptthreads laden: der Icon-Dienst kann sekundenlang blockieren (gemessen
    /// 11.12.2026: 5 s). Bis es da ist, bleibt der Platz leer; danach zeichnet `refresh` die Zeile neu.
    private func fileIcon(_ key: String, path: String) -> NSImage? {
        if let hit = iconCache.value(for: key) { return hit }
        guard iconsLoading.insert(key).inserted else { return nil }
        Self.iconQueue.async {
            let box = IconBox(image: NSWorkspace.shared.icon(forFile: path))
            DispatchQueue.main.async {
                MainActor.assumeIsolated { [weak self] in
                    guard let self else { return }
                    self.iconsLoading.remove(key)
                    self.iconCache.set(box.image, for: key)
                    if self.panel.isVisible { self.refresh() }
                }
            }
        }
        return nil
    }

    private func cached(_ key: String, _ make: () -> NSImage?) -> NSImage? {
        if let hit = iconCache.value(for: key) { return hit }
        let img = make()
        if let img { iconCache.set(img, for: key) }
        return img
    }

    private func computeAnchor() {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        guard let vf = screen?.visibleFrame else { return }
        // Volle Höhe (alle Zeilen) mittig; Panel wächst von der Oberkante nach unten.
        let full = 2 * theme.panelPadding + theme.inputHeight + theme.listGap + CGFloat(theme.rowCount) * theme.rowHeight
        anchor = NSPoint(x: vf.midX, y: min(vf.maxY, vf.midY + full / 2))
    }

    private func layoutPanel() {
        let t = theme, n = results.count, m = shadowView.margin
        let noticeH = updateAvailable ? t.statusHeight : 0
        let listTop = t.panelPadding + t.inputHeight + noticeH + (n > 0 ? t.listGap : 0)
        var h = listTop + CGFloat(n) * t.rowHeight + t.panelPadding
        if statusText != nil { h += t.statusHeight }
        let w = t.panelWidth
        panel.setFrame(NSRect(x: anchor.x - w / 2 - m, y: anchor.y - h - m, width: w + 2 * m, height: h + 2 * m), display: false)

        let body = NSRect(x: m, y: m, width: w, height: h)
        shadowView.frame = NSRect(x: 0, y: 0, width: w + 2 * m, height: h + 2 * m)
        for v in [glass, frameView, content] as [NSView] { v.frame = body }

        let line = InputLayout.frames(panelWidth: Double(w), padding: Double(t.panelPadding), paddingX: Double(t.inputPaddingX),
                                      lineHeight: Double(t.inputHeight), fieldHeight: Double(input.intrinsicContentSize.height),
                                      iconSize: Double(t.inputIconSize), iconGap: Double(t.inputIconGap), hasIcon: logo.image != nil)
        func rect(_ r: InputLayout.Rect) -> NSRect { NSRect(x: r.x, y: r.y, width: r.width, height: r.height) }
        logo.frame = line.icon.map(rect) ?? .zero
        logo.isHidden = line.icon == nil
        input.frame = rect(line.field)
        secureInput.frame = input.frame
        updateLine.frame = NSRect(x: t.panelPadding + t.inputPaddingX, y: t.panelPadding + t.inputHeight,
                                  width: w - 2 * (t.panelPadding + t.inputPaddingX), height: noticeH)
        for (i, row) in rows.enumerated() {
            row.frame = NSRect(x: t.panelPadding, y: listTop + CGFloat(i) * t.rowHeight,
                               width: w - 2 * t.panelPadding, height: t.rowHeight)
        }
        placeSelection()
        let sh = status.intrinsicContentSize.height
        status.frame = NSRect(x: t.panelPadding + t.rowPaddingX, y: listTop + CGFloat(n) * t.rowHeight + (t.statusHeight - sh) / 2,
                              width: w - 2 * (t.panelPadding + t.rowPaddingX), height: sh)
        shadowView.needsDisplay = true
        frameView.needsDisplay = true
        panel.contentView?.needsDisplay = true
    }

    /// Auswahl-Hintergrund gleitet zur gewählten Zeile; beim ersten Erscheinen oder „Bewegung reduzieren“ springt er.
    private func placeSelection() {
        guard results.indices.contains(selected) else { selection.isHidden = true; return }
        let target = rows[selected].frame
        guard selection.frame != target else { selection.isHidden = false; return }
        if selection.isHidden || !panel.isVisible || Motion.reduced {
            selection.frame = target
            selection.isHidden = false
            return
        }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = Motion.fast
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            selection.animator().frame = target
        }
    }

    // MARK: Tasten und Aktionen

    private func handleKey(_ e: NSEvent) -> Bool {
        if unlocking != nil { return handleUnlockKey(e) }
        if let editor = panel.fieldEditor(false, for: input) as? NSTextView, editor.hasMarkedText() { return false }
        let flags = e.modifierFlags.intersection([.command, .option, .control, .shift])
        switch (e.keyCode, flags) {
        case (53, []) where pendingConfirm != nil: clearConfirm()                    // Esc: erst die Rückfrage verwerfen
        case (53, []) where actionMode != nil: closeActions()                        // Esc: zurück aus der Aktionsliste
        case (53, []): hide(restoreFocus: true)                                      // Esc
        case (124, [.command]):                                                      // Cmd+Pfeil-rechts: Aktionen
            if !openActions() { NSSound.beep() }
        case (124, []) where cursorAt(end: true):                                    // Pfeil-rechts am Ende der Eingabe
            return openActions()
        case (123, []) where actionMode != nil && cursorAt(end: false):             // Pfeil-links am Anfang: zurück
            closeActions()
        case (48, []) where actionMode != nil: break                                 // Tab: nichts
        case (48, []):                                                               // Tab: Vorschlag übernehmen
            guard results.indices.contains(selected) else { return false }
            let item = results[selected].item
            if let text = item.autocomplete { complete(text) }
            else if case .autocomplete = item.action { perform(selected, reveal: false) }
            else { return false }
        case (49, []) where movedSelection:                                          // Leertaste nach Pfeiltaste: Keyword übernehmen
            guard results.indices.contains(selected), let text = results[selected].item.autocomplete else { return false }
            complete(text.hasSuffix(" ") ? text : text + " ")
        case (126, []):                                                              // Up: erste Zeile -> Suchverlauf, sonst Auswahl
            if actionMode != nil || (historyIndex == nil && selected != 0) || !browseHistory(1) { moveSelection(-1) }
        case (125, []):                                                              // Down: im Verlauf zurück, sonst Auswahl
            if actionMode == nil, historyIndex != nil { browseHistory(-1) } else { moveSelection(1) }
        case (37, [.command]):                                                       // Cmd+L: große Schrift
            showLarge()
        case (36, []) where !e.isARepeat && returnInstallsUpdate,                    // Enter: bereites Update installieren
             (76, []) where !e.isARepeat && returnInstallsUpdate:
            Updater.shared.approve()
            hide(restoreFocus: true)
        case (36, []), (76, []):                                                     // Enter
            if e.isARepeat, pendingConfirm != nil { break }                          // Auto-Repeat bestätigt nie
            perform(selected, reveal: false)
        case (36, [.command]), (76, [.command]): perform(selected, reveal: true)     // Cmd+Enter
        case (51, [.command]):                                                       // Cmd+Backspace: Verlaufseintrag löschen
            guard results.indices.contains(selected), case .clipboard(let id) = results[selected].item.action else { return false }
            engine.clipboard.remove(id: id)
            movedSelection = false
            search()
            let done = L10n.t("app.clip.deleted")
            showStatus(done)
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                guard let self, self.statusText == done else { return }
                self.showStatus(self.baseStatus)
            }
        default:
            guard flags == [.command], let d = Self.digitKeyCodes.firstIndex(of: e.keyCode) else { return false }
            if e.isARepeat, pendingConfirm != nil { break }                          // Auto-Repeat bestätigt nie
            if results.indices.contains(d), selected != d {                          // Prompt und Enter meinen dasselbe Item
                selected = d
                refresh()
            }
            perform(d, reveal: false)                                                // Cmd+1..9
        }
        return true
    }

    /// Return meint das bereite Update: leere Eingabe, keine Pfeiltasten-Auswahl, keine Aktionsliste oder Rückfrage.
    private var returnInstallsUpdate: Bool {
        UpdatePolicy.returnInstalls(ready: Updater.shared.readyVersion != nil, queryEmpty: input.stringValue.isEmpty,
                                    browsing: movedSelection || actionMode != nil || pendingConfirm != nil || historyIndex != nil)
    }

    /// Suchverlauf: `step` 1 = ältere Eingabe, -1 = neuere; hinter der neuesten steht wieder die eigene Eingabe.
    /// false = nichts zu blättern (kein Verlauf), die Taste wirkt dann wie bisher.
    @discardableResult
    private func browseHistory(_ step: Int) -> Bool {
        if historyIndex == nil {
            guard step > 0 else { return false }
            historyDraft = input.stringValue
            historyItems = engine.historyEntries().filter { $0 != historyDraft }
        }
        let next = (historyIndex ?? -1) + step
        guard next < historyItems.count else { return historyIndex != nil }
        complete(next < 0 ? historyDraft : historyItems[next])
        historyIndex = next < 0 ? nil : next
        return true
    }

    /// Ausgeführte Eingabe in den Suchverlauf (Regeln und Ausnahmen in `SearchEngine.recordHistory`).
    private func remember(_ query: String, _ item: SearchItem) {
        engine.recordHistory(query, item: item, pasteboard: NSPasteboard.general.string(forType: .string))
    }

    /// Cmd+L: Text des gewählten Treffers (in der Aktionsliste: des Objekts) groß. Die Leiste schließt,
    /// danach ist die vorige App wieder vorn. Kein Text (Passwort, Funktion aus): Signalton.
    private func showLarge() {
        let item: SearchItem? = if let m = actionMode { m.results[m.selected].item }
            else { results.indices.contains(selected) ? results[selected].item : nil }
        guard let item, let text = engine.largeText(for: item) else { NSSound.beep(); return }
        showLarge(text)
    }

    /// `onHide` erst, wenn auch die große Schrift zu ist.
    private func showLarge(_ text: String) {
        let prev = previousApp
        let screen = panel.screen
        let closed = onHide
        clearConfirm()
        onHide = nil
        hide(restoreFocus: false)
        onHide = closed
        let theme = self.theme
        LargeTypeWindow.shared.show(text, on: screen, font: { theme.font($0, .medium) }) { [weak self] in
            if let prev, NSWorkspace.shared.frontmostApplication != prev { prev.activate(options: []) }
            self?.onHide?()
        }
    }

    /// Cmd+C ohne markierten Text im Feld: Definition des gewählten Wörterbuch-Treffers kopieren.
    private func copyDefinition() -> Bool {
        guard unlocking == nil, actionMode == nil, results.indices.contains(selected) else { return false }
        let item = results[selected].item
        guard item.kind == .dictionary, case .openURL = item.action else { return false }
        if let editor = panel.fieldEditor(false, for: input) as? NSTextView, editor.selectedRange().length > 0 { return false }
        lastActionAt = Date()
        finish(Actions.run(.copyText(item.argument)))
        return true
    }

    /// kVK_ANSI_1 ... kVK_ANSI_9 (positionsbasiert, layoutunabhängig).
    private static let digitKeyCodes: [UInt16] = [18, 19, 20, 21, 23, 22, 26, 28, 25]

    private func moveSelection(_ delta: Int) {
        guard !results.isEmpty else { return }
        selected = (selected + delta + results.count) % results.count
        movedSelection = true
        clearConfirm()
        refresh()
        // VoiceOver: neue Auswahl ansagen (Fokus bleibt im Suchfeld)
        let item = results[selected].item
        NSAccessibility.post(element: list, notification: .selectedChildrenChanged)
        NSAccessibility.post(element: list, notification: .announcementRequested, userInfo: [
            .announcement: item.subtitle.isEmpty ? item.title : item.title + ", " + item.subtitle,
            .priority: NSAccessibilityPriorityLevel.medium.rawValue])
    }

    private func recordIfFile(_ item: SearchItem) {
        switch item.action {
        case .openApp, .openFile, .revealFile: engine.recordSelection(query: input.stringValue, itemID: item.id)
        default: break
        }
    }

    private func perform(_ index: Int, reveal: Bool) {
        guard results.indices.contains(index) else { NSSound.beep(); return }
        if actionMode != nil { performAction(index); return }
        let item = results[index].item
        let query = input.stringValue
        // Verlauf und Snippets: in die Zwischenablage, Leiste zu, in die vorige App einfügen (Cmd+Enter: nur kopieren)
        switch item.action {
        case .snippet(let id) where Paster.hasWorkflows(item.action):
            // `{workflow:…}`: Workflows laufen erst, dann wie unten. Fehler: Statuszeile, nichts eingefügt.
            guard runningWorkflow == nil else { return }
            runningWorkflow = "snippet:" + id
            clearConfirm()
            lastActionAt = Date()
            remember(query, item)
            let target = previousApp
            showStatus(L10n.t("app.workflow.running", ["name": item.title]))
            Paster.putSnippet(id, workflows: engine.workflows) { [weak self] result in
                guard let self else { return }
                self.runningWorkflow = nil
                switch result {
                case .failure(let f):
                    if f.message.isEmpty { NSSound.beep() } else { self.report(f.message) }
                case .success(let left):
                    guard self.panel.isVisible else { return }
                    self.hide(restoreFocus: true)
                    if !reveal { Paster.paste(into: target, left: left) }
                }
            }
            return
        case .clipboard, .snippet:
            guard let left = Paster.put(item.action, store: engine.clipboard) else { NSSound.beep(); return }
            remember(query, item)
            let target = previousApp
            hide(restoreFocus: true)
            if !reveal { Paster.paste(into: target, left: left) }
            return
        case .workflow(let id, let argument):
            guard let w = engine.workflows.item(id: id) else { NSSound.beep(); return }
            clearConfirm()
            // Eingabe laut Workflow: Text nach dem Keyword, Zwischenablage, Markierung oder keine. Fehlt sie: Hinweis.
            let clip = w.input == .clipboard ? NSPasteboard.general.string(forType: .string) : nil
            switch w.resolveInput(query: argument, clipboard: clip, selection: selectedText) {
            case .failure(let problem): showStatus(problem.message)
            case .success(let value):
                remember(query, item)
                runWorkflow(w, argument: value, query: argument)
            }
            return
        case .workflowItem(let id, let arg):
            guard let w = engine.workflows.item(id: id) else { NSSound.beep(); return }
            clearConfirm()
            lastActionAt = Date()
            remember(query, item)
            deliver(arg, to: w.itemOutput, name: w.name, target: previousApp)
            return
        case .password(let p, let id):
            // Enter: Passwort, Cmd+Enter: Benutzername. Nur kopieren, nie einfügen.
            clearConfirm()
            copySecret(reveal ? .username : .password, provider: p, id: id)
            return
        case .passwordUnlock(let p):
            clearConfirm()
            enterUnlock(p)
            return
        default: break
        }
        if reveal {
            guard Actions.reveal(item.action) else { NSSound.beep(); return }
            remember(query, item)
            recordIfFile(item)
            hide(restoreFocus: false)
            return
        }
        if item.confirm, pendingConfirm != item.id {
            pendingConfirm = item.id
            showStatus(L10n.t("app.launcher.confirm", ["title": item.title]))
            return
        }
        clearConfirm()
        lastActionAt = Date()
        if case .autocomplete = item.action {} else { remember(query, item) }
        finish(Actions.run(item.action), item: item)
    }

    private func finish(_ outcome: ActionOutcome, item: SearchItem? = nil) {
        switch outcome {
        case .close(let restore):
            if let item { recordIfFile(item) }
            hide(restoreFocus: restore)
        case .autocomplete(let text):
            complete(text)
        case .failed(let failure):
            present(failure.notice(direct: true, panelVisible: true, sinceAction: 0, assistantSuppressed: SetupAssistant.suppressed))
        }
    }

    /// Cursor ohne Auswahl am Ende (oder Anfang) des Suchfelds.
    private func cursorAt(end: Bool) -> Bool {
        guard let editor = panel.fieldEditor(false, for: input) as? NSTextView else { return false }
        let r = editor.selectedRange()
        return r.length == 0 && r.location == (end ? (input.stringValue as NSString).length : 0)
    }

    // MARK: Workflows

    /// Skript im Hintergrund, die Leiste bleibt bis zum Ergebnis offen. Fehler (stderr, Zeitlimit) in der Statuszeile.
    /// `query`: Text nach dem Keyword (Schlüssel der Ergebnisliste), wenn `argument` aus Zwischenablage oder Markierung kommt.
    private func runWorkflow(_ w: Workflow, argument: String?, query: String? = nil) {
        guard runningWorkflow == nil else { return }
        runningWorkflow = w.id
        lastActionAt = Date()
        let target = previousApp
        let folder = engine.workflows.folder(id: w.id)
        showStatus(L10n.t("app.workflow.running", ["name": w.name]))
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let run = WorkflowRunner.run(w, argument: argument, in: folder)
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.workflowFinished(w, argument: query ?? argument, run: run, target: target) }
            }
        }
    }

    private func workflowFinished(_ w: Workflow, argument: String?, run: WorkflowRun, target: NSRunningApplication?) {
        runningWorkflow = nil
        if panel.isVisible, pendingConfirm == nil { showStatus(baseStatus) }
        if let text = run.failureText(w) { report(text); return }
        guard run.status == .ok else { return }
        if w.output.showsRows {
            // Gleiche Eingabe zeigt jetzt die Einträge bzw. Abschnitte. Aus der Aktionsliste: Eingabe auf `<keyword> <Objekt>` setzen.
            let rest = (argument ?? "").trimmingCharacters(in: .whitespaces)
            engine.cacheWorkflowList(w, query: rest, run: run)
            guard panel.isVisible else { return }
            if actionMode != nil { complete(w.keyword + " " + rest) } else { search() }
            return
        }
        deliver(run.output, to: w.output, name: w.name, target: target)
    }

    /// Ausgabe an ihr Ziel. Mitteilung ohne Erlaubnis: Text in der Statuszeile.
    private func deliver(_ text: String, to output: WorkflowOutput, name: String, target: NSRunningApplication?) {
        switch output {
        case .none, .list, .sections:
            hide(restoreFocus: true)
        case .clipboard, .paste, .replace:
            guard !text.isEmpty else { report(L10n.t("app.workflow.noOutput", ["name": name])); return }
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.setString(text, forType: .string)
            hide(restoreFocus: true)
            // Ersetzen: Einfügen in die vorige App, deren Markierung dabei ersetzt wird
            if output != .clipboard { Paster.paste(into: target, left: 0) }
        case .notification:
            Notifier.post(title: name, body: text) { [weak self] ok in
                MainActor.assumeIsolated {
                    if ok { self?.hide(restoreFocus: true) } else { self?.report(text.isEmpty ? name : name + ": " + text) }
                }
            }
        }
    }

    /// Text in der Statuszeile; ist die Leiste schon zu, öffnet `actionFailed` sie kurz nach der Aktion wieder.
    private func report(_ text: String) {
        NotificationCenter.default.post(name: Actions.didFail, object: nil, userInfo: ["message": text])
    }

    // MARK: Universal Actions

    /// Aktionsliste für den gewählten Treffer; in der Liste öffnet es „Öffnen mit …“. false = nichts zu öffnen.
    private func openActions() -> Bool {
        if let m = actionMode {
            guard m.apps == nil, m.shown.indices.contains(selected), m.shown[selected].kind == .openWith else { return false }
            showApps()
            return true
        }
        guard ConfigStore.shared.config.isEnabled(feature: "actions"), results.indices.contains(selected),
              let found = engine.actionList(for: results[selected].item) else { return false }
        searchToken?.cancel()
        generation += 1
        clearConfirm()
        actionMode = ActionMode(subject: found.subject, actions: found.actions, query: input.stringValue, results: results,
                                selected: selected)
        setFilter(L10n.t("app.actions.placeholder", ["title": results[selected].item.title]))
        return true
    }

    /// Leeres Filterfeld mit Platzhalter, Liste neu filtern.
    private func setFilter(_ placeholder: String) {
        input.stringValue = ""
        input.placeholderAttributedString = NSAttributedString(string: placeholder, attributes: [
            .font: input.font ?? theme.font(theme.inputSize, .light), .foregroundColor: theme.textSecondary.color,
        ])
        filterActions()
    }

    private func filterActions() {
        guard var m = actionMode else { return }
        m.shown = UniversalActions.filter(m.apps ?? m.actions, input.stringValue)
        actionMode = m
        results = m.shown.map { a in
            let icon: ItemIcon = if case .openWithApp(let path) = a.kind { .file(path: path) } else { .symbol(a.symbol) }
            let item = SearchItem(id: "action:" + a.id, kind: .keyword, title: a.title, subtitle: m.subject.display, path: nil,
                                  argument: "", action: .autocomplete(""), icon: icon, confirm: a.confirm)
            return SearchResult(item: item, score: 0)
        }
        selected = 0
        movedSelection = false
        refresh()
    }

    /// Aktionsliste ohne Rückweg verlassen (neue Eingabe von außen, z. B. Zwischenablage-Hotkey).
    private func leaveActions() {
        guard actionMode != nil else { return }
        actionMode = nil
        input.placeholderAttributedString = nil
    }

    /// Eine Ebene zurück: von „Öffnen mit …“ zu den Aktionen, von dort zur Trefferliste (Eingabe und Auswahl wie vorher).
    private func closeActions() {
        guard let m = actionMode else { return }
        clearConfirm()
        if m.apps != nil {
            actionMode?.apps = nil
            setFilter(L10n.t("app.actions.placeholder", ["title": m.results[m.selected].item.title]))
            return
        }
        actionMode = nil
        input.placeholderAttributedString = nil
        input.stringValue = m.query
        (panel.fieldEditor(false, for: input) as? NSTextView)?.setSelectedRange(NSRange(location: (m.query as NSString).length, length: 0))
        results = m.results
        selected = m.selected
        movedSelection = m.selected != 0
        refresh()
    }

    /// Apps, die die Datei öffnen können; Standard-App zuerst.
    private func showApps() {
        guard let m = actionMode, case .file(let path) = m.subject else { return }
        let url = URL(fileURLWithPath: path)
        let standard = NSWorkspace.shared.urlForApplication(toOpen: url)
        var seen = Set<String>()
        let apps = NSWorkspace.shared.urlsForApplications(toOpen: url).filter { seen.insert($0.path).inserted }
            .sorted { a, b in
                if (a == standard) != (b == standard) { return a == standard }
                return a.lastPathComponent.localizedStandardCompare(b.lastPathComponent) == .orderedAscending
            }
        actionMode?.apps = apps.map { app in
            let name = AppScanner.displayName(atPath: app.path)
            return UniversalAction(kind: .openWithApp(app.path), title: name, symbol: "app")
        }
        setFilter(L10n.t("action.openWith"))
    }

    private func performAction(_ index: Int) {
        guard let m = actionMode, m.shown.indices.contains(index) else { NSSound.beep(); return }
        let a = m.shown[index], item = results[index].item
        if a.confirm, pendingConfirm != item.id {
            pendingConfirm = item.id
            showStatus(L10n.t("app.launcher.confirm", ["title": a.title]))
            return
        }
        clearConfirm()
        lastActionAt = Date()
        let value = m.subject.value
        switch a.kind {
        case .openWith, .largeType: break
        default: remember(m.query, m.results[m.selected].item)
        }
        switch a.kind {
        case .open: finish(Actions.run(.openFile(path: value)))
        case .openWith: showApps()
        case .openWithApp(let app):
            Actions.open(URL(fileURLWithPath: value), with: URL(fileURLWithPath: app), name: "openWith",
                         failure: .text(L10n.t("app.action.openFailed")))
            hide(restoreFocus: false)
        case .reveal: finish(Actions.run(.revealFile(path: value)))
        case .copyPath, .copy, .copyURL: finish(Actions.run(.copyText(value)))
        case .quickLook:
            hide(restoreFocus: false)
            QuickLook.shared.show(value)
        case .trash:
            guard (try? FileManager.default.trashItem(at: URL(fileURLWithPath: value), resultingItemURL: nil)) != nil else {
                showStatus(L10n.t("app.actions.trashFailed"))
                return
            }
            hide(restoreFocus: true)
        case .paste: deliver(value, to: .paste, name: "", target: previousApp)
        case .webSearch(let url), .link(let url): finish(Actions.run(.openURL(url)))
        case .copyValue(let text): finish(Actions.run(.copyText(text)))
        case .openURL: finish(Actions.run(.openURL(value)))
        case .uppercase: finish(Actions.run(.copyText(value.uppercased(with: Locale.current))))
        case .lowercase: finish(Actions.run(.copyText(value.lowercased(with: Locale.current))))
        case .saveSnippet:
            let name = Snippet.preview(value, max: 40)
            ConfigStore.shared.update { $0.snippets.items.append(Snippet(name: name, text: value)) }
            closeActions()
            closeActions()
            showStatus(L10n.t("app.actions.snippetSaved", ["name": name]))
        case .workflow(let id):
            guard let w = engine.workflows.item(id: id) else { NSSound.beep(); return }
            runWorkflow(w, argument: value)
        case .passwordCopy(let field):
            guard case .password(let i) = m.subject else { NSSound.beep(); return }
            copySecret(field, provider: i.provider, id: i.id)
        case .largeType(let text): showLarge(text)
        }
    }

    // MARK: Passwörter

    /// Holt das Feld im Hintergrund (CLI, ggf. Touch ID im Passwort-Manager) und kopiert es verborgen.
    /// Danach kurz der Hinweis, dann schließt die Leiste. Fehler in der Statuszeile.
    private func copySecret(_ field: PasswordField, provider p: PasswordProviderID, id: String) {
        guard !fetchingSecret else { return }
        fetchingSecret = true
        lastActionAt = Date()
        let gen = generation
        let engine = self.engine
        showStatus(L10n.t("app.pass.fetching", ["name": p.title]))
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let r = engine.passwordValue(field, provider: p, id: id)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.fetchingSecret = false
                    switch r {
                    case .success(let value):
                        let seconds = max(1, ConfigStore.shared.config.passwords.clearSeconds)
                        SecretPasteboard.copy(value, provider: p, clearAfter: seconds)
                        guard self.panel.isVisible else { return }
                        self.showStatus(L10n.t("app.pass.copied." + field.rawValue, ["seconds": String(seconds)]))
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                            MainActor.assumeIsolated {
                                guard let self, self.panel.isVisible, self.generation == gen else { return }
                                self.showStatus(self.baseStatus)
                                self.hide(restoreFocus: true)
                            }
                        }
                    case .failure(let e):
                        if e == .locked, self.panel.isVisible, self.actionMode == nil { self.search() }
                        self.report(e.text)
                    }
                }
            }
        }
    }

    /// Sicheres Feld statt Suchfeld, keine Trefferliste. Enter entsperrt, Esc zurück.
    private func enterUnlock(_ p: PasswordProviderID) {
        leaveActions()
        searchToken?.cancel()
        generation += 1
        unlocking = p
        secureInput.stringValue = ""
        secureInput.placeholderAttributedString = NSAttributedString(string: L10n.t("app.pass.unlockPrompt", ["name": p.title]), attributes: [
            .font: input.font ?? theme.font(theme.inputSize, .light), .foregroundColor: theme.textSecondary.color,
        ])
        input.isHidden = true
        secureInput.isHidden = false
        results = []
        selected = 0
        refresh()
        panel.makeFirstResponder(secureInput)
    }

    private func leaveUnlock() {
        guard unlocking != nil else { return }
        unlocking = nil
        secureInput.stringValue = ""
        secureInput.isHidden = true
        input.isHidden = false
        if panel.isVisible { panel.makeFirstResponder(input) }
    }

    private func handleUnlockKey(_ e: NSEvent) -> Bool {
        let flags = e.modifierFlags.intersection([.command, .option, .control, .shift])
        switch (e.keyCode, flags) {
        case (53, []):                                   // Esc: zurück zur Liste
            guard !unlockBusy else { return true }
            leaveUnlock()
            showStatus(baseStatus)
            search()
        case (36, []), (76, []):                         // Enter: entsperren
            if !e.isARepeat { submitUnlock() }
        case (48, _): break                              // Tab: Fokus bleibt im Feld
        default: return false
        }
        return true
    }

    /// Master-Passwort sofort aus dem Feld nehmen und nur an `bw unlock` (stdin-Pipe) geben.
    private func submitUnlock() {
        guard let p = unlocking, !unlockBusy else { return }
        let secret = secureInput.stringValue
        secureInput.stringValue = ""
        guard !secret.isEmpty else { return }
        unlockBusy = true
        lastActionAt = Date()
        showStatus(L10n.t("app.pass.unlocking", ["name": p.title]))
        let engine = self.engine
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let r = engine.unlockPasswords(p, secret: secret)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.unlockBusy = false
                    switch r {
                    case .success:
                        self.leaveUnlock()
                        self.showStatus(self.baseStatus)
                        guard self.panel.isVisible else { return }
                        self.complete(ConfigStore.shared.config.passwords.keyword + " ")
                    case .failure(let e):
                        if self.panel.isVisible, self.unlocking != nil { self.showStatus(e.text) } else { self.report(e.text) }
                    }
                }
            }
        }
    }

    /// Setzt das Suchfeld auf `text` (Cursor ans Ende) und sucht neu.
    private func complete(_ text: String) {
        leaveActions()
        historyIndex = nil
        input.stringValue = text
        (panel.fieldEditor(false, for: input) as? NSTextView)?.setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
        movedSelection = false
        search()
    }
}
