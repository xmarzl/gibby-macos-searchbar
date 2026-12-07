import AppKit
import GibbyCore

/// Eigenes Control-Kit der Einstellungen: Schalter, Wort-Schalter, Dropdown, Textfeld, Button, Reiter.
/// Alles wird selbst gezeichnet (Theme-Farben, Hover, Fokus in Akzentfarbe, Animation 150 ms, Reduce Motion).

// MARK: Farben

@MainActor
enum GStyle {
    private(set) static var theme = Theme.current
    private(set) static var themeID = ConfigStore.shared.config.theme
    /// Theme neu lesen. `id` nur für Offscreen-Render (ohne Config zu schreiben).
    static func reload(_ id: String? = nil) {
        themeID = id ?? ConfigStore.shared.config.theme
        theme = id.flatMap { i in Theme.presets.first { $0.id == i }?.theme } ?? Theme.current
    }

    static var accent: NSColor { theme.accent }
    static var text: NSColor { theme.text }
    static var secondary: NSColor { theme.secondaryText }
    /// Nur Deko (Trennpunkte, Pfeile) und gesperrte Elemente, nie für lesbaren Text.
    static var tertiary: NSColor { alpha(theme.secondaryText, 0.55) }
    static var background: NSColor { theme.background }
    static var surface: NSColor { theme.surface }
    /// Text auf der Akzentfläche: Schwarz oder Weiß nach Luminanz (min. 4,5:1 für jede Akzentfarbe).
    static var selectionText: NSColor { theme.foreground(theme.selectionText) }
    /// Text auf der Aus-Farbe (destruktive Buttons).
    static var offText: NSColor { Theme.foreground(ColorToken("auto"), on: off) }
    static var hover: NSColor { theme.hoverBg.color }
    static var separator: NSColor { alpha(theme.text, 0.1) }
    /// Nicht-Text (Feldränder, Schalterspur aus): min. 3:1.
    static var border: NSColor { theme.control.color }
    static var fill: NSColor { alpha(theme.text, 0.06) }
    static var radius: CGFloat { min(theme.radius, 8) }
    /// An/aus-Farben mit Text-Kontrast (ThemePalette). „farbenblind“: Okabe-Ito Blau/Orange statt Grün/Rot.
    static var on: NSColor { theme.on.color }
    static var off: NSColor { theme.off.color }
    static let duration: CFTimeInterval = 0.15

    /// Farbe mit fester Deckkraft, für hell/dunkel jeweils neu aufgelöst.
    static func alpha(_ color: NSColor, _ a: CGFloat) -> NSColor {
        NSColor(name: nil) { ap in
            var out = color
            ap.performAsCurrentDrawingAppearance { out = color.usingColorSpace(.sRGB)?.withAlphaComponent(a) ?? color }
            return out
        }
    }

    /// Mischung zweier Farben (t = 0: a, t = 1: b).
    static func mix(_ a: NSColor, _ b: NSColor, _ t: CGFloat) -> NSColor {
        guard let x = a.usingColorSpace(.sRGB), let y = b.usingColorSpace(.sRGB) else { return t < 0.5 ? a : b }
        func l(_ p: CGFloat, _ q: CGFloat) -> CGFloat { p + (q - p) * t }
        return NSColor(srgbRed: l(x.redComponent, y.redComponent), green: l(x.greenComponent, y.greenComponent),
                       blue: l(x.blueComponent, y.blueComponent), alpha: l(x.alphaComponent, y.alphaComponent))
    }

    static func ease(_ t: CGFloat) -> CGFloat { t * t * (3 - 2 * t) }

    /// Feld-Fläche mit Rand: Hover verstärkt den Rand, Fokus färbt ihn in Akzentfarbe.
    static func drawField(_ rect: NSRect, hover: CGFloat, focused: Bool, fill: NSColor? = nil) {
        let path = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: radius, yRadius: radius)
        (fill ?? GStyle.fill).setFill()
        path.fill()
        if focused {
            accent.setStroke()
            path.lineWidth = 2
        } else {
            mix(border.usingColorSpace(.sRGB) ?? border, text.usingColorSpace(.sRGB) ?? text, 0.3 * hover).setStroke()
            path.lineWidth = 1
        }
        path.stroke()
    }

    static func symbol(_ name: String, size: CGFloat, color: NSColor, weight: NSFont.Weight = .medium) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: size, weight: weight).applying(.init(paletteColors: [color])))
    }
}

// MARK: Basis

/// Gezeichnetes Control: Hover, Druck, Tastatur (Leertaste/Enter), Fokusrahmen und zwei animierte Werte.
@MainActor
class GControl: NSView {
    /// Abstand für den Fokusrahmen.
    static let pad: CGFloat = 2
    weak var target: AnyObject?
    var action: Selector?
    var onAction: (() -> Void)?
    var isEnabled = true {
        didSet {
            alphaValue = isEnabled ? 1 : 0.45
            window?.invalidateCursorRects(for: self)
            needsDisplay = true
        }
    }
    /// Hover 0…1 (animiert).
    private(set) var hover: CGFloat = 0
    /// Zustand 0…1 (animiert), z. B. an/aus.
    var level: CGFloat = 0
    var levelTarget: CGFloat = 0 {
        didSet { animate() }
    }
    var isPressed = false {
        didSet { needsDisplay = true }
    }
    private var hoverTarget: CGFloat = 0
    private var timer: Timer?
    private var last: CFTimeInterval = 0
    private var area: NSTrackingArea?

