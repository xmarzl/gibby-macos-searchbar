import AppKit

/// Bewegung nur, wenn „Bewegung reduzieren“ aus ist. Überblendungen bleiben erlaubt.
@MainActor
enum Motion {
    static var reduced: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    static let fast: TimeInterval = 0.12

    /// Farbwechsel einer Layer-Eigenschaft weich überblenden.
    static func fadeColor(_ layer: CALayer, _ key: String, from old: CGColor?, to new: CGColor) {
        guard let old, old != new else { return }
        let a = CABasicAnimation(keyPath: key)
        a.fromValue = old
        a.toValue = new
        a.duration = fast
        layer.add(a, forKey: key)
    }
}

/// Oben-links-Koordinaten für einfaches Layout von oben nach unten.
final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

/// Basis für Views, die Layer-Farben aus dynamischen Theme-Farben setzen (live hell/dunkel).
class ThemedLayerView: NSView {
    override init(frame: NSRect) { super.init(frame: frame); wantsLayer = true }
    required init?(coder: NSCoder) { fatalError() }
    override var wantsUpdateLayer: Bool { true }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true }
    override func updateLayer() { effectiveAppearance.performAsCurrentDrawingAppearance { self.applyLayer() } }
    func applyLayer() {}
}

/// Tönung und Rand über dem Milchglas.
final class PanelFrameView: ThemedLayerView {
    var theme = Theme()
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func applyLayer() {
        guard let l = layer else { return }
        l.cornerRadius = theme.panelRadius
        l.backgroundColor = theme.panelTint.color.cgColor
        l.borderColor = theme.panelBorder.color.cgColor
        l.borderWidth = theme.borderWidth
    }
}

/// Schatten nur außerhalb der Panelform (Maske), damit er nicht durchs Glas scheint.
final class PanelShadowView: ThemedLayerView {
    var theme = Theme()
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func layout() { super.layout(); needsDisplay = true }
    override func applyLayer() {
        guard let l = layer else { return }
        let inner = bounds.insetBy(dx: margin, dy: margin)
        let path = CGPath(roundedRect: inner, cornerWidth: theme.panelRadius, cornerHeight: theme.panelRadius, transform: nil)
        l.shadowPath = path
        l.shadowColor = theme.panelShadow.color.cgColor
        l.shadowOpacity = 1
        l.shadowRadius = theme.shadowBlur
        l.shadowOffset = CGSize(width: 0, height: -theme.shadowOffsetY)
        let ring = CGMutablePath()
        ring.addRect(bounds)
        ring.addPath(path)
        let mask = CAShapeLayer()
        mask.path = ring
        mask.fillRule = .evenOdd
        l.mask = mask
    }
    /// Der Weichzeichner reicht etwa 3 × shadowRadius weit. Kleinerer Rand schneidet den Schatten hart ab.
    var margin: CGFloat { (3 * theme.shadowBlur + abs(theme.shadowOffsetY)).rounded(.up) }
}

/// Eine Trefferzeile: Icon, Titel, Untertitel, rechts Tastenhinweis.
final class ResultRowView: ThemedLayerView {
    private let theme: Theme
    private let iconView = NSImageView()
    private let title = NSTextField(labelWithString: "")
    private let subtitle = NSTextField(labelWithString: "")
    private let hint = NSTextField(labelWithString: "")
    var onClick: (() -> Void)?
    var itemID: String?
    private var isSelected = false
    private var isHovered = false

    init(theme: Theme) {
        self.theme = theme
        super.init(frame: .zero)
        iconView.imageScaling = .scaleProportionallyUpOrDown
        title.font = theme.font(theme.titleSize)
        title.lineBreakMode = .byTruncatingTail
        subtitle.font = theme.font(theme.subtitleSize)
        subtitle.lineBreakMode = .byTruncatingMiddle
        hint.font = theme.font(theme.hintSize, .medium)
        hint.alignment = .right
        for v in [iconView, title, subtitle, hint] { addSubview(v) }
        // VoiceOver: Zeile der Trefferliste, Label „Titel, Untertitel“
        setAccessibilityElement(true)
        setAccessibilityRole(.row)
    }
    required init?(coder: NSCoder) { fatalError() }

    func configure(title t: String, subtitle s: String, icon: NSImage?, hint h: String, selected: Bool) {
        title.stringValue = t
        subtitle.stringValue = s
        subtitle.isHidden = s.isEmpty
        iconView.image = icon
        // Symbol-Icons (Rechner, Websuche) tönen; App-Icons bleiben farbig.
        iconView.contentTintColor = icon?.isTemplate == true
            ? (selected ? theme.foreground(theme.selectionText) : theme.textPrimary.color) : nil
        hint.stringValue = h
        isSelected = selected
        // Auswahltext Schwarz oder Weiß nach Luminanz der Akzentfarbe (min. 4,5:1), Untertitel voll deckend
        title.textColor = selected ? theme.foreground(theme.selectionText) : theme.textPrimary.color
        subtitle.textColor = selected ? theme.foreground(theme.selectionSubtext) : theme.textSecondary.color
        hint.textColor = selected ? theme.foreground(theme.selectionHint) : theme.textHint.color
        setAccessibilityLabel(s.isEmpty ? t : t + ", " + s)
        setAccessibilitySelected(selected)
        needsDisplay = true
        needsLayout = true
    }

