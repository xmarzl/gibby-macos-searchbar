import Foundation
import GibbyCore

// Selbsttests Phase 28 (P48): Logo links in der Eingabezeile der Suchleiste. Reines Layout, ohne AppKit.

@MainActor func runCorePhase28() {
    print("== core (Phase 28)")
    // Defaults wie Theme(): Panel 760, Rand 10, Innenabstand 10, Zeile 52, Logo 22, Abstand 12
    func f(_ w: Double, icon: Bool, size: Double = 22, gap: Double = 12) -> InputLayout.Frames {
        InputLayout.frames(panelWidth: w, padding: 10, paddingX: 10, lineHeight: 52, fieldHeight: 36,
                           iconSize: size, iconGap: gap, hasIcon: icon)
    }
    let without = f(760, icon: false), with = f(760, icon: true)
    // Ohne Logo identisch zum bisherigen Layout
    check(without.icon == nil, "p28: ohne Logo kein Logorahmen")
    check(without.field == InputLayout.Rect(x: 20, y: 18, width: 720, height: 36), "p28: ohne Logo Feld wie bisher")
    // Mit Logo: rechte Kante gleich, linke Kante um Logo + Abstand verschoben, Höhe und y gleich
    check(with.field.maxX == without.field.maxX, "p28: Feldrechtskante unverändert")
    check(with.field.x == without.field.x + 22 + 12, "p28: Feldlinkskante um Logo + Abstand verschoben")
    check(with.field.y == without.field.y && with.field.height == without.field.height, "p28: Feldhöhe und -lage gleich")
    // Logo: links am bisherigen Innenabstand, vertikal mittig zur Zeile, quadratisch, kein Überlappen mit dem Feld
    if let i = with.icon {
        check(i.x == 20 && i.width == 22 && i.height == 22, "p28: Logo links am Innenabstand, 22 pt")
        check(i.y + i.height / 2 == 10 + 52 / 2, "p28: Logo vertikal mittig zur Eingabezeile")
        check(i.y + i.height / 2 == with.field.y + with.field.height / 2, "p28: Logo und Feld gleiche Mitte")
        check(i.maxX + 12 == with.field.x, "p28: Logo überlappt das Feld nicht")
    } else {
        check(false, "p28: mit Logo ein Logorahmen")
    }
    // Größe 0 (theme.json) wie ohne Logo
    check(f(760, icon: true, size: 0) == without, "p28: Logogröße 0 = kein Logo")
    // Großes Theme: 28 pt Logo, Feld rechts gleich
    let large = InputLayout.frames(panelWidth: 860, padding: 10, paddingX: 10, lineHeight: 60, fieldHeight: 43,
                                   iconSize: 28, iconGap: 12, hasIcon: true)
    check(large.field.maxX == 840 && large.field.x == 20 + 28 + 12, "p28: großes Theme rechts gleich, links um 40 pt")
    // Sehr schmales Panel: Feldbreite bleibt positiv
    for w in [0.0, 20, 40, 60, 80] {
        check(f(w, icon: true).field.width > 0 && f(w, icon: false).field.width > 0, "p28: Feldbreite positiv bei Panel \(Int(w))")
    }
}
