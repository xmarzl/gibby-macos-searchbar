import AppKit
import GibbyCore

/// Gemeinsame Bausteine der Einstellungen: Stil, Bindung an ConfigStore, gruppiertes Formular, Filter.

@MainActor
protocol SettingsPageController: NSViewController {
    /// Blendet nicht passende Einträge aus. Rückgabe: mindestens ein Treffer.
    func filter(_ query: String) -> Bool
    /// Liest die Werte neu aus dem ConfigStore.
    func refresh()
}

/// Suche ohne Groß/Klein und Akzente, alle Wörter müssen vorkommen.
func settingsMatches(_ text: String, _ query: String) -> Bool {
    let words = query.split(whereSeparator: \.isWhitespace)
    return words.allSatisfy { text.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
}

// MARK: Stil

@MainActor
enum SettingsStyle {
    static let rowHeight: CGFloat = 40
    static let inset: CGFloat = 12

    /// Fläche einer Gruppe wie in den macOS-Systemeinstellungen.
    static var radius: CGFloat { GStyle.radius + 2 }

    /// Fläche einer Gruppe in Theme-Farben.
    static var groupFill: NSColor { GStyle.surface }
    static var groupBorder: NSColor { GStyle.alpha(GStyle.text, 0.08) }
    static var hoverFill: NSColor { GStyle.hover }

    static let favicons = FaviconLoader()

    static var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    /// Animiert Änderungen über `animator()` bzw. implizite Layer-Animation. Ohne Bewegung: sofort.
    static func animate(_ duration: TimeInterval = 0.15, _ changes: @escaping () -> Void) {
        guard !reduceMotion else { changes(); return }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = duration
            ctx.allowsImplicitAnimation = true
            ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            changes()
        }
    }

    /// Weicher Übergang beim Austausch des Inhalts von `view`.
    static func crossfade(_ view: NSView, duration: TimeInterval = 0.18) {
        guard !reduceMotion else { return }
        view.wantsLayer = true
        let t = CATransition()
        t.type = .fade
        t.duration = duration
        t.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        view.layer?.add(t, forKey: "crossfade")
    }

    static func symbol(_ name: String, size: CGFloat, weight: NSFont.Weight = .regular) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: size, weight: weight))
    }

    /// Farbiges Icon wie in den Systemeinstellungen: weißes Symbol auf abgerundetem Quadrat mit Verlauf.
    static func badge(_ name: String, _ color: NSColor, size: CGFloat) -> NSImage {
        let image = NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            let path = NSBezierPath(roundedRect: rect, xRadius: size * 0.23, yRadius: size * 0.23)
            let top = color.blended(withFraction: 0.22, of: .white) ?? color
            NSGradient(starting: top, ending: color)?.draw(in: path, angle: -90)
            if let sym = symbol(name, size: size * 0.54, weight: .semibold)?
                .withSymbolConfiguration(.init(hierarchicalColor: .white)) {
                let s = sym.size
                sym.draw(in: NSRect(x: (rect.width - s.width) / 2, y: (rect.height - s.height) / 2,
                                    width: s.width, height: s.height))
            }
            return true
        }
        return image
    }

    /// Icon einer App per Bundle-ID, sonst nil.
    static func appIcon(_ bundleID: String) -> NSImage? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID).map {
            NSWorkspace.shared.icon(forFile: $0.path)
        }
    }

    static func label(_ text: String, size: CGFloat = 13, weight: NSFont.Weight = .regular,
                      color: NSColor? = nil) -> NSTextField {
        let l = NSTextField(labelWithString: text)
        l.font = .systemFont(ofSize: size, weight: weight)
        l.textColor = color ?? GStyle.text
        l.lineBreakMode = .byTruncatingTail
        l.maximumNumberOfLines = 1
        l.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return l
    }

    static func imageView(_ image: NSImage?, size: CGFloat) -> NSImageView {
        let v = NSImageView(image: image ?? NSImage())
        v.imageScaling = .scaleProportionallyUpOrDown
        v.translatesAutoresizingMaskIntoConstraints = false
        v.widthAnchor.constraint(equalToConstant: size).isActive = true
        v.heightAnchor.constraint(equalToConstant: size).isActive = true
        return v
    }
}

// MARK: Bindung

/// Textfeld-Delegate: übernimmt den Wert erst am Ende der Eingabe (Enter, Tab, Klick daneben, Fenster zu,
/// Seitenwechsel). Pro Zeichen zu speichern würde die Seite neu aufbauen und die Eingabe abbrechen.
@MainActor
final class ClosureTarget: NSObject, NSTextFieldDelegate {
    private let block: () -> Void
    init(_ block: @escaping () -> Void) { self.block = block }
    func controlTextDidEndEditing(_ obj: Notification) { block() }
}

/// Laufende Texteingabe in `view` beenden, damit der Wert übernommen wird (vor Seitenwechsel, Schließen).
@MainActor
func settingsEndEditing(in view: NSView) {
    guard let window = view.window, let editor = window.firstResponder as? NSTextView, editor.isFieldEditor,
          let field = editor.delegate as? NSView, field.isDescendant(of: view) else { return }
    window.makeFirstResponder(nil)
}

/// Verbindet Controls mit dem ConfigStore. Schalter speichern sofort, Textfelder am Ende der Eingabe.
@MainActor
final class SettingsBinder {
    private var refreshers: [() -> Void] = []
    private var targets: [NSObject] = []

    func refresh() { refreshers.forEach { $0() } }

