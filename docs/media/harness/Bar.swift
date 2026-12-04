import AppKit
import GibbyCore

/// Zustand der Suchleiste für ein Bild.
struct BarState {
    var query = ""
    var caret = true
    var results: [SearchResult] = []
    var selected = 0
    var status: String?
    var placeholder: String?

    var key: String {
        [query, caret ? "|" : "", String(selected), status ?? "", placeholder ?? "",
         results.map { $0.item.id + $0.item.title + $0.item.subtitle }.joined(separator: "\u{1}")].joined(separator: "\u{2}")
    }
}

/// Milchglas-Ersatz (NSVisualEffectView zeichnet offscreen nichts).
final class GlassView: NSView {
    var radius: CGFloat = 14
    override func draw(_ dirtyRect: NSRect) {
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        (dark ? NSColor(srgbRed: 0x23 / 255, green: 0x23 / 255, blue: 0x26 / 255, alpha: 0.86)
              : NSColor(srgbRed: 0xF7 / 255, green: 0xF7 / 255, blue: 0xF9 / 255, alpha: 0.82)).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
    }
}

final class CaretView: NSView {
    var color = NSColor.controlAccentColor
    override func draw(_ dirtyRect: NSRect) { color.setFill(); bounds.fill() }
}

/// Suchleiste aus den echten Views der App (ResultRowView, SelectionView, PanelFrameView, InputLogoView),
/// Layout wie `LauncherController.layoutPanel`. Ohne Panel/Fenster: nur Views, offscreen aufgenommen.
@MainActor
final class Bar {
    let theme = Theme()
    let appearance: NSAppearance
    private let root = FlippedView()
    private let glass = GlassView()
    private let frameView = PanelFrameView()
    private let content = FlippedView()
    private let input = NSTextField()
    private let status = NSTextField(labelWithString: "")
    private let selection = SelectionView()
    private let logo = InputLogoView(logo: Demo.logo)
    private let caret = CaretView()
    private var rows: [ResultRowView] = []
    private var cache: [String: CGImage] = [:]
    private var icons: [String: NSImage] = [:]

    init(dark: Bool) {
        appearance = NSAppearance(named: dark ? .darkAqua : .aqua)!
        root.appearance = appearance
        root.wantsLayer = true
        frameView.theme = theme
        glass.radius = theme.panelRadius
        selection.theme = theme
        input.isBordered = false
        input.drawsBackground = false
        input.focusRingType = .none
        input.font = theme.font(theme.inputSize, .light)
        input.textColor = theme.textPrimary.color
        input.cell?.usesSingleLineMode = true
        input.cell?.isScrollable = true
        status.font = theme.font(theme.statusSize)
        status.textColor = theme.statusText.color
        status.lineBreakMode = .byTruncatingTail
        content.addSubview(selection)
        for _ in 0..<theme.rowCount {
            let row = ResultRowView(theme: theme)
            row.isHidden = true
            rows.append(row)
            content.addSubview(row)
        }
        for v in [logo, input, status, caret] as [NSView] { content.addSubview(v) }
        for v in [glass, frameView, content] as [NSView] { root.addSubview(v) }
    }

    /// Höhe des Panels (ohne Schattenrand) für einen Zustand.
    func height(_ s: BarState) -> CGFloat {
        let t = theme, n = min(s.results.count, t.rowCount)
        let listTop = t.panelPadding + t.inputHeight + (n > 0 ? t.listGap : 0)
        return listTop + CGFloat(n) * t.rowHeight + t.panelPadding + (s.status != nil ? t.statusHeight : 0)
    }

    var width: CGFloat { theme.panelWidth }

