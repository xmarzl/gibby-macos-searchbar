import CoreGraphics
import Foundation

/// Prüfung der Suchleiste kurz nach dem Anzeigen (150 ms, 600 ms) und die Korrektur, wenn sie nicht sichtbar ist.
/// Reine Logik ohne AppKit. Rechtecke in Cocoa-Bildschirmkoordinaten (Ursprung unten links), außer `cgRect`/`covering`.
public enum PanelHealth {
    /// Gründe, warum die Leiste nicht (ganz) sichtbar ist. Reihenfolge = Priorität für die Kurzursache.
    public enum Problem: String, CaseIterable, Sendable {
        /// Fenster nicht geordnet (`isVisible` false), obwohl die Leiste offen sein soll.
        case hidden
        /// Fenster steht auf einem anderen Space (z. B. Vollbild-Space einer anderen App).
        case offSpace
        /// macOS meldet keinen sichtbaren Teil (`occlusionState` ohne `.visible`).
        case occluded
        /// Ein anderes Fenster gleicher Ebene steht davor und überdeckt die Leiste.
        case covered
        /// Rahmen ragt aus dem sichtbaren Bereich des Zielbildschirms oder ist ungültig (NaN, leer).
        case offscreen
    }

    /// Korrekturschritte, in dieser Reihenfolge auszuführen.
    public enum Step: Equatable, Sendable {
        /// Rahmen (ohne Schattenrand) auf diesen Wert setzen.
        case fixFrame(CGRect)
        /// Ebene auf 1500 (assistiveTechHigh), auf den aktiven Space holen, erneut nach vorn.
        case raiseLevel
        /// App aktivieren und Leiste als Schlüsselfenster nach vorn.
        case activate
    }

    /// Messwerte einer Prüfung. `body`: Panelrahmen ohne Schattenrand; `visible`: visibleFrame des Zielbildschirms;
    /// `coveredBy`: Fenster gleicher Ebene davor, die die Leiste schneiden; `raised`: Ebene in dieser Anzeige schon erhöht.
    public struct Check: Equatable, Sendable {
        public var isVisible: Bool
        public var onActiveSpace: Bool
        public var occlusionVisible: Bool
        public var body: CGRect
        public var visible: CGRect
        public var coveredBy: Int
        public var raised: Bool
        public init(isVisible: Bool, onActiveSpace: Bool, occlusionVisible: Bool, body: CGRect, visible: CGRect,
                    coveredBy: Int, raised: Bool) {
            self.isVisible = isVisible; self.onActiveSpace = onActiveSpace; self.occlusionVisible = occlusionVisible
            self.body = body; self.visible = visible; self.coveredBy = coveredBy; self.raised = raised
        }
    }

    public struct Decision: Equatable, Sendable {
        public var problems: [Problem]
        public var steps: [Step]
        public var ok: Bool { problems.isEmpty }
        /// Wichtigster Grund (für Log und Einstellungen), nil wenn alles in Ordnung.
        public var cause: Problem? { problems.first }
    }

    /// Nur eingreifen, wenn eine Prüfung fehlschlägt. Rahmen außerhalb: korrigieren. Nicht sichtbar oder verdeckt:
    /// zuerst Ebene erhöhen, ist das in dieser Anzeige schon geschehen, die App aktivieren.
    public static func decide(_ c: Check) -> Decision {
        var problems: [Problem] = []
        if !c.isVisible { problems.append(.hidden) }
        if !c.onActiveSpace { problems.append(.offSpace) }
        if !c.occlusionVisible { problems.append(.occluded) }
        if c.coveredBy > 0 { problems.append(.covered) }
        let fitted = fit(c.body, in: c.visible)
        let offscreen = !same(fitted, c.body)
        if offscreen { problems.append(.offscreen) }
        var steps: [Step] = []
        if offscreen { steps.append(.fixFrame(fitted)) }
        if problems.contains(where: { $0 != .offscreen }) { steps.append(c.raised ? .activate : .raiseLevel) }
        return Decision(problems: problems, steps: steps)
    }