    func reset() {
        refreshers.removeAll()
        targets.removeAll()
    }

    func retain(_ object: NSObject) { targets.append(object) }

    private func target(_ block: @escaping () -> Void) -> ClosureTarget {
        let t = ClosureTarget(block)
        targets.append(t)
        return t
    }

    func bind(_ refresh: @escaping () -> Void) {
        refreshers.append(refresh)
        refresh()
    }

    func toggle(_ get: @escaping (GibbyConfig) -> Bool,
                _ set: @escaping (inout GibbyConfig, Bool) -> Void) -> GSwitch {
        let control = GSwitch(get(ConfigStore.shared.config))
        control.onAction = { [weak control] in
            guard let on = control?.isOn else { return }
            ConfigStore.shared.update { set(&$0, on) }
        }
        bind { [weak control] in control?.isOn = get(ConfigStore.shared.config) }
        return control
    }

    func toggle(_ kp: WritableKeyPath<GibbyConfig, Bool>) -> GSwitch {
        toggle({ $0[keyPath: kp] }, { $0[keyPath: kp] = $1 })
    }

    /// Klickbares Wort: grün = an, rot = aus.
    func word(_ title: String, _ get: @escaping (GibbyConfig) -> Bool,
              _ set: @escaping (inout GibbyConfig, Bool) -> Void) -> GToggleWord {
        let control = GToggleWord(title, on: get(ConfigStore.shared.config))
        control.onAction = { [weak control] in
            guard let on = control?.isOn else { return }
            ConfigStore.shared.update { set(&$0, on) }
        }
        bind { [weak control] in control?.isOn = get(ConfigStore.shared.config) }
        return control
    }

    func text(width: CGFloat = 220, mono: Bool = false, _ get: @escaping (GibbyConfig) -> String,
              _ set: @escaping (inout GibbyConfig, String) -> Void) -> GTextField {
        let field = GTextField(mono: mono)
        field.widthAnchor.constraint(equalToConstant: width).isActive = true
        let t = target { [weak field] in
            guard let field else { return }
            let value = field.stringValue
            guard value != get(ConfigStore.shared.config) else { return }
            ConfigStore.shared.update { set(&$0, value) }
        }
        field.delegate = t
        bind { [weak field] in
            guard let field, field.currentEditor() == nil else { return }
            field.stringValue = get(ConfigStore.shared.config)
        }
        return field
    }

    func text(width: CGFloat = 220, mono: Bool = false, _ kp: WritableKeyPath<GibbyConfig, String>) -> GTextField {
        text(width: width, mono: mono, { $0[keyPath: kp] }, { $0[keyPath: kp] = $1 })
    }

    /// Zahl mit Feld und „− +“.
    func number(_ range: ClosedRange<Int>, _ get: @escaping (GibbyConfig) -> Int,
                _ set: @escaping (inout GibbyConfig, Int) -> Void) -> NSView {
        let field = GTextField()
        field.alignment = .right
        field.widthAnchor.constraint(equalToConstant: 60).isActive = true
        func store(_ v: Int) {
            let value = min(range.upperBound, max(range.lowerBound, v))
            guard value != get(ConfigStore.shared.config) else { return }
            ConfigStore.shared.update { set(&$0, value) }
        }
        // Ungültige Eingabe: alten Wert wieder zeigen, gültige auf den Bereich begrenzt anzeigen.
        field.delegate = target { [weak field] in
            guard let field else { return }
            if let v = Int(field.stringValue.trimmingCharacters(in: .whitespaces)) { store(v) }
            field.stringValue = String(get(ConfigStore.shared.config))
        }
        func step(_ d: Int) {
            let v = min(range.upperBound, max(range.lowerBound, get(ConfigStore.shared.config) + d))
            field.stringValue = String(v)
            store(v)
        }
        let minus = GButton("", symbol: "minus", style: .plain) { step(-1) }
        let plus = GButton("", symbol: "plus", style: .plain) { step(1) }
        minus.setAccessibilityLabel("−")
        plus.setAccessibilityLabel("+")
        bind { [weak field] in
            if let field, field.currentEditor() == nil { field.stringValue = String(get(ConfigStore.shared.config)) }
        }
        let stack = NSStackView(views: [minus, field, plus])
        stack.spacing = 2
        return stack
    }

    /// Auswahlliste. `items` mit ID, Titel und optionalem Icon (16 pt).
    func popup(_ items: [(id: String, title: String, image: NSImage?)], width: CGFloat = 220,
               _ get: @escaping (GibbyConfig) -> String,
               _ set: @escaping (inout GibbyConfig, String) -> Void) -> GPopup {
        let button = GPopup(items.map { GPopup.Item(id: $0.id, title: $0.title, image: $0.image) })
        button.widthAnchor.constraint(equalToConstant: width).isActive = true
        button.onSelect = { id in ConfigStore.shared.update { set(&$0, id) } }
        bind { [weak button] in button?.selectedID = get(ConfigStore.shared.config) }
        return button
    }

    func button(_ title: String, symbol: String? = nil, style: GButton.Style = .normal,
                _ action: @escaping () -> Void) -> GButton {
        GButton(title, symbol: symbol, style: style, action: action)
    }
}

// MARK: Hover und Tooltip