    func image(_ s: BarState) -> CGImage {
        if let hit = cache[s.key] { return hit }
        let t = theme, w = t.panelWidth, h = height(s)
        let results = Array(s.results.prefix(t.rowCount))
        let n = results.count
        let listTop = t.panelPadding + t.inputHeight + (n > 0 ? t.listGap : 0)
        root.frame = NSRect(x: 0, y: 0, width: w, height: h)
        for v in [glass, frameView, content] as [NSView] { v.frame = root.bounds }
        input.stringValue = s.query
        input.placeholderAttributedString = s.placeholder.map {
            NSAttributedString(string: $0, attributes: [.font: input.font!, .foregroundColor: t.textSecondary.color])
        }
        let line = InputLayout.frames(panelWidth: Double(w), padding: Double(t.panelPadding), paddingX: Double(t.inputPaddingX),
                                      lineHeight: Double(t.inputHeight), fieldHeight: Double(input.intrinsicContentSize.height),
                                      iconSize: Double(t.inputIconSize), iconGap: Double(t.inputIconGap), hasIcon: logo.image != nil)
        func rect(_ r: InputLayout.Rect) -> NSRect { NSRect(x: r.x, y: r.y, width: r.width, height: r.height) }
        logo.frame = line.icon.map(rect) ?? .zero
        logo.isHidden = line.icon == nil
        input.frame = rect(line.field)
        for (i, row) in rows.enumerated() {
            row.frame = NSRect(x: t.panelPadding, y: listTop + CGFloat(i) * t.rowHeight, width: w - 2 * t.panelPadding, height: t.rowHeight)
            guard i < n else { row.isHidden = true; continue }
            let item = results[i].item
            row.isHidden = false
            row.configure(title: item.title, subtitle: item.subtitle, icon: icon(item),
                          hint: i == s.selected ? "↩" : "⌘\(i + 1)", selected: i == s.selected)
        }
        selection.isHidden = !results.indices.contains(s.selected)
        if !selection.isHidden { selection.frame = rows[s.selected].frame }
        status.isHidden = s.status == nil
        status.stringValue = s.status ?? ""
        let sh = status.intrinsicContentSize.height
        status.frame = NSRect(x: t.panelPadding + t.rowPaddingX, y: listTop + CGFloat(n) * t.rowHeight + (t.statusHeight - sh) / 2,
                              width: w - 2 * (t.panelPadding + t.rowPaddingX), height: sh)
        // Einfügemarke hinter dem Text (Feld-Editor gibt es offscreen nicht)
        caret.isHidden = !s.caret
        let font = input.font!
        let tw = (s.query as NSString).size(withAttributes: [.font: font]).width
        caret.frame = NSRect(x: input.frame.minX + 2 + tw + 1, y: input.frame.midY - font.pointSize * 0.62, width: 2,
                             height: font.pointSize * 1.24)
        appearance.performAsCurrentDrawingAppearance { caret.color = t.selectionBg.color.usingColorSpace(.sRGB) ?? .controlAccentColor }
        root.needsDisplay = true
        for v in rows { v.needsLayout = true; v.layoutSubtreeIfNeeded(); v.needsDisplay = true }
        var img: CGImage!
        appearance.performAsCurrentDrawingAppearance { img = Paint.snapshot(root) }
        cache[s.key] = img
        return img
    }

    /// Icon wie `LauncherController.icon(for:)`. Favicons lädt die Demo nicht (offline): Globus wie vor dem Laden.
    func icon(_ item: SearchItem) -> NSImage? {
        func cached(_ key: String, _ make: () -> NSImage?) -> NSImage? {
            if let hit = icons[key] { return hit }
            let img = make()
            icons[key] = img
            return img
        }
        if FaviconLoader.host(of: item) != nil {
            return cached("s:globe") { NSImage(systemSymbolName: "globe", accessibilityDescription: nil) }
        }
        switch item.icon {
        case .file(let path):
            // Safari liegt im Cryptex (/Applications/Safari.app ist ein Symlink): Icon des echten Bundles ohne Alias-Pfeil
            return cached("f:" + path) { NSWorkspace.shared.icon(forFile: URL(fileURLWithPath: path).resolvingSymlinksInPath().path) }
        case .symbol(let name): return cached("s:" + name) { NSImage(systemSymbolName: name, accessibilityDescription: nil) }
        case .terminal:
            return cached("t:terminal") {
                NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal").map { NSWorkspace.shared.icon(forFile: $0.path) }
            }
        case .web: return cached("s:globe") { NSImage(systemSymbolName: "globe", accessibilityDescription: nil) }
        case .app(let id):
            return cached("a:" + id) {
                NSWorkspace.shared.urlForApplication(withBundleIdentifier: id).map { NSWorkspace.shared.icon(forFile: $0.path) }
                    ?? NSImage(systemSymbolName: "doc.on.clipboard", accessibilityDescription: nil)
            }
        case .password:
            // Demo-Tresor: immer das Schlüsselsymbol der App (kein Hinweis auf installierte Passwort-Manager)
            return cached("s:key.fill") { NSImage(systemSymbolName: "key.fill", accessibilityDescription: nil) }
        case .thumbnail(let path):
            return cached("th:" + path) { NSImage(contentsOfFile: path) }
        }
    }
}