    /// Rahmen in den sichtbaren Bereich schieben, Größe behalten (größer als der Bereich: auf dessen Größe begrenzt).
    /// Ungültiger Rahmen (NaN, unendlich, leer): mittig im Bereich, gültige Maße bleiben, sonst 1 pt. Idempotent.
    /// Ungültiger Bereich (leer, NaN): Rahmen unverändert.
    public static func fit(_ r: CGRect, in vis: CGRect) -> CGRect {
        guard vis.width > 0, vis.height > 0, [vis.minX, vis.minY, vis.width, vis.height].allSatisfy(\.isFinite) else { return r }
        func size(_ v: CGFloat, _ limit: CGFloat) -> CGFloat { v.isFinite && v > 0 ? min(v, limit) : min(1, limit) }
        let w = size(r.width, vis.width), h = size(r.height, vis.height)
        guard r.origin.x.isFinite, r.origin.y.isFinite, r.width.isFinite, r.height.isFinite, r.width > 0, r.height > 0 else {
            return CGRect(x: vis.midX - w / 2, y: vis.midY - h / 2, width: w, height: h)
        }
        let x = min(max(r.minX, vis.minX), vis.maxX - w), y = min(max(r.minY, vis.minY), vis.maxY - h)
        return CGRect(x: x, y: y, width: w, height: h)
    }

    /// Index des Bildschirms, der den Punkt enthält (Rand unten/links inklusive), sonst nil.
    public static func screenIndex(containing p: CGPoint, frames: [CGRect]) -> Int? {
        frames.firstIndex { p.x >= $0.minX && p.x < $0.maxX && p.y >= $0.minY && p.y <= $0.maxY }
    }

    /// Cocoa-Rechteck in CGWindowList-Koordinaten (Ursprung oben links am Hauptbildschirm).
    public static func cgRect(_ r: CGRect, primaryHeight: Double) -> CGRect {
        CGRect(x: r.minX, y: primaryHeight - r.maxY, width: r.width, height: r.height)
    }

    /// Ein Fenster aus CGWindowListCopyWindowInfo (vor der Leiste, Reihenfolge vorn nach hinten).
    public struct WindowInfo: Equatable, Sendable {
        public var pid: Int
        public var layer: Int
        public var bounds: CGRect
        public var alpha: Double
        public init(pid: Int, layer: Int, bounds: CGRect, alpha: Double) {
            self.pid = pid; self.layer = layer; self.bounds = bounds; self.alpha = alpha
        }
    }

    /// Fremde, sichtbare Fenster gleicher (oder höherer) Ebene vor der Leiste, die sie schneiden.
    /// `above`: Fenster über der Leiste (CG-Koordinaten); Systemfenster ganz oben (Cursor, Menüleiste) zählen nicht.
    public static func covering(_ above: [WindowInfo], panel: CGRect, layer: Int, ownPID: Int) -> Int {
        above.filter { w in
            w.pid != ownPID && w.alpha > 0.05 && w.layer >= layer && w.layer < layer + 1000
                && w.bounds.intersection(panel).width * w.bounds.intersection(panel).height > 1
        }.count
    }

    /// Eine Zeile für das Log, nur Zahlen und Zustände.
    public static func describe(_ c: Check, level: Int, after ms: Int) -> String {
        func r(_ x: CGRect) -> String {
            [x.minX, x.minY, x.width, x.height].map { $0.isFinite ? String(Int($0.rounded())) : "nan" }.joined(separator: ",")
        }
        return "t=\(ms)ms visible=\(c.isVisible ? 1 : 0) space=\(c.onActiveSpace ? 1 : 0) occl=\(c.occlusionVisible ? 1 : 0) "
            + "covered=\(c.coveredBy) level=\(level) raised=\(c.raised ? 1 : 0) frame=\(r(c.body)) screen=\(r(c.visible))"
    }

    /// Gleich bis auf 0,5 pt; NaN ist nie gleich (ungültiger Rahmen wird immer korrigiert).
    private static func same(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.origin.x - b.origin.x) < 0.5 && abs(a.origin.y - b.origin.y) < 0.5
            && abs(a.width - b.width) < 0.5 && abs(a.height - b.height) < 0.5
    }
}