/// Fläche mit Hover-Hervorhebung, optionalem Klick und Tooltip (eigene Einblendung).
@MainActor
class HoverView: NSView {
    var hint: String?
    var onClick: (() -> Void)? {
        didSet { window?.invalidateCursorRects(for: self) }
    }
    /// Abstand der Hervorhebung zum Rand.
    var highlightInset = NSEdgeInsets(top: 3, left: 4, bottom: 3, right: 4)
    var highlightsOnHover = true
    /// Per Tab erreichbar (mit `onClick`): Fokusrahmen, Leertaste/Enter klickt.
    var isFocusable = false {
        didSet { focusRingType = isFocusable ? .exterior : .none }
    }
    private let highlight = HighlightView()
    private var area: NSTrackingArea?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        highlight.alphaValue = 0
        addSubview(highlight)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        highlight.frame = NSRect(x: highlightInset.left, y: highlightInset.bottom,
                                 width: bounds.width - highlightInset.left - highlightInset.right,
                                 height: bounds.height - highlightInset.top - highlightInset.bottom)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area { removeTrackingArea(area) }
        let a = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
                               owner: self, userInfo: nil)
        addTrackingArea(a)
        area = a
    }

    override func mouseEntered(with event: NSEvent) {
        if highlightsOnHover { SettingsStyle.animate(0.12) { self.highlight.animator().alphaValue = 1 } }
        if let hint { Tooltip.shared.schedule(hint, for: self) }
    }

    override func mouseExited(with event: NSEvent) {
        SettingsStyle.animate(0.2) { self.highlight.animator().alphaValue = 0 }
        Tooltip.shared.cancel(for: self)
    }

    override func mouseDown(with event: NSEvent) {
        Tooltip.shared.cancel(for: self)
        guard onClick != nil else { return super.mouseDown(with: event) }
        highlight.pressed = true
        highlight.alphaValue = 1
    }

    override func mouseUp(with event: NSEvent) {
        guard let onClick else { return super.mouseUp(with: event) }
        highlight.pressed = false
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onClick() }
    }

    override func resetCursorRects() {
        if onClick != nil { addCursorRect(bounds, cursor: .pointingHand) }
    }

    /// Klickbare Zeile: Klicks auf Beschriftungen und Icons gehören der Zeile, Controls bleiben bedienbar.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point), onClick != nil else { return super.hitTest(point) }
        if let field = hit as? NSTextField { return field.isEditable ? hit : self }
        return hit is NSControl || hit is GControl ? hit : self
    }

    override func accessibilityPerformPress() -> Bool {
        guard let onClick else { return false }
        onClick()
        return true
    }

    override var acceptsFirstResponder: Bool { isFocusable && onClick != nil }
    override var canBecomeKeyView: Bool { acceptsFirstResponder && !isHiddenOrHasHiddenAncestor }
    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() {
        NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 9, yRadius: 9).fill()
    }

    override func keyDown(with event: NSEvent) {
        if isFocusable, let onClick, [49, 36, 76].contains(event.keyCode) { onClick() } else { super.keyDown(with: event) }
    }
}

/// Abgerundete Hover-Fläche, gedrückt etwas dichter.
private final class HighlightView: NSView {
    var pressed = false {
        didSet { needsDisplay = true }
    }

    override func draw(_ dirtyRect: NSRect) {
        let color = SettingsStyle.hoverFill
        (pressed ? GStyle.alpha(GStyle.text, 0.12) : color).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 7, yRadius: 7).fill()
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// Eigene Tooltip-Einblendung: erscheint nach 0,4 s Hover mit Fade, folgt der Maus nicht.
@MainActor
final class Tooltip {
    static let shared = Tooltip()
    static let delay: TimeInterval = 0.4

    private var timer: Timer?
    private weak var owner: NSView?
    private lazy var panel: NSPanel = makePanel()
    private let text = NSTextField(wrappingLabelWithString: "")

