import CoreGraphics
import Foundation
import GibbyCore

// Selbsttests Phase 31 (P51): Prüfung der Suchleiste nach dem Anzeigen (PanelHealth). Reine Logik, ohne AppKit.

@MainActor func runCorePhase31() {
    print("== core (Phase 31)")
    // Bildschirme (Cocoa-Koordinaten): MacBook 1440×900 (Menüleiste 31, Dock 36), 2560×1440 mit Menüleiste 25,
    // zweiter Bildschirm links mit negativem Ursprung (1920×1080, ohne Menüleiste)
    let mac = CGRect(x: 0, y: 36, width: 1440, height: 833)
    let big = CGRect(x: 0, y: 0, width: 2560, height: 1415)
    let left = CGRect(x: -1920, y: -180, width: 1920, height: 1080)
    let body = CGRect(x: 340, y: 487, width: 760, height: 274)   // wie gibby auf dem MacBook (Rahmen ohne Schatten)

    func c(visible: Bool = true, space: Bool = true, occl: Bool = true, frame: CGRect = body, screen: CGRect = mac,
           covered: Int = 0, raised: Bool = false) -> PanelHealth.Check {
        PanelHealth.Check(isVisible: visible, onActiveSpace: space, occlusionVisible: occl, body: frame, visible: screen,
                          coveredBy: covered, raised: raised)
    }

    // Entscheidung
    let ok = PanelHealth.decide(c())
    check(ok.ok && ok.steps.isEmpty && ok.cause == nil, "p31: sichtbar, im Bild, vorn -> kein Eingriff")
    let occl = PanelHealth.decide(c(occl: false))
    check(occl.problems == [.occluded] && occl.steps == [.raiseLevel], "p31: verdeckt -> Ebene erhöhen")
    let covered = PanelHealth.decide(c(covered: 1))
    check(covered.problems == [.covered] && covered.steps == [.raiseLevel], "p31: fremdes Fenster gleicher Ebene davor -> Ebene erhöhen")
    let space = PanelHealth.decide(c(space: false, occl: false))
    check(space.cause == .offSpace && space.steps == [.raiseLevel], "p31: anderer Space (Vollbild) -> Ursache offSpace, Ebene erhöhen")
    let hidden = PanelHealth.decide(c(visible: false, space: false, occl: false))
    check(hidden.cause == .hidden && hidden.steps == [.raiseLevel], "p31: nicht geordnet -> Ursache hidden, Ebene erhöhen")
    let again = PanelHealth.decide(c(occl: false, raised: true))
    check(again.steps == [.activate], "p31: nach Erhöhung weiter verdeckt -> aktivieren")
    check(PanelHealth.decide(c(space: false, raised: true)).steps == [.activate], "p31: nach Erhöhung weiter auf anderem Space -> aktivieren")
    check(PanelHealth.decide(c(raised: true)).ok, "p31: nach Erhöhung sichtbar -> kein weiterer Eingriff")

    let outside = CGRect(x: 1200, y: 700, width: 760, height: 274)
    let off = PanelHealth.decide(c(frame: outside))
    check(off.problems == [.offscreen] && off.steps.count == 1, "p31: Rahmen außerhalb -> nur Rahmen korrigieren")
    if case .fixFrame(let r)? = off.steps.first {
        check(mac.contains(r) && r.size == outside.size, "p31: korrigierter Rahmen im sichtbaren Bereich, Größe gleich")
        check(PanelHealth.decide(c(frame: r)).ok, "p31: nach Korrektur kein Eingriff mehr (idempotent)")
    } else {
        check(false, "p31: Rahmen außerhalb -> fixFrame")
    }
    let both = PanelHealth.decide(c(occl: false, frame: outside))
    if case .fixFrame? = both.steps.first {
        check(both.steps.count == 2 && both.steps[1] == .raiseLevel, "p31: außerhalb und verdeckt -> erst Rahmen, dann Ebene")
    } else {
        check(false, "p31: außerhalb und verdeckt -> erst Rahmen, dann Ebene")
    }
    let nan = PanelHealth.decide(c(frame: CGRect(x: CGFloat.nan, y: 100, width: 760, height: 274)))
    if case .fixFrame(let r)? = nan.steps.first {
        check(nan.cause == .offscreen && mac.contains(r) && r.width == 760 && abs(r.midX - mac.midX) < 0.5,
              "p31: NaN-Rahmen -> mittig im sichtbaren Bereich")
    } else {
        check(false, "p31: NaN-Rahmen -> fixFrame")
    }
    let empty = PanelHealth.fit(CGRect(x: 10, y: 10, width: -5, height: 0), in: mac)
    check(empty.width >= 1 && empty.height >= 1 && mac.contains(empty), "p31: leerer/negativer Rahmen -> gültig im Bereich")

    // Frame-Korrektur auf verschiedenen Bildschirmen
    let cases: [(String, CGRect, CGRect)] = [
        ("1440×900 rechts unten raus", CGRect(x: 1000, y: -100, width: 760, height: 274), mac),
        ("1440×900 unter der Menüleiste", CGRect(x: 340, y: 800, width: 760, height: 274), mac),
        ("2560×1440 links raus", CGRect(x: -400, y: 600, width: 860, height: 400), big),
        ("2560×1440 oben in der Menüleiste", CGRect(x: 850, y: 1300, width: 860, height: 400), big),
        ("links negativ, Panel auf Hauptbildschirm", CGRect(x: 340, y: 487, width: 760, height: 274), left),
        ("links negativ, unten raus", CGRect(x: -1500, y: -400, width: 760, height: 274), left),
    ]
    for (name, frame, screen) in cases {
        let r = PanelHealth.fit(frame, in: screen)
        check(screen.contains(r) && r.size == frame.size, "p31: Korrektur \(name) -> ganz sichtbar, Größe gleich")
        check(PanelHealth.fit(r, in: screen) == r, "p31: Korrektur \(name) idempotent")
    }
    let inside = CGRect(x: -1500, y: 200, width: 760, height: 274)
    check(PanelHealth.fit(inside, in: left) == inside, "p31: Rahmen schon sichtbar (negativer Ursprung) bleibt unverändert")
    let huge = PanelHealth.fit(CGRect(x: -50, y: -50, width: 3000, height: 2000), in: mac)
    check(huge == mac && PanelHealth.fit(huge, in: mac) == huge, "p31: größer als der Bildschirm -> auf den Bereich begrenzt, idempotent")

    // Zielbildschirm über Anker/Maus
    let frames = [CGRect(x: 0, y: 0, width: 1440, height: 900), CGRect(x: -1920, y: -180, width: 1920, height: 1080)]
    check(PanelHealth.screenIndex(containing: CGPoint(x: 720, y: 761), frames: frames) == 0, "p31: Anker auf dem Hauptbildschirm")
    check(PanelHealth.screenIndex(containing: CGPoint(x: -960, y: 600), frames: frames) == 1, "p31: Anker auf dem linken Bildschirm (negativ)")
    check(PanelHealth.screenIndex(containing: CGPoint(x: 5000, y: 5000), frames: frames) == nil, "p31: Anker auf keinem Bildschirm -> nil")
    check(PanelHealth.screenIndex(containing: CGPoint(x: 720, y: 900), frames: frames) == 0, "p31: Anker genau an der Oberkante zählt")

    // Fenster davor (CGWindowList, Ursprung oben links): nur fremde, sichtbare, gleiche Ebene, schneidend
    let cg = PanelHealth.cgRect(body, primaryHeight: 900)
    check(cg == CGRect(x: 340, y: 139, width: 760, height: 274), "p31: Umrechnung in CG-Koordinaten")
    let me = 4711
    let above = [
        PanelHealth.WindowInfo(pid: 1, layer: 1000, bounds: CGRect(x: 0, y: 31, width: 1440, height: 833), alpha: 1),   // Overlay davor
        PanelHealth.WindowInfo(pid: 2, layer: 1000, bounds: CGRect(x: 660, y: 828, width: 120, height: 72), alpha: 1),  // klein, schneidet nicht
        PanelHealth.WindowInfo(pid: 3, layer: 1000, bounds: CGRect(x: 0, y: 0, width: 1440, height: 900), alpha: 0),    // unsichtbar
        PanelHealth.WindowInfo(pid: me, layer: 1000, bounds: cg, alpha: 1),                                              // eigenes
        PanelHealth.WindowInfo(pid: 5, layer: 2147483630, bounds: CGRect(x: 700, y: 200, width: 28, height: 28), alpha: 1), // Cursor
    ]
    check(PanelHealth.covering(above, panel: cg, layer: 1000, ownPID: me) == 1, "p31: genau ein fremdes Fenster gleicher Ebene davor")
    check(PanelHealth.covering(Array(above.dropFirst()), panel: cg, layer: 1000, ownPID: me) == 0, "p31: ohne Overlay vorn -> 0")
    check(PanelHealth.covering(above, panel: cg, layer: 1500, ownPID: me) == 0, "p31: nach Erhöhung auf 1500 zählt Ebene 1000 nicht")

    // Logzeile: nur Zahlen und Zustände
    let line = PanelHealth.describe(c(space: false, occl: false, frame: CGRect(x: CGFloat.nan, y: 1, width: 2, height: 3)), level: 1000, after: 150)
    check(line == "t=150ms visible=1 space=0 occl=0 covered=0 level=1000 raised=0 frame=nan,1,2,3 screen=0,36,1440,833",
          "p31: Logzeile mit Zahlen (\(line))")
    check(PanelHealth.Problem.allCases.count == 5, "p31: fünf Ursachen")
}
