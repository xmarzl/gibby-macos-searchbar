import Foundation

/// Kontrast nach WCAG 2.x: relative Luminanz, Verhältnis, Textfarbe zu einer Fläche. Reine Funktionen, testbar.
public enum Contrast {
    /// Mindestwerte: Text 4,5:1, Nicht-Text (Schalter, Feldränder) 3:1.
    public static let text = 4.5
    public static let nonText = 3.0

    public struct RGBA: Equatable, Sendable {
        public var r, g, b, a: Double
        public init(_ r: Double, _ g: Double, _ b: Double, _ a: Double = 1) { self.r = r; self.g = g; self.b = b; self.a = a }
        public static let white = RGBA(1, 1, 1)
        public static let black = RGBA(0, 0, 0)
    }

    /// "#RRGGBB" oder "#RRGGBBAA", sonst nil.
    public static func parse(_ hex: String) -> RGBA? {
        let v = hex.trimmingCharacters(in: .whitespaces).lowercased()
        guard v.hasPrefix("#"), v.count == 7 || v.count == 9, let n = UInt64(v.dropFirst(), radix: 16) else { return nil }
        let x = v.count == 7 ? (n << 8) | 0xFF : n
        func c(_ s: UInt64) -> Double { Double((x >> s) & 0xFF) / 255 }
        return RGBA(c(24), c(16), c(8), c(0))
    }

    /// Farbe mit Deckkraft über einem deckenden Grund.
    public static func over(_ fg: RGBA, _ bg: RGBA) -> RGBA {
        func m(_ f: Double, _ b: Double) -> Double { f * fg.a + b * (1 - fg.a) }
        return RGBA(m(fg.r, bg.r), m(fg.g, bg.g), m(fg.b, bg.b))
    }

    /// Mischung (t = 0: a, t = 1: b), wie `Theme.surface`.
    public static func mix(_ a: RGBA, _ b: RGBA, _ t: Double) -> RGBA {
        RGBA(a.r + (b.r - a.r) * t, a.g + (b.g - a.g) * t, a.b + (b.b - a.b) * t)
    }