    /// Hängt einen Tooltip an ein beliebiges Control (z. B. Checkbox, Button).
    static func attach(_ hint: String, to view: NSView) {
        let tracker = HintTracker(hint, view)
        objc_setAssociatedObject(view, &HintTracker.key, tracker, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    }

    /// Hinweis für ein Control: eigener Tooltip (`attach`), sonst der Hinweis der umgebenden Zeile.
    static func hint(for view: NSView) -> String? {
        if let t = objc_getAssociatedObject(view, &HintTracker.key) as? HintTracker { return t.hint }
        var v: NSView? = view
        while let cur = v {
            if let h = (cur as? HoverView)?.hint, !h.isEmpty { return h }
            v = cur.superview
        }
        return nil
    }

    /// Tastaturfokus wie Hover: Fokus per Tab zeigt den Hinweis unter dem Control, Fokusverlust blendet ihn aus.
    /// Fokus per Mausklick zeigt nichts (der Klick bedient das Control).
    static func focus(_ view: NSView, _ on: Bool) {
        guard on else { return shared.cancel(for: view) }
        guard NSApp?.currentEvent?.type == .keyDown, let hint = hint(for: view) else { return }
        shared.schedule(hint, for: view, atMouse: false)
    }

    func schedule(_ hint: String, for view: NSView, atMouse: Bool = true) {
        timer?.invalidate()
        owner = view
        timer = Timer.scheduledTimer(withTimeInterval: Self.delay, repeats: false) { [weak self, weak view] _ in
            MainActor.assumeIsolated {
                guard let self, let view, self.owner === view else { return }
                self.show(hint, below: view, atMouse: atMouse)
            }
        }
    }

    func cancel(for view: NSView) {
        guard owner === view else { return }
        timer?.invalidate()
        timer = nil
        owner = nil
        guard panel.isVisible else { return }
        if SettingsStyle.reduceMotion {
            panel.orderOut(nil)
            return
        }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.12
            self.panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.owner == nil else { return }
                self.panel.orderOut(nil)
            }
        })
    }

    private func makePanel() -> NSPanel {
        let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.level = .floating
        p.ignoresMouseEvents = true
        p.isReleasedWhenClosed = false
        p.hidesOnDeactivate = true
        let effect = NSVisualEffectView()
        effect.material = .toolTip
        effect.state = .active
        effect.wantsLayer = true
        effect.layer?.cornerRadius = 8
        effect.layer?.masksToBounds = true
        text.font = .systemFont(ofSize: 12)
        text.textColor = .labelColor
        text.preferredMaxLayoutWidth = 300
        text.translatesAutoresizingMaskIntoConstraints = false
        effect.addSubview(text)
        NSLayoutConstraint.activate([
            text.topAnchor.constraint(equalTo: effect.topAnchor, constant: 7),
            text.bottomAnchor.constraint(equalTo: effect.bottomAnchor, constant: -7),
            text.leadingAnchor.constraint(equalTo: effect.leadingAnchor, constant: 10),
            text.trailingAnchor.constraint(equalTo: effect.trailingAnchor, constant: -10),
            text.widthAnchor.constraint(lessThanOrEqualToConstant: 300),
        ])
        p.contentView = effect
        return p
    }

    private func show(_ hint: String, below view: NSView, atMouse: Bool) {
        guard let window = view.window else { return }
        _ = panel
        text.stringValue = hint
        let size = panel.contentView?.fittingSize ?? NSSize(width: 200, height: 30)
        let anchor = window.convertToScreen(view.convert(view.bounds, to: nil))
        var origin = NSPoint(x: atMouse ? NSEvent.mouseLocation.x - 14 : anchor.minX, y: anchor.minY - size.height - 4)
        if let screen = window.screen?.visibleFrame {
            if origin.y < screen.minY { origin.y = anchor.maxY + 4 }
            origin.x = min(max(screen.minX + 4, origin.x), screen.maxX - size.width - 4)
        }
        panel.setFrame(NSRect(origin: origin, size: size), display: true)
        panel.alphaValue = SettingsStyle.reduceMotion ? 1 : 0
        panel.orderFront(nil)
        SettingsStyle.animate(0.15) { self.panel.animator().alphaValue = 1 }
    }
}

/// Tracking-Besitzer für Tooltips an fremden Controls.
@MainActor
fileprivate final class HintTracker: NSResponder {
    nonisolated(unsafe) static var key = 0
    let hint: String
    private weak var view: NSView?

    init(_ hint: String, _ view: NSView) {
        self.hint = hint
        self.view = view
        super.init()
        view.addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
                                            owner: self, userInfo: nil))
    }

    required init?(coder: NSCoder) { fatalError() }

    override func mouseEntered(with event: NSEvent) {
        if let view { Tooltip.shared.schedule(hint, for: view) }
    }

    override func mouseExited(with event: NSEvent) {
        if let view { Tooltip.shared.cancel(for: view) }
    }
}

// MARK: Formular

/// Zeile einer Gruppe: Icon und Bezeichnung linksbündig, Control rechts. Oder ein Block über die volle Breite.
@MainActor
final class FormRow: HoverView {
    var showsSeparator = false {
        didSet { if oldValue != showsSeparator { needsDisplay = true } }
    }
    private var separatorInset: CGFloat = SettingsStyle.inset
    /// Hat einen Schalter links.
    private(set) var hasToggle = false
    /// Linker Anfang (Icon oder Titel) bei Zeilen ohne Schalter, für bündige Titel in gemischten Gruppen.
    private var indent: NSLayoutConstraint?
    /// Breite von Schalter und Abstand: Icon-Anfang einer Schalter-Zeile minus Icon-Anfang ohne Schalter.
    static let toggleIndent: CGFloat = GSwitch().intrinsicContentSize.width - 2 * GControl.pad + 10

    /// Zeile ohne Schalter um Schalterbreite einrücken (Platzhalter), wenn die Gruppe Schalter hat.
    func alignWithToggles(_ on: Bool) {
        indent?.constant = SettingsStyle.inset + (on ? Self.toggleIndent : 0)
    }