    override init(frame: NSRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        setContentHuggingPriority(.defaultHigh, for: .horizontal)
        setContentHuggingPriority(.required, for: .vertical)
        setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { isEnabled }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func becomeFirstResponder() -> Bool { needsDisplay = true; Tooltip.focus(self, true); return true }
    override func resignFirstResponder() -> Bool { needsDisplay = true; Tooltip.focus(self, false); return true }
    var isFocused: Bool { window?.isKeyWindow == true && window?.firstResponder === self }
    /// Zeichenfläche ohne Fokusabstand.
    var body: NSRect { bounds.insetBy(dx: Self.pad, dy: Self.pad) }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area { removeTrackingArea(area) }
        let a = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow, .inVisibleRect],
                               owner: self, userInfo: nil)
        addTrackingArea(a)
        area = a
    }

    override func mouseEntered(with event: NSEvent) {
        guard isEnabled else { return }
        hoverTarget = 1
        animate()
    }

    override func mouseExited(with event: NSEvent) {
        hoverTarget = 0
        animate()
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        isPressed = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard isEnabled else { return }
        isPressed = bounds.contains(convert(event.locationInWindow, from: nil))
    }

    override func mouseUp(with event: NSEvent) {
        guard isEnabled, isPressed else { return }
        isPressed = false
        if bounds.contains(convert(event.locationInWindow, from: nil)) { click() }
    }

    override func keyDown(with event: NSEvent) {
        if isEnabled, event.keyCode == 49 || event.keyCode == 36 { click() } else { super.keyDown(with: event) }
    }

    override func resetCursorRects() {
        if isEnabled { addCursorRect(bounds, cursor: .pointingHand) }
    }

    override func accessibilityPerformPress() -> Bool {
        guard isEnabled else { return false }
        click()
        return true
    }

    override func isAccessibilityElement() -> Bool { true }

    /// Klick oder Tastendruck. Unterklassen ändern ihren Zustand und rufen `sendAction()`.
    func click() { sendAction() }

    func sendAction() {
        onAction?()
        if let action { NSApp.sendAction(action, to: target, from: self) }
    }

    /// Hover und Zustand in 150 ms angleichen, ohne Bewegung sofort.
    func animate() {
        if SettingsStyle.reduceMotion || window == nil {
            hover = hoverTarget
            level = levelTarget
            needsDisplay = true
            return
        }
        guard timer == nil else { return }
        last = CACurrentMediaTime()
        let t = Timer(timeInterval: 1.0 / 120, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func tick() {
        let now = CACurrentMediaTime()
        let step = CGFloat((now - last) / GStyle.duration)
        last = now
        func approach(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a < b ? min(b, a + step) : max(b, a - step) }
        hover = approach(hover, hoverTarget)
        level = approach(level, levelTarget)
        needsDisplay = true
        if hover == hoverTarget, level == levelTarget {
            timer?.invalidate()
            timer = nil
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            timer?.invalidate()
            timer = nil
            hover = hoverTarget
            level = levelTarget
        }
    }

    /// Fokusrahmen in Akzentfarbe um `rect`.
    func drawFocus(_ rect: NSRect, radius: CGFloat) {
        guard isFocused else { return }
        let path = NSBezierPath(roundedRect: rect.insetBy(dx: -1, dy: -1), xRadius: radius + 1, yRadius: radius + 1)
        GStyle.accent.setStroke()
        path.lineWidth = 2
        path.stroke()
    }
}

// MARK: Schalter

/// Schalter an/aus: Spur in Akzentfarbe, Knopf gleitet, beim Drücken etwas breiter.
@MainActor
final class GSwitch: GControl {
    var isOn: Bool {
        get { levelTarget == 1 }
        set { if isOn != newValue || level != levelTarget { levelTarget = newValue ? 1 : 0 } }
    }

    /// Kompatibel zu NSButton/NSSwitch.
    var state: NSControl.StateValue {
        get { isOn ? .on : .off }
        set { isOn = newValue == .on }
    }

    init(_ on: Bool = false) {
        super.init(frame: .zero)
        level = on ? 1 : 0
        levelTarget = level
        setAccessibilityRole(.checkBox)
        setAccessibilitySubrole(.switch)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize { NSSize(width: 32 + 2 * Self.pad, height: 18 + 2 * Self.pad) }

    override func click() {
        isOn.toggle()
        sendAction()
    }

    override func accessibilityValue() -> Any? { isOn ? 1 : 0 }

    override func draw(_ dirtyRect: NSRect) {
        let r = NSRect(x: body.minX, y: body.midY - 9, width: 32, height: 18)
        let t = GStyle.ease(level)
        let offColor = GStyle.mix(GStyle.border.usingColorSpace(.sRGB) ?? GStyle.border,
                                  GStyle.text.usingColorSpace(.sRGB) ?? GStyle.text, 0.2 * hover)
        let onColor = GStyle.mix(GStyle.accent.usingColorSpace(.sRGB) ?? GStyle.accent,
                                 NSColor.white, 0.12 * hover)
        let track = NSBezierPath(roundedRect: r, xRadius: 9, yRadius: 9)
        GStyle.mix(offColor.usingColorSpace(.sRGB) ?? offColor, onColor, t).setFill()
        track.fill()
        let d: CGFloat = 14
        let w = d + (isPressed ? 4 : 0)
        let x = r.minX + 2 + (r.width - 4 - w) * t
        let knob = NSBezierPath(roundedRect: NSRect(x: x, y: r.minY + 2, width: w, height: d), xRadius: d / 2, yRadius: d / 2)
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.25)
        shadow.shadowBlurRadius = 2
        shadow.shadowOffset = NSSize(width: 0, height: -1)
        shadow.set()
        NSColor.white.setFill()
        knob.fill()
        NSGraphicsContext.restoreGraphicsState()
        drawFocus(r, radius: 9)
    }
}

// MARK: Wort-Schalter

/// Klickbares Wort: grün = an, rot = aus. Ein Klick schaltet um.
@MainActor
final class GToggleWord: GControl {
    let title: String
    private static let font = NSFont.systemFont(ofSize: 12, weight: .semibold)

    var isOn: Bool {
        get { levelTarget == 1 }
        set { if isOn != newValue { levelTarget = newValue ? 1 : 0 } }
    }

    init(_ title: String, on: Bool = false) {
        self.title = title
        super.init(frame: .zero)
        level = on ? 1 : 0
        levelTarget = level
        setAccessibilityRole(.checkBox)
        setAccessibilityLabel(title)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize {
        let w = ceil((title as NSString).size(withAttributes: [.font: Self.font]).width)
        return NSSize(width: w + 18 + 15 + 2 * Self.pad, height: 22 + 2 * Self.pad)
    }

    override func click() {
        isOn.toggle()
        sendAction()
    }

    override func accessibilityValue() -> Any? { isOn ? 1 : 0 }
    override func accessibilityRole() -> NSAccessibility.Role? { .checkBox }

    override func draw(_ dirtyRect: NSRect) {
        var color = GStyle.mix(GStyle.off, GStyle.on, GStyle.ease(level))
        effectiveAppearance.performAsCurrentDrawingAppearance {
            color = GStyle.mix(GStyle.off.usingColorSpace(.sRGB) ?? GStyle.off, GStyle.on.usingColorSpace(.sRGB) ?? GStyle.on,
                               GStyle.ease(self.level))
        }
        let r = body
        let path = NSBezierPath(roundedRect: r, xRadius: r.height / 2, yRadius: r.height / 2)
        color.withAlphaComponent(0.12 + 0.1 * hover + (isPressed ? 0.08 : 0)).setFill()
        path.fill()
        // Nicht nur Farbe: Haken = fragt nach, Kreuz = fragt nicht.
        let icon = GStyle.symbol(levelTarget == 1 ? "checkmark" : "xmark", size: 9.5, color: color, weight: .bold)
        let attrs: [NSAttributedString.Key: Any] = [.font: Self.font, .foregroundColor: color]
        let size = (title as NSString).size(withAttributes: attrs)
        let x = r.midX - (size.width + 15) / 2
        icon?.draw(in: NSRect(x: x, y: r.midY - 5, width: 10, height: 10), from: .zero, operation: .sourceOver,
                   fraction: 1, respectFlipped: true, hints: nil)
        (title as NSString).draw(at: NSPoint(x: x + 15, y: r.midY - size.height / 2), withAttributes: attrs)
        drawFocus(r, radius: r.height / 2)
    }
}

// MARK: Button

/// Button mit Titel und/oder Symbol. Stile: normal, primär (Akzent), destruktiv (rot), schlicht (nur Hover).
@MainActor
final class GButton: GControl {
    enum Style { case normal, primary, destructive, plain }

    var title: String {
        didSet { invalidateIntrinsicContentSize(); needsDisplay = true }
    }
    var symbol: String?
    var style: Style {
        didSet { needsDisplay = true }
    }
    /// "\r": löst bei Enter im Fenster aus, aber nie während einer Texteingabe. "\u{1b}": löst bei Esc aus.
    /// Destruktive Buttons bekommen nie Enter.
    var keyEquivalent = ""
    private static let font = NSFont.systemFont(ofSize: 12.5, weight: .medium)

    init(_ title: String, symbol: String? = nil, style: Style = .normal, action: (() -> Void)? = nil) {
        self.title = title
        self.symbol = symbol
        self.style = style
        super.init(frame: .zero)
        onAction = action
        setAccessibilityRole(.button)
        setAccessibilityLabel(title)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize {
        var w: CGFloat = title.isEmpty ? 0 : ceil((title as NSString).size(withAttributes: [.font: Self.font]).width)
        if symbol != nil { w += title.isEmpty ? 14 : 19 }
        return NSSize(width: w + (title.isEmpty ? 10 : 22) + 2 * Self.pad, height: 24 + 2 * Self.pad)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let key = (keyEquivalent == "\r" && style != .destructive && event.keyCode == 36 && !(window?.firstResponder is NSText))
            || (keyEquivalent == "\u{1b}" && event.keyCode == 53)
        if key, event.modifierFlags.intersection([.command, .option, .control]).isEmpty, isEnabled,
           window?.isKeyWindow == true, !isHiddenOrHasHiddenAncestor {
            click()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func draw(_ dirtyRect: NSRect) {
        let r = body
        let radius = min(GStyle.radius, r.height / 2)
        let path = NSBezierPath(roundedRect: r, xRadius: radius, yRadius: radius)
        let press: CGFloat = isPressed ? 1 : 0
        let fg: NSColor
        switch style {
        case .normal, .plain:
            let base: CGFloat = style == .plain ? 0 : 0.07
            if style == .normal || hover > 0 || isPressed {
                GStyle.alpha(GStyle.text, base + 0.06 * hover + 0.06 * press).setFill()
                path.fill()
            }
            if style == .normal {
                GStyle.alpha(GStyle.text, 0.1).setStroke()
                path.lineWidth = 1
                NSBezierPath(roundedRect: r.insetBy(dx: 0.5, dy: 0.5), xRadius: radius, yRadius: radius).stroke()
            }
            fg = GStyle.text
        case .primary, .destructive:
            let base = (style == .primary ? GStyle.accent : GStyle.off).usingColorSpace(.sRGB) ?? GStyle.accent
            GStyle.mix(GStyle.mix(base, .white, 0.12 * hover), .black, 0.12 * press).setFill()
            path.fill()
            fg = style == .primary ? GStyle.selectionText : GStyle.offText
        }
        let attrs: [NSAttributedString.Key: Any] = [.font: Self.font, .foregroundColor: fg]
        let textSize = title.isEmpty ? .zero : (title as NSString).size(withAttributes: attrs)
        let image = symbol.flatMap { GStyle.symbol($0, size: 11.5, color: fg) }
        let iw = image.map { min($0.size.width, 16) } ?? 0
        let gap: CGFloat = image != nil && !title.isEmpty ? 5 : 0
        var x = r.midX - (iw + gap + textSize.width) / 2
        if let image {
            let ih = min(image.size.height, 16)
            image.draw(in: NSRect(x: x, y: r.midY - ih / 2, width: iw, height: ih), from: .zero, operation: .sourceOver,
                       fraction: 1, respectFlipped: true, hints: nil)
            x += iw + gap
        }
        if !title.isEmpty {
            (title as NSString).draw(at: NSPoint(x: x, y: r.midY - textSize.height / 2), withAttributes: attrs)
        }
        drawFocus(r, radius: radius)
    }
}

// MARK: Dropdown

/// Auswahl als gestylter Button, Klick öffnet ein eigenes Dropdown-Menü (Pfeile, Enter, Esc).
@MainActor
final class GPopup: GControl {
    struct Item { let id: String; let title: String; var image: NSImage? }

    var items: [Item] = [] {
        didSet { needsDisplay = true }
    }
    var selectedID = "" {
        didSet { if oldValue != selectedID { needsDisplay = true } }
    }
    /// Vor dem Öffnen (z. B. Logos nachladen).
    var onOpen: (() -> Void)?
    /// Nach Auswahl durch den Nutzer.
    var onSelect: ((String) -> Void)?
    var selectedItem: Item? { items.first { $0.id == selectedID } }
    static let font = NSFont.systemFont(ofSize: 13)

    init(_ items: [Item] = []) {
        self.items = items
        super.init(frame: .zero)
        setAccessibilityRole(.popUpButton)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize { NSSize(width: 160, height: 24 + 2 * Self.pad) }

    override func accessibilityValue() -> Any? { selectedItem?.title }

    func setImage(_ image: NSImage?, for id: String) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        items[i].image = image
    }

    override func click() {
        onOpen?()
        GDropdown.shared.show(for: self)
    }

    func choose(_ id: String) {
        selectedID = id
        onSelect?(id)
        sendAction()
    }

    override func draw(_ dirtyRect: NSRect) {
        let r = body
        GStyle.drawField(r, hover: max(hover, isPressed ? 1 : 0), focused: false,
                         fill: GStyle.alpha(GStyle.text, 0.06 + 0.03 * hover))
        var x = r.minX + 9
        if let image = selectedItem?.image {
            image.draw(in: NSRect(x: x, y: r.midY - 8, width: 16, height: 16), from: .zero, operation: .sourceOver,
                       fraction: 1, respectFlipped: true, hints: nil)
            x += 22
        }
        let chevron = GStyle.symbol("chevron.up.chevron.down", size: 9, color: GStyle.secondary, weight: .semibold)
        let cw: CGFloat = 14
        chevron?.draw(in: NSRect(x: r.maxX - cw - 8, y: r.midY - 6, width: cw - 4, height: 12), from: .zero,
                      operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        let attrs: [NSAttributedString.Key: Any] = [.font: Self.font, .foregroundColor: GStyle.text, .paragraphStyle: style]
        let title = (selectedItem?.title ?? "–") as NSString
        let h = title.size(withAttributes: attrs).height
        title.draw(in: NSRect(x: x, y: r.midY - h / 2, width: r.maxX - cw - 12 - x, height: h), withAttributes: attrs)
        drawFocus(r, radius: GStyle.radius)
    }
}

/// Fenster des Dropdowns: unter dem Button, schließt bei Klick daneben, Esc oder Auswahl.
@MainActor
final class GDropdown: NSObject, NSWindowDelegate {
    static let shared = GDropdown()
    private final class Panel: NSPanel {
        override var canBecomeKey: Bool { true }
    }
    private var panel: Panel?
    private weak var popup: GPopup?

    func show(for popup: GPopup) {
        close()
        guard let window = popup.window, !popup.items.isEmpty else { return }
        self.popup = popup
        let list = GDropdownList(popup.items, selected: popup.selectedID)
        list.onChoose = { [weak self, weak popup] id in
            self?.close()
            popup?.choose(id)
        }
        list.onCancel = { [weak self] in self?.close() }
        let rowH = GDropdownList.rowHeight
        let width = max(popup.bounds.width - 2 * GControl.pad, list.fittingWidth)
        let height = min(CGFloat(popup.items.count) * rowH + 10, 320)
        list.frame = NSRect(x: 0, y: 0, width: width, height: CGFloat(popup.items.count) * rowH + 10)
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = height < list.frame.height
        scroll.autohidesScrollers = true
        scroll.documentView = list
        let back = GDropdownBackground(frame: scroll.frame)
        back.addSubview(scroll)
        scroll.autoresizingMask = [.width, .height]

        let anchor = window.convertToScreen(popup.convert(popup.body, to: nil))
        var origin = NSPoint(x: anchor.minX, y: anchor.minY - height - 4)
        if let screen = window.screen?.visibleFrame, origin.y < screen.minY { origin.y = anchor.maxY + 4 }
        let p = Panel(contentRect: NSRect(origin: origin, size: NSSize(width: width, height: height)),
                      styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.level = .popUpMenu
        p.isReleasedWhenClosed = false
        p.appearance = window.effectiveAppearance
        p.contentView = back
        p.delegate = self
        p.alphaValue = SettingsStyle.reduceMotion ? 1 : 0
        window.addChildWindow(p, ordered: .above)
        p.makeKeyAndOrderFront(nil)
        p.makeFirstResponder(list)
        if let i = popup.items.firstIndex(where: { $0.id == popup.selectedID }) {
            list.scrollToVisible(list.rowRect(i))
        }
        p.invalidateShadow()
        SettingsStyle.animate(GStyle.duration) { p.animator().alphaValue = 1 }
        panel = p
    }

    func close() {
        guard let p = panel else { return }
        panel = nil
        p.delegate = nil
        p.parent?.removeChildWindow(p)
        p.orderOut(nil)
        popup?.window?.makeKey()
        if let popup { popup.window?.makeFirstResponder(popup) }
    }

    func windowDidResignKey(_ notification: Notification) { close() }
}

@MainActor
private final class GDropdownBackground: NSView {
    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: GStyle.radius + 2,
                                yRadius: GStyle.radius + 2)
        GStyle.background.setFill()
        path.fill()
        GStyle.surface.setFill()
        path.fill()
        GStyle.border.setStroke()
        path.stroke()
    }
}

/// Einträge des Dropdowns: Hover/Pfeile markieren, Klick/Enter wählt, Haken am gewählten Eintrag.
@MainActor
private final class GDropdownList: NSView {
    static let rowHeight: CGFloat = 26
    private let items: [GPopup.Item]
    private let selected: String
    private var marked: Int
    var onChoose: (String) -> Void = { _ in }
    var onCancel: () -> Void = {}

    init(_ items: [GPopup.Item], selected: String) {
        self.items = items
        self.selected = selected
        marked = items.firstIndex { $0.id == selected } ?? 0
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .menu }

    /// VoiceOver: je Eintrag ein Menüpunkt.
    override func accessibilityChildren() -> [Any]? {
        items.enumerated().map { i, item in
            GAXItem(.menuItem, item.title, rowRect(i), parent: self, selected: i == marked) { [weak self] in
                self?.onChoose(item.id)
            }
        }
    }

    var fittingWidth: CGFloat {
        let w = items.map { ($0.title as NSString).size(withAttributes: [.font: GPopup.font]).width }.max() ?? 0
        return ceil(w) + 70
    }

    func rowRect(_ i: Int) -> NSRect { NSRect(x: 5, y: 5 + CGFloat(i) * Self.rowHeight, width: bounds.width - 10, height: Self.rowHeight) }

    private func row(at point: NSPoint) -> Int? {
        let i = Int((point.y - 5) / Self.rowHeight)
        return items.indices.contains(i) && point.y >= 5 ? i : nil
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    override func mouseMoved(with event: NSEvent) {
        if let i = row(at: convert(event.locationInWindow, from: nil)), i != marked { marked = i; needsDisplay = true }
    }

    override func mouseDown(with event: NSEvent) {}

    override func mouseUp(with event: NSEvent) {
        if let i = row(at: convert(event.locationInWindow, from: nil)) { onChoose(items[i].id) }
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 125: marked = min(items.count - 1, marked + 1)
        case 126: marked = max(0, marked - 1)
        case 36, 76, 49: onChoose(items[marked].id); return
        case 53: onCancel(); return
        default: return
        }
        scrollToVisible(rowRect(marked))
        needsDisplay = true
        NSAccessibility.post(element: self, notification: .selectedChildrenChanged)
        NSAccessibility.post(element: self, notification: .announcementRequested,
                             userInfo: [.announcement: items[marked].title, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
    }

    override func cancelOperation(_ sender: Any?) { onCancel() }

    override func draw(_ dirtyRect: NSRect) {
        for (i, item) in items.enumerated() {
            let r = rowRect(i)
            guard r.intersects(dirtyRect) else { continue }
            let isMarked = i == marked
            if isMarked {
                GStyle.accent.setFill()
                NSBezierPath(roundedRect: r, xRadius: GStyle.radius - 2, yRadius: GStyle.radius - 2).fill()
            }
            let fg = isMarked ? GStyle.selectionText : GStyle.text
            if item.id == selected, let check = GStyle.symbol("checkmark", size: 10, color: fg, weight: .bold) {
                check.draw(in: NSRect(x: r.minX + 7, y: r.midY - 5, width: 11, height: 10), from: .zero,
                           operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            }
            var x = r.minX + 24
            if let image = item.image {
                image.draw(in: NSRect(x: x, y: r.midY - 8, width: 16, height: 16), from: .zero, operation: .sourceOver,
                           fraction: 1, respectFlipped: true, hints: nil)
                x += 22
            }
            let attrs: [NSAttributedString.Key: Any] = [.font: GPopup.font, .foregroundColor: fg]
            let h = (item.title as NSString).size(withAttributes: attrs).height
            (item.title as NSString).draw(at: NSPoint(x: x, y: r.midY - h / 2), withAttributes: attrs)
        }
    }
}

// MARK: Textfeld

/// Zelle mit Innenabstand und vertikal zentriertem Text (Zeichnen und Bearbeiten).
private func gTextRect(_ rect: NSRect, font: NSFont?) -> NSRect {
    let f = font ?? .systemFont(ofSize: 13)
    let h = ceil(f.ascender - f.descender + f.leading) + 1
    return NSRect(x: rect.minX + 8, y: rect.minY + floor((rect.height - h) / 2), width: max(0, rect.width - 16), height: h)
}

private final class GTextFieldCell: NSTextFieldCell {
    override func drawingRect(forBounds rect: NSRect) -> NSRect { gTextRect(rect, font: font) }
}

/// Gemeinsames Verhalten der Textfelder: Fläche, Hover-Rand, Fokusrand in Akzentfarbe.
@MainActor
private protocol GFieldLook: NSTextField {
    var hovering: Bool { get set }
}

private extension GFieldLook {
    func setUpLook(mono: Bool) {
        isBordered = false
        isBezeled = false
        drawsBackground = false
        isEditable = true
        isSelectable = true
        focusRingType = .none
        usesSingleLineMode = true
        cell?.wraps = false
        cell?.isScrollable = true
        textColor = GStyle.text
        font = mono ? .monospacedSystemFont(ofSize: 12.5, weight: .regular) : .systemFont(ofSize: 13)
        translatesAutoresizingMaskIntoConstraints = false
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    func drawLook() {
        GStyle.drawField(bounds, hover: hovering ? 1 : 0, focused: currentEditor() != nil,
                         fill: GStyle.alpha(GStyle.text, currentEditor() != nil ? 0.03 : 0.05))
    }
}

@MainActor
private func gPlaceholder(_ text: String, _ font: NSFont?) -> NSAttributedString {
    NSAttributedString(string: text, attributes: [.foregroundColor: GStyle.secondary, .font: font ?? .systemFont(ofSize: 13)])
}

/// Einzeiliges Textfeld im eigenen Design.
@MainActor
final class GTextField: NSTextField, GFieldLook {
    fileprivate var hovering = false {
        didSet { needsDisplay = true }
    }

    override class var cellClass: AnyClass? {
        get { GTextFieldCell.self }
        set {}
    }

    var placeholder: String {
        get { placeholderAttributedString?.string ?? "" }
        set { placeholderAttributedString = gPlaceholder(newValue, font) }
    }

    init(_ value: String = "", placeholder: String = "", mono: Bool = false) {
        super.init(frame: .zero)
        setUpLook(mono: mono)
        stringValue = value
        if !placeholder.isEmpty { self.placeholder = placeholder }
    }

    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: 24) }
    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }
    override func becomeFirstResponder() -> Bool {
        defer { needsDisplay = true; Tooltip.focus(self, true) }
        return super.becomeFirstResponder()
    }
    override func textDidChange(_ notification: Notification) { super.textDidChange(notification); Tooltip.focus(self, false) }
    override func textDidEndEditing(_ notification: Notification) {
        super.textDidEndEditing(notification)
        needsDisplay = true
        Tooltip.focus(self, false)
    }

    override func draw(_ dirtyRect: NSRect) {
        drawLook()
        super.draw(dirtyRect)
    }
}

private final class GSecureFieldCell: NSSecureTextFieldCell {
    override func drawingRect(forBounds rect: NSRect) -> NSRect { gTextRect(rect, font: font) }
}

/// Sicheres Eingabefeld (Punkte statt Text) im Design von `GTextField`, z. B. für API-Schlüssel.
@MainActor
final class GSecureField: NSSecureTextField, GFieldLook {
    fileprivate var hovering = false {
        didSet { needsDisplay = true }
    }

    override class var cellClass: AnyClass? {
        get { GSecureFieldCell.self }
        set {}
    }

    var placeholder: String {
        get { placeholderAttributedString?.string ?? "" }
        set { placeholderAttributedString = gPlaceholder(newValue, font) }
    }

    init() {
        super.init(frame: .zero)
        setUpLook(mono: true)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: 24) }
    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }
    override func becomeFirstResponder() -> Bool {
        defer { needsDisplay = true; Tooltip.focus(self, true) }
        return super.becomeFirstResponder()
    }
    override func textDidChange(_ notification: Notification) { super.textDidChange(notification); Tooltip.focus(self, false) }
    override func textDidEndEditing(_ notification: Notification) {
        super.textDidEndEditing(notification)
        needsDisplay = true
        Tooltip.focus(self, false)
    }

    override func draw(_ dirtyRect: NSRect) {
        drawLook()
        super.draw(dirtyRect)
    }
}

// MARK: Reiter

/// Reiterleiste: Auswahl als Fläche in Akzentfarbe, die zum neuen Reiter gleitet. Reiter sind so breit wie ihr
/// Inhalt, freier Platz wird gleich verteilt; reicht er nicht, fallen zuerst alle Symbole weg. Text wird nie gekürzt:
/// die Leiste meldet die Summe der Texte als Mindestbreite (`TabLayout`).
@MainActor
final class GSegmented: GControl {
    private let items: [(title: String, symbol: String)]
    private(set) var selected = 0
    private var from = 0
    private var hovered: Int?
    var disabled: Set<Int> = [] {
        didSet { needsDisplay = true }
    }
    private static let font = NSFont.systemFont(ofSize: 12.5, weight: .medium)

    init(_ items: [(title: String, symbol: String)]) {
        self.items = items
        super.init(frame: .zero)
        level = 1
        levelTarget = 1
        setAccessibilityRole(.tabGroup)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize {
        NSSize(width: CGFloat(TabLayout.minimumWidth(text: textWidths)).rounded(.up) + 2 * Self.pad, height: 28 + 2 * Self.pad)
    }

    /// VoiceOver: je Reiter ein Radiobutton mit Wert gewählt/nicht gewählt.
    override func accessibilityChildren() -> [Any]? {
        items.enumerated().map { i, item in
            GAXItem(.radioButton, item.title, rect(i), parent: self, selected: i == selected) { [weak self] in
                guard let self, !self.disabled.contains(i), i != self.selected else { return }
                self.select(i)
                self.sendAction()
            }
        }
    }

    private static let iconWidth: CGFloat = 19
    private static let padding: CGFloat = 22   // je Reiter: Innenabstand links und rechts plus Abstand der Fläche

    private var textWidths: [Double] {
        items.map { Double(($0.title as NSString).size(withAttributes: [.font: Self.font]).width.rounded(.up) + Self.padding) }
    }

    /// Breiten der Reiter und ob Symbole Platz haben (nie schmaler als der Text).
    private var layout: (widths: [CGFloat], icons: Bool) {
        let l = TabLayout.widths(text: textWidths, icon: Double(Self.iconWidth), available: Double(body.width))
        return (l.widths.map { CGFloat($0) }, l.icons)
    }

    /// Ganze Zelle eines Reiters (Treffer).
    private func cell(_ i: Int, _ widths: [CGFloat]) -> NSRect {
        let x = body.minX + widths.prefix(i).reduce(0, +)
        return NSRect(x: x, y: body.minY, width: widths[i], height: body.height)
    }

    /// Fläche eines Reiters (Auswahl, Hover).
    private func rect(_ i: Int, _ widths: [CGFloat]? = nil) -> NSRect {
        cell(i, widths ?? layout.widths).insetBy(dx: 2, dy: 2)
    }

    private func index(at event: NSEvent) -> Int? {
        let p = convert(event.locationInWindow, from: nil)
        let widths = layout.widths
        return items.indices.first { cell($0, widths).contains(p) }
    }

    func select(_ i: Int, animated: Bool = true) {
        guard items.indices.contains(i), i != selected else { return }
        from = selected
        selected = i
        level = animated ? 0 : 1
        levelTarget = 1
        animate()
        needsDisplay = true
    }

    override func mouseMoved(with event: NSEvent) {
        let i = index(at: event)
        if i != hovered { hovered = i; needsDisplay = true }
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        hovered = nil
        needsDisplay = true
    }

    private var pending: Int?

    override func mouseDown(with event: NSEvent) {
        pending = index(at: event)
        super.mouseDown(with: event)
    }

    override func mouseUp(with event: NSEvent) {
        isPressed = false
        guard let i = pending, index(at: event) == i, !disabled.contains(i) else { return }
        pending = nil
        if i != selected {
            select(i)
            sendAction()
        }
    }

    override func keyDown(with event: NSEvent) {
        let step = event.keyCode == 124 ? 1 : event.keyCode == 123 ? -1 : 0
        guard step != 0 else { return super.keyDown(with: event) }
        var i = selected + step
        while items.indices.contains(i), disabled.contains(i) { i += step }
        if items.indices.contains(i) {
            select(i)
            sendAction()
            NSAccessibility.post(element: self, notification: .selectedChildrenChanged)
            NSAccessibility.post(element: self, notification: .announcementRequested,
                                 userInfo: [.announcement: items[i].title, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let back = NSBezierPath(roundedRect: body, xRadius: GStyle.radius + 1, yRadius: GStyle.radius + 1)
        GStyle.fill.setFill()
        back.fill()
        let radius = GStyle.radius - 1
        let (widths, icons) = layout
        guard !widths.isEmpty else { return }
        if let h = hovered, h != selected, !disabled.contains(h) {
            GStyle.hover.setFill()
            NSBezierPath(roundedRect: rect(h, widths), xRadius: radius, yRadius: radius).fill()
        }
        // Auswahl gleitet von der alten zur neuen Fläche (Lage und Breite)
        let t = GStyle.ease(level)
        let a = rect(min(from, widths.count - 1), widths), b = rect(selected, widths)
        let moving = NSRect(x: a.minX + (b.minX - a.minX) * t, y: b.minY, width: a.width + (b.width - a.width) * t,
                            height: b.height)
        GStyle.accent.setFill()
        NSBezierPath(roundedRect: moving, xRadius: radius, yRadius: radius).fill()
        for (i, item) in items.enumerated() {
            let r = rect(i, widths)
            let fg: NSColor = i == selected ? GStyle.selectionText : disabled.contains(i) ? GStyle.tertiary : GStyle.text
            let attrs: [NSAttributedString.Key: Any] = [.font: Self.font, .foregroundColor: fg]
            let size = (item.title as NSString).size(withAttributes: attrs)
            let image = icons ? GStyle.symbol(item.symbol, size: 11, color: fg) : nil
            let iw: CGFloat = image == nil ? 0 : Self.iconWidth
            var x = r.midX - (iw + size.width) / 2
            if let image {
                let s = NSSize(width: min(image.size.width, 15), height: min(image.size.height, 14))
                image.draw(in: NSRect(x: x, y: r.midY - s.height / 2, width: s.width, height: s.height), from: .zero,
                           operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
                x += iw
            }
            (item.title as NSString).draw(at: NSPoint(x: max(x, r.minX + 3), y: r.midY - size.height / 2), withAttributes: attrs)
        }
        drawFocus(body, radius: GStyle.radius + 1)
    }
}

// MARK: Bedienungshilfen

/// Kind-Element für VoiceOver (Menüpunkt, Reiter) mit Drücken-Aktion.
@MainActor
final class GAXItem: NSAccessibilityElement {
    private let press: () -> Void
    private let selected: Bool
    private let role: NSAccessibility.Role

    init(_ role: NSAccessibility.Role, _ label: String, _ frame: NSRect, parent: NSView, selected: Bool,
         press: @escaping () -> Void) {
        self.press = press
        self.selected = selected
        self.role = role
        super.init()
        setAccessibilityLabel(label)
        setAccessibilityParent(parent)
        setAccessibilityFrameInParentSpace(frame)
    }

    override func accessibilityRole() -> NSAccessibility.Role? { role }
    override func accessibilityValue() -> Any? { role == .radioButton ? (selected ? 1 : 0) : nil }
    override func isAccessibilitySelected() -> Bool { selected }
    override func accessibilityPerformPress() -> Bool { press(); return true }
}

// MARK: Tabellenkopf

/// Kopfzelle einer Tabelle: kleine Schrift in Sekundärfarbe, Haarlinie unten, keine Fläche.
final class GHeaderCell: NSTableHeaderCell {
    override func draw(withFrame cellFrame: NSRect, in controlView: NSView) {
        MainActor.assumeIsolated {
            GStyle.separator.setFill()
            NSRect(x: cellFrame.minX, y: cellFrame.maxY - 1, width: cellFrame.width, height: 1).fill()
            let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 11, weight: .medium),
                                                        .foregroundColor: GStyle.secondary]
            let size = (stringValue as NSString).size(withAttributes: attrs)
            (stringValue as NSString).draw(at: NSPoint(x: cellFrame.minX + 4, y: cellFrame.midY - size.height / 2),
                                           withAttributes: attrs)
        }
    }
}

/// Fläche in einer Theme-Farbe (dynamisch hell/dunkel).
@MainActor
final class GBackground: NSView {
    private let color: () -> NSColor
    init(_ color: @escaping () -> NSColor) {
        self.color = color
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        color().setFill()
        dirtyRect.intersection(bounds).fill() // ohne Clipping (macOS 14+) nie über die eigene Fläche hinaus
    }
}

// MARK: Mehrzeiliges Textfeld

/// Mehrzeiliges Textfeld im Design von `GTextField` (Fläche, Hover-Rand, Fokus in Akzentfarbe).
/// Reiner Text ohne automatische Ersetzungen (Anführungszeichen, Striche, Rechtschreibung).
/// Gespeichert wird über `delegate` (`textDidEndEditing`), nicht pro Zeichen.
@MainActor
final class GTextArea: NSView {
    private final class TextView: NSTextView {
        var onFocus: () -> Void = {}
        override func becomeFirstResponder() -> Bool { defer { onFocus() }; return super.becomeFirstResponder() }
        override func resignFirstResponder() -> Bool { defer { onFocus() }; return super.resignFirstResponder() }
    }

    private let textView = TextView()
    private let scroll = NSScrollView()
    private var hovering = false {
        didSet { needsDisplay = true }
    }

    var string: String {
        get { textView.string }
        set { textView.string = newValue }
    }

    weak var delegate: NSTextViewDelegate? {
        get { textView.delegate }
        set { textView.delegate = newValue }
    }

    var isEditable: Bool {
        get { textView.isEditable }
        set { textView.isEditable = newValue; alphaValue = newValue ? 1 : 0.45 }
    }

    /// `mono`: Festbreitenschrift (Skripte).
    init(mono: Bool = false) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        textView.isRichText = false
        textView.allowsUndo = true
        textView.drawsBackground = false
        textView.font = mono ? .monospacedSystemFont(ofSize: 12, weight: .regular) : .systemFont(ofSize: 13)
        textView.textColor = GStyle.text
        textView.insertionPointColor = GStyle.accent
        textView.textContainerInset = NSSize(width: 4, height: 6)
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.isVerticallyResizable = true
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.onFocus = { [weak self] in self?.needsDisplay = true }
        scroll.documentView = textView
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scroll)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: topAnchor, constant: 2),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2),
        ])
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    required init?(coder: NSCoder) { fatalError() }

    override func setAccessibilityLabel(_ label: String?) { textView.setAccessibilityLabel(label) }
    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }

    override func draw(_ dirtyRect: NSRect) {
        let focused = window?.firstResponder === textView
        GStyle.drawField(bounds, hover: hovering ? 1 : 0, focused: focused,
                         fill: GStyle.alpha(GStyle.text, focused ? 0.03 : 0.05))
    }
}