    public static func luminance(_ c: RGBA) -> Double {
        func l(_ v: Double) -> Double { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        return 0.2126 * l(c.r) + 0.7152 * l(c.g) + 0.0722 * l(c.b)
    }

    /// Kontrastverhältnis 1…21. `fg` darf durchscheinen, `bg` muss deckend sein.
    public static func ratio(_ fg: RGBA, _ bg: RGBA) -> Double {
        let a = luminance(over(fg, bg)), b = luminance(bg)
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    /// Schwarz oder Weiß, je nachdem was auf `bg` mehr Kontrast hat (mindestens 4,58:1).
    public static func textOn(_ bg: RGBA) -> RGBA {
        ratio(.white, bg) >= ratio(.black, bg) ? .white : .black
    }

    /// Wählbare macOS-Akzentfarben (sRGB, hell / dunkel): Blau, Lila, Rosa, Rot, Orange, Gelb, Grün, Graphit.
    public static let systemAccents: [(name: String, light: String, dark: String)] = [
        ("blue", "#007AFF", "#0A84FF"), ("purple", "#953D96", "#A550A7"), ("pink", "#F74F9E", "#F74F9E"),
        ("red", "#E0383E", "#FF5257"), ("orange", "#F7821B", "#F7821B"), ("yellow", "#FCB827", "#FFC600"),
        ("green", "#62BA46", "#62BA46"), ("graphite", "#989898", "#8C8C8C"),
    ]
}

/// Farbwerte einer Design-Vorlage je Erscheinungsbild. "accent" = macOS-Akzentfarbe,
/// "auto" (Auswahltext) = Schwarz oder Weiß nach Luminanz der Auswahlfläche.
public struct ThemePalette: Sendable {
    public struct Pair: Sendable, Equatable {
        public var light: String
        public var dark: String
        public init(_ both: String) { light = both; dark = both }
        public init(light: String, dark: String) { self.light = light; self.dark = dark }
        public func value(dark d: Bool) -> String { d ? dark : light }
    }

    public var panelTint = Pair("#00000000")
    public var panelBorder = Pair(light: "#00000014", dark: "#FFFFFF1F")
    public var textPrimary = Pair(light: "#000000E0", dark: "#FFFFFFEB")
    public var textSecondary = Pair(light: "#000000A3", dark: "#FFFFFFA3")
    public var textHint = Pair(light: "#000000A3", dark: "#FFFFFFA3")
    public var statusText = Pair(light: "#000000A3", dark: "#FFFFFFA3")
    public var selectionBg = Pair("accent")
    public var selectionText = Pair("auto")
    public var hoverBg = Pair(light: "#0000000F", dark: "#FFFFFF17")
    /// Nicht-Text: Schalterspur aus, Feldränder (min. 3:1).
    public var control = Pair(light: "#0000007A", dark: "#FFFFFF70")
    /// An/aus (Text „Nachfragen“, destruktive Buttons), min. 4,5:1.
    public var on = Pair(light: "#16692B", dark: "#32D74B")
    public var off = Pair(light: "#B3261E", dark: "#FF9B93")

    public init() {}

    /// IDs der eingebauten Vorlagen (Namen über L10n `app.theme.<id>`).
    public static let presetIDs = ["system", "hell", "dunkel", "hoher-kontrast", "farbenblind", "gross"]

    /// Farben einer Vorlage. Unbekannt = System.
    public static func preset(_ id: String) -> ThemePalette {
        var p = ThemePalette()
        switch id {
        case "hoher-kontrast": p.useHighContrast()
        case "farbenblind":
            // Okabe-Ito: Blau #0072B2 und Orange statt Rot/Grün, deckender Grund
            p.panelTint = Pair(light: "#FFFFFF", dark: "#1A1A1A")
            p.panelBorder = Pair(light: "#0072B2", dark: "#E69F00")
            p.textPrimary = Pair(light: "#000000", dark: "#FFFFFF")
            p.textSecondary = Pair(light: "#4D4D4D", dark: "#C8C8C8")
            p.textHint = p.textSecondary
            p.statusText = Pair(light: "#00639B", dark: "#E69F00")
            p.selectionBg = Pair("#0072B2")
            p.hoverBg = Pair(light: "#E69F0033", dark: "#E69F0040")
            p.control = Pair(light: "#00639B", dark: "#E69F00")
            p.on = Pair(light: "#00639B", dark: "#56B4E9")
            p.off = Pair(light: "#A35200", dark: "#E69F00")
        default: break
        }
        return p
    }

    /// Deckende Flächen, reines Schwarz/Weiß, kräftiger Rand. Auch für „Kontrast erhöhen“ des Systems.
    public mutating func useHighContrast() {
        panelTint = Pair(light: "#FFFFFF", dark: "#000000")
        panelBorder = Pair(light: "#000000", dark: "#FFFFFF")
        textPrimary = Pair(light: "#000000", dark: "#FFFFFF")
        textSecondary = Pair(light: "#333333", dark: "#D6D6D6")
        textHint = textSecondary
        statusText = textSecondary
        selectionBg = Pair(light: "#0040A0", dark: "#FFFFFF")
        hoverBg = Pair(light: "#00000026", dark: "#FFFFFF33")
        control = Pair(light: "#000000", dark: "#FFFFFF")
        on = Pair(light: "#0B5D1E", dark: "#5BE27A")
        off = Pair(light: "#8C1D18", dark: "#FF8A80")
    }

    /// Angenommener Fenstergrund ohne deckende Tönung (macOS-Fensterfarbe hell / dunkel).
    public static let windowBackground = Pair(light: "#ECECEC", dark: "#323232")

    /// Deckende Gründe, auf denen Text steht: Grund und Fläche (Grund 7 % Richtung Text, wie `Theme.surface`).
    public func backgrounds(dark: Bool) -> [Contrast.RGBA] {
        let window = Contrast.parse(Self.windowBackground.value(dark: dark)) ?? .white
        let tint = Contrast.parse(panelTint.value(dark: dark)) ?? Contrast.RGBA(0, 0, 0, 0)
        let bg = Contrast.over(tint, window)
        let fg = Contrast.over(Contrast.parse(textPrimary.value(dark: dark)) ?? .black, bg)
        return [bg, Contrast.mix(bg, fg, 0.07)]
    }

    /// Auswahlflächen: feste Farbe oder alle wählbaren Akzentfarben.
    public func selectionBackgrounds(dark: Bool) -> [Contrast.RGBA] {
        let v = selectionBg.value(dark: dark)
        if v == "accent" { return Contrast.systemAccents.compactMap { Contrast.parse(dark ? $0.dark : $0.light) } }
        return Contrast.parse(v).map { [$0] } ?? []
    }

    /// Auswahltext zur Fläche: "auto" = Schwarz/Weiß nach Luminanz, sonst der feste Wert.
    public func selectionForeground(on bg: Contrast.RGBA, dark: Bool) -> Contrast.RGBA {
        let v = selectionText.value(dark: dark)
        return v == "auto" ? Contrast.textOn(bg) : Contrast.parse(v) ?? Contrast.textOn(bg)
    }
}

/// Breiten einer Reiterleiste: nie kürzer als der Text. Fehlt Platz, fallen zuerst die Symbole weg;
/// reicht es dann noch nicht, bleibt die natürliche Breite (die Leiste meldet sie als Mindestbreite).
public enum TabLayout {
    /// `text`: Textbreiten inkl. Innenabstand, `icon`: Zusatzbreite je Symbol.
    public static func widths(text: [Double], icon: Double, available: Double) -> (widths: [Double], icons: Bool) {
        let withIcons = text.map { $0 + icon }
        let icons = withIcons.reduce(0, +) <= available
        let natural = icons ? withIcons : text
        let sum = natural.reduce(0, +)
        guard sum > 0, sum < available else { return (natural, icons) }
        let extra = (available - sum) / Double(natural.count)
        return (natural.map { $0 + extra }, icons)
    }

    /// Mindestbreite: alle Texte ohne Symbole.
    public static func minimumWidth(text: [Double]) -> Double { text.reduce(0, +) }
}

/// Regeln für globale Tastenkürzel.
public enum HotKeyRules {
    /// Abgelehnt: ohne Control/Option/Command, und nur Command plus einzelner Buchstabe, Ziffer oder Tab
    /// (Cmd+C, Cmd+V, Cmd+Q, Cmd+W … gehören den Apps). `modifiers`: "ctrl", "option", "shift", "cmd".
    public static func isAllowed(modifiers: Set<String>, key: String) -> Bool {
        guard !modifiers.isDisjoint(with: ["ctrl", "option", "cmd"]) else { return false }
        let single = key.count == 1 && key.allSatisfy { $0.isLetter || $0.isNumber }
        if modifiers == ["cmd"], single || key == "tab" { return false }
        return true
    }
}