    /// `toggle`: An/Aus-Schalter ganz links (vor Icon und Titel), einheitlich auf allen Seiten.
    /// `hint`: Tooltip der Zeile (Hover und Tastaturfokus) und zugleich VoiceOver-Hilfe der Controls.
    /// `tooltip: false` zeigt ihn nicht, VoiceOver liest ihn trotzdem.
    init(label: String, control: NSView?, icon: NSImage? = nil, hint: String? = nil, toggle: GSwitch? = nil,
         tooltip: Bool = true) {
        super.init(frame: .zero)
        let hint = hint.flatMap { $0.isEmpty ? nil : $0 }
        self.hint = tooltip ? hint : nil
        if let hint { Self.help(hint, [toggle, control].compactMap { $0 }) }
        translatesAutoresizingMaskIntoConstraints = false
        let text = SettingsStyle.label(label)
        var lead = leadingAnchor
        var leadInset = SettingsStyle.inset
        if let toggle {
            addSubview(toggle)
            NSLayoutConstraint.activate([
                toggle.leadingAnchor.constraint(equalTo: leadingAnchor, constant: SettingsStyle.inset - GControl.pad),
                toggle.centerYAnchor.constraint(equalTo: centerYAnchor),
            ])
            toggle.setAccessibilityTitleUIElement(text)
            lead = toggle.trailingAnchor
            leadInset = 10 - GControl.pad
        }
        hasToggle = toggle != nil
        if let icon {
            let iv = SettingsStyle.imageView(icon, size: 22)
            addSubview(iv)
            let l = iv.leadingAnchor.constraint(equalTo: lead, constant: leadInset)
            if toggle == nil { indent = l }
            NSLayoutConstraint.activate([l, iv.centerYAnchor.constraint(equalTo: centerYAnchor)])
            lead = iv.trailingAnchor
            leadInset = 10
            if toggle == nil { separatorInset = SettingsStyle.inset + 32 }
        }
        text.translatesAutoresizingMaskIntoConstraints = false
        addSubview(text)
        let textLead = text.leadingAnchor.constraint(equalTo: lead, constant: leadInset)
        if toggle == nil, icon == nil { indent = textLead }
        NSLayoutConstraint.activate([
            heightAnchor.constraint(greaterThanOrEqualToConstant: SettingsStyle.rowHeight),
            textLead,
            text.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        if let control {
            control.translatesAutoresizingMaskIntoConstraints = false
            addSubview(control)
            NSLayoutConstraint.activate([
                control.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -SettingsStyle.inset),
                control.centerYAnchor.constraint(equalTo: centerYAnchor),
                control.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: 6),
                text.trailingAnchor.constraint(lessThanOrEqualTo: control.leadingAnchor, constant: -12),
            ])
            control.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
            // VoiceOver liest die Zeilenbeschriftung als Titel des Controls.
            if control is GControl || control is NSTextField {
                control.setAccessibilityTitleUIElement(text)
            } else {
                for sub in control.subviews where sub is GControl || sub is NSTextField { sub.setAccessibilityTitleUIElement(text) }
            }
        } else {
            text.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -SettingsStyle.inset).isActive = true
        }
        setAccessibilityElement(false)
    }

    /// Hinweis als VoiceOver-Hilfe: an Controls direkt, in Stapeln an deren Controls (eine Ebene tief).
    static func help(_ hint: String, _ views: [NSView]) {
        for v in views {
            if isControl(v) { v.setAccessibilityHelp(hint) } else { v.subviews.filter(isControl).forEach { $0.setAccessibilityHelp(hint) } }
        }
    }

    /// Bedienbar: Schalter, Knopf, Auswahl, Feld (keine reinen Beschriftungen).
    static func isControl(_ v: NSView) -> Bool {
        if let f = v as? NSTextField { return f.isEditable }
        return v is GControl || v is NSButton
    }

    /// Hat die Zeile etwas zu bedienen (Schalter oder Control, auch in Stapeln)?
    static func isInteractive(_ control: NSView?, toggle: GSwitch?) -> Bool {
        toggle != nil || control.map { isControl($0) || $0.subviews.contains(where: isControl) } ?? false
    }

    /// Block über die volle Breite (Tabelle, Galerie, Beispiel).
    init(block: NSView, padding: CGFloat = 0, hint: String? = nil) {
        super.init(frame: .zero)
        self.hint = hint
        highlightsOnHover = false
        translatesAutoresizingMaskIntoConstraints = false
        block.translatesAutoresizingMaskIntoConstraints = false
        addSubview(block)
        NSLayoutConstraint.activate([
            block.topAnchor.constraint(equalTo: topAnchor, constant: padding),
            block.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -padding),
            block.leadingAnchor.constraint(equalTo: leadingAnchor, constant: padding),
            block.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -padding),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        guard showsSeparator else { return }
        GStyle.separator.setFill()
        let y = isFlipped ? 0 : bounds.height - 1
        NSRect(x: separatorInset, y: y, width: bounds.width - separatorInset - SettingsStyle.inset, height: 1).fill()
    }
}

/// Abgerundete Fläche mit Zeilen untereinander, getrennt durch Haarlinien.
@MainActor
final class FormGroup: NSView {
    let rows = NSStackView()

    init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        rows.orientation = .vertical
        rows.alignment = .leading
        rows.spacing = 0
        rows.translatesAutoresizingMaskIntoConstraints = false
        addSubview(rows)
        NSLayoutConstraint.activate([
            rows.topAnchor.constraint(equalTo: topAnchor, constant: 2),
            rows.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2),
            rows.leadingAnchor.constraint(equalTo: leadingAnchor),
            rows.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    func add(_ row: FormRow) {
        rows.addArrangedSubview(row)
        row.widthAnchor.constraint(equalTo: rows.widthAnchor).isActive = true
        updateSeparators()
        let toggles = rows.arrangedSubviews.contains { ($0 as? FormRow)?.hasToggle == true }
        for case let r as FormRow in rows.arrangedSubviews where !r.hasToggle { r.alignWithToggles(toggles) }
    }

    /// Haarlinie über jeder sichtbaren Zeile außer der ersten.
    func updateSeparators() {
        var first = true
        for case let row as FormRow in rows.arrangedSubviews where !row.isHidden {
            row.showsSeparator = !first
            first = false
        }
    }

    var hasVisibleRows: Bool { rows.arrangedSubviews.contains { !$0.isHidden } }

    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5),
                                xRadius: SettingsStyle.radius, yRadius: SettingsStyle.radius)
        SettingsStyle.groupFill.setFill()
        path.fill()
        SettingsStyle.groupBorder.setStroke()
        path.lineWidth = 1
        path.stroke()
    }
}

