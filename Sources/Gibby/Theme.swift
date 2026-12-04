import AppKit
import GibbyCore

/// Farbwert je Erscheinungsbild. Werte: "#RRGGBB", "#RRGGBBAA" oder "accent" (macOS-Akzentfarbe).
struct ColorToken {
    var light: String
    var dark: String

    init(_ both: String) { light = both; dark = both }
    init(light: String, dark: String) { self.light = light; self.dark = dark }
    init(_ pair: ThemePalette.Pair) { light = pair.light; dark = pair.dark }

    /// Dynamische Farbe, wechselt live mit hell/dunkel.
    var color: NSColor {
        let l = ColorToken.parse(light) ?? .clear
        let d = ColorToken.parse(dark) ?? .clear
        return NSColor(name: nil) { ap in
            ap.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? d : l
        }
    }

    /// "auto" (Auswahltext) wird erst gegen die Auswahlfläche aufgelöst (`Theme.foreground(_:)`).
    static func parse(_ s: String) -> NSColor? {
        let v = s.trimmingCharacters(in: .whitespaces).lowercased()
        if v == "accent" { return .controlAccentColor }
        if v == "auto" { return .white }
        guard v.hasPrefix("#"), v.count == 7 || v.count == 9, let n = UInt64(v.dropFirst(), radix: 16) else { return nil }
        let rgba = v.count == 7 ? (n << 8) | 0xFF : n
        func c(_ shift: UInt64) -> CGFloat { CGFloat((rgba >> shift) & 0xFF) / 255 }
        return NSColor(srgbRed: c(24), green: c(16), blue: c(8), alpha: c(0))
    }
}

/// Alle Design-Werte des Panels. Defaults hier, Override per
/// `~/Library/Application Support/gibby/theme.json` (DTCG-ähnlich: Gruppen, optional `$value`).
/// Beispiel: `{"size": {"panel": {"width": {"$value": 800}}}, "color": {"selection": {"bg": {"light": "#3478F6", "dark": "accent"}}}}`
/// oder flach: `{"size.panel.width": 800}`.
struct Theme {
    // color: Werte der Vorlagen in `ThemePalette` (GibbyCore, Kontrast getestet)
    var panelTint = ColorToken(ThemePalette().panelTint)
    var panelBorder = ColorToken(ThemePalette().panelBorder)
    var panelShadow = ColorToken("#00000059")
    var textPrimary = ColorToken(ThemePalette().textPrimary)
    var textSecondary = ColorToken(ThemePalette().textSecondary)
    var textHint = ColorToken(ThemePalette().textHint)
    var selectionBg = ColorToken(ThemePalette().selectionBg)
    /// "auto": Schwarz oder Weiß nach Luminanz der Auswahlfläche (jede Akzentfarbe min. 4,5:1).
    var selectionText = ColorToken(ThemePalette().selectionText)
    var selectionSubtext = ColorToken(ThemePalette().selectionText)
    var selectionHint = ColorToken(ThemePalette().selectionText)
    var statusText = ColorToken(ThemePalette().statusText)
    var hoverBg = ColorToken(ThemePalette().hoverBg)
    /// Nicht-Text (Schalterspur aus, Feldränder) und an/aus.
    var control = ColorToken(ThemePalette().control)
    var on = ColorToken(ThemePalette().on)
    var off = ColorToken(ThemePalette().off)
    // radius, border, shadow
    var panelRadius: CGFloat = 14
    var rowRadius: CGFloat = 8
    var borderWidth: CGFloat = 1
    var shadowBlur: CGFloat = 24
    var shadowOffsetY: CGFloat = 8
    // font
    var fontFamily = ""          // leer = Systemschrift
    var inputSize: CGFloat = 30
    var titleSize: CGFloat = 17
    var subtitleSize: CGFloat = 12
    var hintSize: CGFloat = 13
    var statusSize: CGFloat = 12
    // space
    var panelPadding: CGFloat = 10
    var inputPaddingX: CGFloat = 10
    /// Abstand zwischen Logo und Text der Eingabe.
    var inputIconGap: CGFloat = 12
    var rowPaddingX: CGFloat = 10
    var iconGap: CGFloat = 10
    var listGap: CGFloat = 6
    // size
    var panelWidth: CGFloat = 760
    var inputHeight: CGFloat = 52
    /// Logo links in der Eingabe (etwa 75 % der Eingabeschrift), 0 = kein Logo.
    var inputIconSize: CGFloat = 22
    var rowHeight: CGFloat = 56
    var iconSize: CGFloat = 40
    var visibleRows: CGFloat = 9
    var statusHeight: CGFloat = 24
    // material
    var material = "popover"
    var materialOpacity: CGFloat = 1
    // appearance: "" = System, "light", "dark"
    var appearance = ""

    /// Gesendet nach Theme-Wechsel. Einstellungsfenster lesen dann `Theme.current` neu.
    static let didChange = Notification.Name("GibbyThemeDidChange")

