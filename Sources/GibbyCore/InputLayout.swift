import Foundation

/// Eingabezeile der Suchleiste: links optional das Logo, daneben das Eingabefeld. Oben-links-Koordinaten, Punkte.
/// Rechte Feldkante und Panelbreite bleiben gleich; mit Logo wächst nur der Innenabstand links um Logo plus Abstand.
public enum InputLayout {
    public struct Rect: Equatable, Sendable {
        public var x, y, width, height: Double
        public init(x: Double, y: Double, width: Double, height: Double) {
            self.x = x; self.y = y; self.width = width; self.height = height
        }
        public var maxX: Double { x + width }
    }

    public struct Frames: Equatable, Sendable {
        public var icon: Rect?
        public var field: Rect
    }

    /// `padding`: Panelrand, `paddingX`: Innenabstand der Eingabe, `lineHeight`: Höhe der Eingabezeile,
    /// `fieldHeight`: Höhe des Textfelds (mittig in der Zeile). Feldbreite bleibt mindestens 1.
    public static func frames(panelWidth: Double, padding: Double, paddingX: Double, lineHeight: Double,
                              fieldHeight: Double, iconSize: Double, iconGap: Double, hasIcon: Bool) -> Frames {
        let left = padding + paddingX
        let right = panelWidth - padding - paddingX
        let show = hasIcon && iconSize > 0
        let icon: Rect? = show ? Rect(x: left, y: padding + (lineHeight - iconSize) / 2, width: iconSize, height: iconSize) : nil
        let x = show ? left + iconSize + iconGap : left
        let field = Rect(x: x, y: padding + (lineHeight - fieldHeight) / 2, width: max(1, right - x), height: fieldHeight)
        return Frames(icon: icon, field: field)
    }
}