/// Kopf einer Seite: farbiges Icon und Titel (ohne Erklärsatz).
@MainActor
func pageHeader(symbol: String, color: NSColor, title: String) -> NSView {
    let icon = SettingsStyle.imageView(SettingsStyle.badge(symbol, color, size: 44), size: 44)
    let t = SettingsStyle.label(title, size: 20, weight: .semibold)
    t.setAccessibilityRole(.staticText)
    let stack = NSStackView(views: [icon, t])
    stack.alignment = .centerY
    stack.spacing = 14
    return stack
}

/// Seitenrahmen: scrollbarer Inhalt, oben ausgerichtet, mittig mit maximaler Breite.
@MainActor
func settingsScroll(_ content: NSView, inset: CGFloat = 24, maxWidth: CGFloat = 720) -> NSScrollView {
    final class Flipped: NSView { override var isFlipped: Bool { true } }
    let doc = Flipped()
    doc.translatesAutoresizingMaskIntoConstraints = false
    content.translatesAutoresizingMaskIntoConstraints = false
    doc.addSubview(content)
    let scroll = NSScrollView()
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    scroll.documentView = doc
    let clip = scroll.contentView
    let fill = content.widthAnchor.constraint(equalTo: doc.widthAnchor, constant: -2 * inset)
    fill.priority = .defaultHigh
    NSLayoutConstraint.activate([
        doc.topAnchor.constraint(equalTo: clip.topAnchor),
        doc.leadingAnchor.constraint(equalTo: clip.leadingAnchor),
        doc.widthAnchor.constraint(equalTo: clip.widthAnchor),
        content.topAnchor.constraint(equalTo: doc.topAnchor, constant: inset - 4),
        content.centerXAnchor.constraint(equalTo: doc.centerXAnchor),
        content.widthAnchor.constraint(lessThanOrEqualToConstant: maxWidth),
        fill,
        content.bottomAnchor.constraint(equalTo: doc.bottomAnchor, constant: -inset),
    ])
    return scroll
}

/// Formularseite: Kopf, dann Abschnitte (Titel + Gruppe) mit Zeilen. Filterbar, baut sich bei
/// geänderter `signature` neu auf.
@MainActor
class FormPage: NSViewController, SettingsPageController {
    let binder = SettingsBinder()
    let stack = NSStackView()
    private struct Entry { let row: FormRow; let matches: (String) -> Bool; let section: Int }
    private struct Section { let view: NSView; let group: FormGroup; let title: String }
    private var entries: [Entry] = []
    private var sections: [Section] = []
    private var query = ""
    private var built = ""
    /// Begriffe der Seite (früherer Erklärsatz): nur noch für die Suche, ein Treffer zeigt die ganze Seite.
    private var headerTerms = ""

    /// Inhalt der Seite. In Unterklassen überschreiben.
    func build() {}

    /// Ändert sich dieser Wert, wird die Seite neu aufgebaut (z. B. Listen, Keywords in Beispielen).
    var signature: String { "" }

    override func loadView() {
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 0
        view = settingsScroll(stack)
        populate()
    }

    /// Neuaufbau nachholen, der während einer Eingabe auf dieser Seite zurückgestellt wurde.
    override func viewDidLoad() {
        super.viewDidLoad()
        NotificationCenter.default.addObserver(self, selector: #selector(editingEnded),
                                               name: NSControl.textDidEndEditingNotification, object: nil)
    }

    @objc private func editingEnded(_ note: Notification) { rebuildIfNeeded() }

    /// Läuft gerade eine Texteingabe in einem Feld dieser Seite?
    var isEditingText: Bool {
        guard isViewLoaded, let editor = view.window?.firstResponder as? NSTextView, editor.isFieldEditor,
              let field = editor.delegate as? NSView else { return false }
        return field.isDescendant(of: view)
    }

    private func populate() {
        built = signature
        build()
        _ = filter(query)
    }

    private func append(_ v: NSView, spacing: CGFloat) {
        if let last = stack.arrangedSubviews.last { stack.setCustomSpacing(spacing, after: last) }
        stack.addArrangedSubview(v)
        v.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
    }

    /// Seitenkopf. `terms` erscheinen nicht, bleiben aber suchbar.
    func header(_ pane: SettingsPane, _ terms: String) {
        headerTerms = terms
        append(pageHeader(symbol: pane.symbol, color: pane.color, title: pane.title), spacing: 0)
    }

    /// Beliebige Ansicht zwischen den Gruppen (ungefiltert).
    func add(_ v: NSView, spacing: CGFloat = 20) { append(v, spacing: spacing) }