    /// Farben einer Vorlage übernehmen.
    mutating func use(_ p: ThemePalette) {
        panelTint = ColorToken(p.panelTint)
        panelBorder = ColorToken(p.panelBorder)
        textPrimary = ColorToken(p.textPrimary)
        textSecondary = ColorToken(p.textSecondary)
        textHint = ColorToken(p.textHint)
        statusText = ColorToken(p.statusText)
        selectionBg = ColorToken(p.selectionBg)
        selectionText = ColorToken(p.selectionText)
        selectionSubtext = selectionText
        selectionHint = selectionText
        hoverBg = ColorToken(p.hoverBg)
        control = ColorToken(p.control)
        on = ColorToken(p.on)
        off = ColorToken(p.off)
    }

    /// Vordergrund auf der Auswahlfläche: "auto" = Schwarz/Weiß nach Luminanz (live bei Akzentwechsel).
    func foreground(_ token: ColorToken) -> NSColor {
        Theme.foreground(token, on: selectionBg.color)
    }

    /// Text auf einer Fläche: fester Wert des Tokens oder bei "auto" Schwarz/Weiß nach Luminanz der Fläche.
    static func foreground(_ token: ColorToken, on fill: NSColor) -> NSColor {
        let fixed = token.color
        return NSColor(name: nil) { ap in
            let auto = (ap.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? token.dark : token.light).lowercased() == "auto"
            guard auto else { return fixed }
            var out = NSColor.white
            ap.performAsCurrentDrawingAppearance {
                if let c = fill.usingColorSpace(.sRGB) {
                    let fg = Contrast.textOn(.init(Double(c.redComponent), Double(c.greenComponent), Double(c.blueComponent)))
                    out = fg == .white ? .white : .black
                }
            }
            return out
        }
    }

    // Lesbare Farben für das Einstellungsfenster (dynamisch hell/dunkel).
    var accent: NSColor { selectionBg.color }
    var text: NSColor { textPrimary.color }
    var secondaryText: NSColor { textSecondary.color }
    var radius: CGFloat { rowRadius }
    /// Deckender Grund: Panel-Tönung, wenn sie deckt, sonst Fensterfarbe.
    var background: NSColor {
        let t = panelTint
        if let l = ColorToken.parse(t.light), let d = ColorToken.parse(t.dark), l.alphaComponent == 1, d.alphaComponent == 1 {
            return t.color
        }
        return .windowBackgroundColor
    }
    /// Fläche für Karten und Felder: Grund leicht Richtung Text gemischt.
    var surface: NSColor {
        let bg = background, fg = text
        return NSColor(name: nil) { ap in
            var out = NSColor.gray
            ap.performAsCurrentDrawingAppearance {
                out = bg.blended(withFraction: 0.07, of: fg) ?? bg
            }
            return out
        }
    }

    var rowCount: Int { min(9, max(1, Int(visibleRows))) }

    func font(_ size: CGFloat, _ weight: NSFont.Weight = .regular) -> NSFont {
        if !fontFamily.isEmpty, let f = NSFont(name: fontFamily, size: size) { return f }
        return .systemFont(ofSize: size, weight: weight)
    }

    var nsAppearance: NSAppearance? {
        switch appearance {
        case "light": NSAppearance(named: .aqua)
        case "dark": NSAppearance(named: .darkAqua)
        default: nil
        }
    }

    var visualEffectMaterial: NSVisualEffectView.Material {
        switch material {
        case "hudWindow": .hudWindow
        case "menu": .menu
        case "sidebar": .sidebar
        case "sheet": .sheet
        case "windowBackground": .windowBackground
        case "underWindowBackground": .underWindowBackground
        case "fullScreenUI": .fullScreenUI
        default: .popover
        }
    }

    // MARK: Vorlagen

    /// Theme laut config.theme: Vorlage, "custom" = theme.json, unbekannt = System.
    /// „Kontrast erhöhen“ des Systems: Farben wie „Hoher Kontrast“ (Größen und Erscheinungsbild bleiben).
    static var current: Theme {
        let id = ConfigStore.shared.config.theme
        if id == "custom" { return load(from: EngineConfig.default.dataDirectory.appendingPathComponent("theme.json")) }
        var t = presets.first { $0.id == id }?.theme ?? Theme()
        if increaseContrast, id != "hoher-kontrast", id != "farbenblind" { t.useHighContrast() }
        return t
    }

    /// Systemeinstellung „Kontrast erhöhen“.
    static var increaseContrast: Bool { NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast }

    /// Eingebaute Vorlagen. Namen über L10n (`app.theme.<id>`).
    static var presets: [(id: String, name: String, theme: Theme)] {
        ThemePalette.presetIDs.map { id in
            var t = Theme()
            t.use(ThemePalette.preset(id))
            switch id {
            case "hell": t.appearance = "light"
            case "dunkel": t.appearance = "dark"
            case "hoher-kontrast": t.borderWidth = 2
            case "gross": t.useLarge()
            default: break
            }
            return (id: id, name: L10n.t("app.theme." + id), theme: t)
        }
    }

    private mutating func useHighContrast() {
        var p = ThemePalette()
        p.useHighContrast()
        use(p)
        borderWidth = max(borderWidth, 2)
    }

    private mutating func useLarge() {
        var t = self
        t.panelWidth = 860
        t.inputSize = 36
        t.inputHeight = 60
        t.inputIconSize = 28
        t.titleSize = 21
        t.subtitleSize = 15
        t.hintSize = 15
        t.statusSize = 15
        t.statusHeight = 30
        t.rowHeight = 66
        t.iconSize = 46
        self = t
    }

    // MARK: Laden

    static func load(from url: URL) -> Theme {
        var theme = Theme()
        guard let data = try? Data(contentsOf: url) else { return theme }
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            FileHandle.standardError.write(Data("gibby: theme.json ungültig, nutze Defaults\n".utf8))
            return theme
        }
        var flat: [String: Any] = [:]
        flatten(obj, "", &flat)
        theme.apply(flat)
        return theme
    }

    private static func flatten(_ v: Any, _ path: String, _ out: inout [String: Any]) {
        if let d = v as? [String: Any], d["$value"] == nil, !isColorPair(d) {
            for (k, sub) in d where !k.hasPrefix("$") {
                flatten(sub, path.isEmpty ? k : path + "." + k, &out)
            }
        } else {
            out[path] = (v as? [String: Any])?["$value"] ?? v
        }
    }

    private static func isColorPair(_ d: [String: Any]) -> Bool {
        !d.isEmpty && Set(d.keys).isSubset(of: ["light", "dark"])
    }

    /// Unbekannte oder ungültige Tokens werden ignoriert (Default bleibt).
    private mutating func apply(_ flat: [String: Any]) {
        let colors: [String: WritableKeyPath<Theme, ColorToken>] = [
            "color.panel.tint": \.panelTint,
            "color.panel.border": \.panelBorder,
            "color.panel.shadow": \.panelShadow,
            "color.text.primary": \.textPrimary,
            "color.text.secondary": \.textSecondary,
            "color.text.hint": \.textHint,
            "color.selection.bg": \.selectionBg,
            "color.selection.text": \.selectionText,
            "color.selection.subtext": \.selectionSubtext,
            "color.selection.hint": \.selectionHint,
            "color.status.text": \.statusText,
            "color.hover.bg": \.hoverBg,
            "color.control": \.control,
            "color.on": \.on,
            "color.off": \.off,
        ]
        let numbers: [String: WritableKeyPath<Theme, CGFloat>] = [
            "radius.panel": \.panelRadius,
            "radius.row": \.rowRadius,
            "border.panel.width": \.borderWidth,
            "shadow.panel.blur": \.shadowBlur,
            "shadow.panel.offsetY": \.shadowOffsetY,
            "font.input.size": \.inputSize,
            "font.title.size": \.titleSize,
            "font.subtitle.size": \.subtitleSize,
            "font.hint.size": \.hintSize,
            "font.status.size": \.statusSize,
            "space.panel.padding": \.panelPadding,
            "space.input.paddingX": \.inputPaddingX,
            "space.input.iconGap": \.inputIconGap,
            "space.row.paddingX": \.rowPaddingX,
            "space.row.iconGap": \.iconGap,
            "space.list.gap": \.listGap,
            "size.panel.width": \.panelWidth,
            "size.input.height": \.inputHeight,
            "size.input.icon": \.inputIconSize,
            "size.row.height": \.rowHeight,
            "size.row.icon": \.iconSize,
            "size.list.visibleRows": \.visibleRows,
            "size.status.height": \.statusHeight,
            "material.opacity": \.materialOpacity,
        ]
        let strings: [String: WritableKeyPath<Theme, String>] = [
            "font.family": \.fontFamily,
            "material.name": \.material,
            "appearance": \.appearance,
        ]
        for (key, value) in flat {
            if let kp = colors[key] {
                if let s = value as? String, ColorToken.parse(s) != nil {
                    self[keyPath: kp] = ColorToken(s)
                } else if let d = value as? [String: Any] {
                    if let l = d["light"] as? String, ColorToken.parse(l) != nil { self[keyPath: kp].light = l }
                    if let k = d["dark"] as? String, ColorToken.parse(k) != nil { self[keyPath: kp].dark = k }
                }
            } else if let kp = numbers[key], let n = value as? NSNumber, n.doubleValue >= 0 {
                self[keyPath: kp] = CGFloat(n.doubleValue)
            } else if let kp = strings[key], let s = value as? String {
                self[keyPath: kp] = s
            }
        }
    }
}