    /// Auswahl zeichnet `SelectionView` darunter; die Zeile selbst zeigt nur Hover.
    override func applyLayer() {
        guard let l = layer else { return }
        l.cornerRadius = theme.rowRadius
        let bg = isHovered && !isSelected ? theme.hoverBg.color.cgColor : NSColor.clear.cgColor
        Motion.fadeColor(l, "backgroundColor", from: l.backgroundColor, to: bg)
        l.backgroundColor = bg
    }

    func setHovered(_ on: Bool) {
        guard isHovered != on else { return }
        isHovered = on
        needsDisplay = true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { setHovered(true) }
    override func mouseExited(with event: NSEvent) { setHovered(false) }

    override func layout() {
        super.layout()
        let h = bounds.height, px = theme.rowPaddingX, icon = theme.iconSize
        iconView.frame = NSRect(x: px, y: (h - icon) / 2, width: icon, height: icon)
        hint.sizeToFit()
        let hw = hint.frame.width
        hint.frame = NSRect(x: bounds.width - px - hw, y: (h - hint.frame.height) / 2, width: hw, height: hint.frame.height)
        let tx = px + icon + theme.iconGap
        let tw = max(0, hint.frame.minX - theme.iconGap - tx)
        let th = title.intrinsicContentSize.height
        let sh = subtitle.isHidden ? 0 : subtitle.intrinsicContentSize.height
        let y0 = (h - th - sh) / 2 // nicht geflippt: unten beginnen
        subtitle.frame = NSRect(x: tx, y: y0, width: tw, height: sh)
        title.frame = NSRect(x: tx, y: y0 + sh, width: tw, height: th)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { onClick?() }
}

/// Auswahl-Hintergrund, gleitet zwischen den Zeilen.
final class SelectionView: ThemedLayerView {
    var theme = Theme()
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func applyLayer() {
        guard let l = layer else { return }
        l.cornerRadius = theme.rowRadius
        l.backgroundColor = theme.selectionBg.color.cgColor
    }
}

/// Zeile unter der Suchleiste, z. B. „Neues Update verfügbar“. Klick löst `onClick` aus.
final class NoticeLineView: NSView {
    private let theme: Theme
    private let icon = NSImageView()
    private let label = NSTextField(labelWithString: "")
    var onClick: (() -> Void)?

    init(theme: Theme, symbol: String) {
        self.theme = theme
        super.init(frame: .zero)
        icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: theme.statusSize, weight: .medium))
        icon.contentTintColor = theme.selectionBg.color
        label.font = theme.font(theme.statusSize, .medium)
        label.textColor = theme.statusText.color
        label.lineBreakMode = .byTruncatingTail
        addSubview(icon)
        addSubview(label)
    }
    required init?(coder: NSCoder) { fatalError() }

    var text: String {
        get { label.stringValue }
        set { label.stringValue = newValue; needsLayout = true }
    }

    override func layout() {
        super.layout()
        let h = bounds.height, s = icon.intrinsicContentSize, lh = label.intrinsicContentSize.height
        icon.frame = NSRect(x: 0, y: (h - s.height) / 2, width: s.width, height: s.height)
        let x = s.width + 6
        label.frame = NSRect(x: x, y: (h - lh) / 2, width: max(0, bounds.width - x), height: lh)
    }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { onClick?() }
}

/// gibby-Logo links in der Eingabezeile. Nur Deko: kein Klick, kein Fokus, kein Tooltip, für VoiceOver verborgen.
/// Nicht umgefärbt (kein Template); skaliert aus dem großen Original, daher auch in 2x/3x scharf.
final class InputLogoView: NSImageView {
    /// Logo.png aus dem App-Bundle. Nur Debug-Builds (Render-Harness): Pfad aus `GIBBY_LOGO_PATH`. Fehlt es: nil.
    static func load() -> NSImage? {
        #if DEBUG
        if let p = ProcessInfo.processInfo.environment["GIBBY_LOGO_PATH"], let img = NSImage(contentsOfFile: p) { return img }
        #endif
        return Bundle.main.image(forResource: "Logo")
    }

    init(logo: NSImage?) {
        super.init(frame: .zero)
        image = logo
        imageScaling = .scaleProportionallyUpOrDown
        isEditable = false
        refusesFirstResponder = true
        setAccessibilityElement(false)
        isHidden = logo == nil
    }
    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