    /// Neuer Abschnitt. Ohne Titel nur eine neue Gruppe.
    func section(_ title: String? = nil) {
        let group = FormGroup()
        let box = NSStackView()
        box.orientation = .vertical
        box.alignment = .leading
        box.spacing = 6
        if let title {
            let label = SettingsStyle.label(title, size: 13, weight: .semibold)
            box.addArrangedSubview(label)
            label.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 6).isActive = true
        }
        box.addArrangedSubview(group)
        group.widthAnchor.constraint(equalTo: box.widthAnchor).isActive = true
        append(box, spacing: stack.arrangedSubviews.isEmpty ? 0 : (title == nil ? 12 : 22))
        sections.append(Section(view: box, group: group, title: title ?? ""))
    }

    /// Einstellungszeile. Ein GSwitch als `control` wandert nach links (`toggle`).
    /// Standard: jede Zeile mit Control hat einen `hint` (ein Satz). Er erscheint als Tooltip bei Hover und
    /// Tastaturfokus, VoiceOver liest ihn als Hilfe, die Suche findet ihn. Ausnahmen (selbsterklärende Knöpfe wie
    /// Papierkorb, reine Anzeigen) setzen `tooltip: false` oder lassen `hint` weg; der Selbsttest (Phase 20) kennt sie
    /// mit Namen. `matches` ergänzt die Suche (z. B. Einträge einer Liste).
    @discardableResult
    func row(_ label: String, _ control: NSView?, icon: NSImage? = nil, hint: String? = nil,
             terms: String = "", toggle: GSwitch? = nil, tooltip: Bool = true,
             matches: ((String) -> Bool)? = nil) -> FormRow {
        var control = control, toggle = toggle
        if toggle == nil, let sw = control as? GSwitch { toggle = sw; control = nil }
        #if DEBUG
        if tooltip, hint?.isEmpty ?? true, FormRow.isInteractive(control, toggle: toggle) {
            NSLog("gibby: Einstellungszeile „%@“ ohne Hinweis (Tooltip-Standard)", label)
        }
        #endif
        let r = FormRow(label: label, control: control, icon: icon, hint: hint, toggle: toggle, tooltip: tooltip)
        let text = [label, hint ?? "", terms].joined(separator: " ")
        add(r) { settingsMatches(text, $0) || matches?($0) == true }
        return r
    }

    /// Block über die volle Breite. `matches` entscheidet beim Filtern.
    @discardableResult
    func block(_ view: NSView, padding: CGFloat = 0, hint: String? = nil,
               matches: @escaping (String) -> Bool = { _ in false }) -> FormRow {
        let r = FormRow(block: view, padding: padding, hint: hint)
        add(r, matches)
        return r
    }

    func add(_ row: FormRow, _ matches: @escaping (String) -> Bool) {
        if sections.isEmpty { section() }
        sections[sections.count - 1].group.add(row)
        entries.append(Entry(row: row, matches: matches, section: sections.count - 1))
    }

    /// Abschnitt „Beispiele“ (oder `title`): Zeilen „Eingabe → Ergebnis“.
    func examples(_ pairs: [(input: String, result: String)], title: String? = nil) {
        section(title ?? S("examples"))
        let width = pairs.map { Chip($0.input).intrinsicContentSize.width }.max() ?? 0
        for p in pairs {
            let text = p.input + " " + p.result
            block(ExampleRow(p.input, p.result, inputWidth: width)) { settingsMatches(text, $0) }
        }
    }

    /// Baut die Seite neu auf, z. B. wenn sich Listen in der Config geändert haben. Scroll-Position bleibt.
    func rebuild() {
        let scroll = view as? NSScrollView
        let origin = scroll?.contentView.bounds.origin
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        entries = []
        sections = []
        binder.reset()
        populate()
        if let scroll, let origin {
            view.layoutSubtreeIfNeeded()
            let maxY = max(0, (scroll.documentView?.frame.height ?? 0) - scroll.contentView.bounds.height)
            scroll.contentView.scroll(to: NSPoint(x: origin.x, y: min(origin.y, maxY)))
            scroll.reflectScrolledClipView(scroll.contentView)
        }
    }

    /// Neuaufbau, wenn sich die Signatur geändert hat, aber nie während einer Eingabe auf dieser Seite
    /// (Fokus und Text gingen verloren). Nachgeholt am Ende der Eingabe.
    /// Erst nach der laufenden Aktion prüfen: das auslösende Control darf nicht während seiner Aktion
    /// verschwinden, und nach Tab oder Klick steht der neue Fokus erst dann fest.
    private func rebuildIfNeeded() {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isViewLoaded, self.signature != self.built, !self.isEditingText else { return }
            self.rebuild()
        }
    }

    func filter(_ query: String) -> Bool {
        _ = view
        self.query = query
        var any = false
        let page = !query.isEmpty && !headerTerms.isEmpty && settingsMatches(headerTerms, query)
        for (i, s) in sections.enumerated() {
            let all = query.isEmpty || page || (!s.title.isEmpty && settingsMatches(s.title, query))
            for e in entries where e.section == i {
                // Immer auswerten: Tabellen filtern im Callback. Ohne Aufruf bliebe ihr alter Filter stehen.
                let hit = e.matches(all ? "" : query)
                e.row.isHidden = !(all || hit)
            }
            s.group.updateSeparators()
            let visible = s.group.hasVisibleRows
            s.view.isHidden = !visible
            any = any || visible
        }
        return any
    }

    /// Config geändert: neu aufbauen (siehe `rebuildIfNeeded`) oder nur die Werte der Controls auffrischen.
    /// Felder in Eingabe behalten ihren Text.
    func refresh() {
        guard isViewLoaded else { return }
        guard signature == built else { rebuildIfNeeded(); return }
        binder.refresh()
    }
}

// MARK: Chips und Beispiele

