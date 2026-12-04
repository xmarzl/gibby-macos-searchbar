import AppKit
import GibbyCore

/// Feste Fußleiste des Einstellungsfensters: Version und Link (Zeile 1), Hinweis (Zeile 2).
/// Steht unter Seitenleiste und Inhalt über die volle Breite, scrollt nicht mit.
enum SettingsFooter {
    static let site = URL(string: "https://marcelldirbach.de")!
    static let height: CGFloat = 44

    /// Version aus dem Bundle (wie die Info-Seite).
    static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "–"
    }

    /// Zeile 1 mit eingesetzter Version, z. B. „gibby – Version 0.13.1 – marcelldirbach.de“.
    static func line1(version: String) -> String {
        S("footer.line1", ["version": version, "link": site.host ?? ""])
    }
}

/// Grund, dezente Trennlinie oben, zwei zentrierte Zeilen. VoiceOver: eine Gruppe mit beiden Zeilen.
@MainActor
final class SettingsFooterView: NSView {
    private let prefix = SettingsStyle.label("", size: 11, color: GStyle.secondary)
    private let suffix = SettingsStyle.label("", size: 11, color: GStyle.secondary)
    private let link = FooterLink()
    private let second = SettingsStyle.label("", size: 11, color: GStyle.secondary)

    init() {
        super.init(frame: .zero)
        let first = NSStackView(views: [prefix, link, suffix])
        first.spacing = 0
        first.alignment = .firstBaseline
        let lines = NSStackView(views: [first, second])
        lines.orientation = .vertical
        lines.alignment = .centerX
        lines.spacing = 1
        lines.translatesAutoresizingMaskIntoConstraints = false
        addSubview(lines)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: SettingsFooter.height),
            lines.centerXAnchor.constraint(equalTo: centerXAnchor),
            lines.centerYAnchor.constraint(equalTo: centerYAnchor),
            lines.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 12),
            lines.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -12),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        reload()
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Texte und Farben neu (Sprach- oder Theme-Wechsel).
    func reload() {
        let text = SettingsFooter.line1(version: SettingsFooter.version)
        let host = SettingsFooter.site.host ?? ""
        let r = text.range(of: host, options: .backwards)
        prefix.stringValue = r.map { String(text[..<$0.lowerBound]) } ?? text
        suffix.stringValue = r.map { String(text[$0.upperBound...]) } ?? ""
        link.title = r == nil ? "" : host
        link.isHidden = r == nil
        second.stringValue = S("footer.line2")
        for l in [prefix, suffix, second] { l.textColor = GStyle.secondary }
        // Alten Tooltip-Tracker lösen (der Bereich hält seinen Besitzer nicht), dann neu anhängen
        link.trackingAreas.filter { $0.owner !== link }.forEach { link.removeTrackingArea($0) }
        Tooltip.attach(S("footer.link.hint"), to: link)
        link.setAccessibilityHelp(S("footer.link.hint"))
        needsDisplay = true
        link.needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        // Nur die eigene Fläche: seit macOS 14 clippt NSView nicht mehr, dirtyRect kann über bounds hinausreichen
        // (sonst übermalt die Leiste Seitenleiste und Inhalt)
        GStyle.background.setFill()
        dirtyRect.intersection(bounds).fill()
        GStyle.separator.setFill()
        NSRect(x: 0, y: bounds.maxY - 1, width: bounds.width, height: 1).fill()
    }
}

/// Link „marcelldirbach.de“: öffnet die Seite im Standardbrowser. Unterstrichen, Hand-Cursor, Fokusrahmen.
@MainActor
final class FooterLink: GControl {
    private static let font = NSFont.systemFont(ofSize: 11)

    var title = "" {
        didSet { setAccessibilityLabel(title); invalidateIntrinsicContentSize(); needsDisplay = true }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityRole(.link)
        setAccessibilityURL(SettingsFooter.site)
        onAction = { NSWorkspace.shared.open(SettingsFooter.site) }
    }

    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize {
        let size = (title as NSString).size(withAttributes: [.font: Self.font])
        return NSSize(width: ceil(size.width) + 2 * Self.pad, height: ceil(size.height) + 2 * Self.pad)
    }

    override var firstBaselineOffsetFromTop: CGFloat { Self.pad + Self.font.ascender }

    override func draw(_ dirtyRect: NSRect) {
        let color = GStyle.mix(GStyle.secondary.usingColorSpace(.sRGB) ?? GStyle.secondary,
                               GStyle.text.usingColorSpace(.sRGB) ?? GStyle.text, hover)
        (title as NSString).draw(at: NSPoint(x: Self.pad, y: Self.pad), withAttributes: [
            .font: Self.font, .foregroundColor: color, .underlineStyle: NSUnderlineStyle.single.rawValue,
        ])
        drawFocus(body, radius: 3)
    }
}