/// Kleines Etikett mit abgerundetem Hintergrund, z. B. Keyword oder Taste.
@MainActor
final class Chip: NSView {
    private let text: String
    private let color: NSColor
    private let keycap: Bool
    private static let font = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .medium)

    init(_ text: String, color: NSColor? = nil, keycap: Bool = false) {
        self.text = text
        self.color = color ?? GStyle.accent
        self.keycap = keycap
        super.init(frame: .zero)
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize {
        NSSize(width: ceil((text as NSString).size(withAttributes: [.font: Self.font]).width) + 14, height: 20)
    }

    override func draw(_ dirtyRect: NSRect) {
        let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
        let path = NSBezierPath(roundedRect: rect, xRadius: 5, yRadius: 5)
        let fg: NSColor
        if keycap {
            GStyle.background.setFill()
            path.fill()
            GStyle.border.setStroke()
            path.stroke()
            fg = GStyle.text
        } else {
            color.withAlphaComponent(0.14).setFill()
            path.fill()
            fg = GStyle.text   // Text min. 4,5:1, die Farbe trägt nur die Fläche
        }
        let attrs: [NSAttributedString.Key: Any] = [.font: Self.font, .foregroundColor: fg]
        let size = (text as NSString).size(withAttributes: attrs)
        (text as NSString).draw(at: NSPoint(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2),
                                withAttributes: attrs)
    }
}

/// Keyword-Chips in genau einer Zeile. Was nicht passt, wird als „+N“ zusammengefasst.
@MainActor
final class ChipsView: NSView {
    private static let height: CGFloat = 20
    private static let gap: CGFloat = 5
    private static let font = NSFont.monospacedSystemFont(ofSize: 11, weight: .medium)
    private let words: [String]
    /// Tooltip je Chip (gleiche Reihenfolge wie `words`, leer = keiner).
    private let hints: [String]
    private var drawn: [(rect: NSRect, index: Int)] = []
    private var hovered: Int?

    init(_ words: [String], hints: [String] = []) {
        self.words = words
        self.hints = hints
        super.init(frame: .zero)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInActiveApp,
                                                               .inVisibleRect], owner: self, userInfo: nil))
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        setContentHuggingPriority(.defaultLow, for: .horizontal)
        // VoiceOver: Keywords als Text (die Chips sind nur gezeichnet)
        setAccessibilityElement(!words.isEmpty)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel(words.joined(separator: ", "))
    }

    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize {
        let w = words.prefix(6).reduce(CGFloat(0)) { $0 + Self.width($1) + Self.gap }
        return NSSize(width: w, height: Self.height)
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        needsDisplay = true
    }

    private static func width(_ text: String) -> CGFloat {
        ceil((text as NSString).size(withAttributes: [.font: font]).width) + 12
    }

    override func mouseMoved(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        let i = drawn.first { $0.rect.contains(p) }?.index
        guard i != hovered else { return }
        hovered = i
        needsDisplay = true
        if let i, hints.indices.contains(i), !hints[i].isEmpty {
            Tooltip.shared.schedule(hints[i], for: self)
        } else {
            Tooltip.shared.cancel(for: self)
        }
    }

    override func mouseExited(with event: NSEvent) {
        hovered = nil
        needsDisplay = true
        Tooltip.shared.cancel(for: self)
    }

    private func chip(_ text: String, x: CGFloat, color: NSColor, index: Int? = nil) {
        let w = Self.width(text)
        let rect = NSRect(x: x, y: 0, width: w, height: Self.height)
        if let index { drawn.append((rect, index)) }
        color.withAlphaComponent(index != nil && index == hovered ? 0.24 : 0.13).setFill()
        NSBezierPath(roundedRect: rect, xRadius: 5, yRadius: 5).fill()
        let attrs: [NSAttributedString.Key: Any] = [.font: Self.font, .foregroundColor: GStyle.text]
        let size = (text as NSString).size(withAttributes: attrs)
        (text as NSString).draw(at: NSPoint(x: x + 6, y: (Self.height - size.height) / 2), withAttributes: attrs)
    }

    override func draw(_ dirtyRect: NSRect) {
        var x: CGFloat = 0
        drawn = []
        for (i, word) in words.enumerated() {
            let rest = words.count - i - 1
            let more = rest > 0 ? Self.gap + Self.width("+\(rest)") : 0
            if x + Self.width(word) + more > bounds.width {
                let tail = "+\(words.count - i)"
                if x + Self.width(tail) <= bounds.width { chip(tail, x: x, color: GStyle.secondary) }
                return
            }
            chip(word, x: x, color: GStyle.accent, index: i)
            x += Self.width(word) + Self.gap
        }
    }
}

/// Beispielzeile: Eingabe als Chip (feste Spaltenbreite), Pfeil, Ergebnis.
@MainActor
final class ExampleRow: NSStackView {
    init(_ input: String, _ result: String, inputWidth: CGFloat) {
        super.init(frame: .zero)
        let chip = NSView()
        let key = Chip(input, keycap: true)
        key.translatesAutoresizingMaskIntoConstraints = false
        chip.addSubview(key)
        NSLayoutConstraint.activate([
            chip.widthAnchor.constraint(equalToConstant: inputWidth),
            chip.heightAnchor.constraint(equalTo: key.heightAnchor),
            key.leadingAnchor.constraint(equalTo: chip.leadingAnchor),
            key.centerYAnchor.constraint(equalTo: chip.centerYAnchor),
        ])
        let arrow = SettingsStyle.imageView(SettingsStyle.symbol("arrow.right", size: 11, weight: .semibold), size: 14)
        arrow.contentTintColor = GStyle.tertiary
        let text = SettingsStyle.label(result, color: GStyle.secondary)
        setViews([chip, arrow, text], in: .leading)
        spacing = 10
        alignment = .centerY
        edgeInsets = NSEdgeInsets(top: 0, left: SettingsStyle.inset, bottom: 0, right: SettingsStyle.inset)
        heightAnchor.constraint(equalToConstant: 34).isActive = true
    }

    required init?(coder: NSCoder) { fatalError() }
}
