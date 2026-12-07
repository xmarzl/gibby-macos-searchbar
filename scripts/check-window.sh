#!/bin/bash
# Prüft das echte Einstellungsfenster offscreen (ohne App-Start, ohne sichtbares Fenster): rendert es hell und dunkel
# in Mindestgröße, 860×620 und 1000×700, dazu alle Seiten und die leere Einstellungssuche, und prüft, dass Seitenleiste
# und Inhalt nicht leer sind und die Fußleiste sichtbar ist. Setzt gespeicherte Rahmen älterer Versionen (zu klein,
# außerhalb des Bildschirms) und prüft die Korrektur. Schreibt nur nach $TMPDIR
# (eigenes HOME dort, Fensterrahmen wird nicht gespeichert).
# Exit 0 = alles gut, 1 = Fehler. Bilder: $TMPDIR/gibby-check-window/out
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK="${TMPDIR:-/tmp}/gibby-check-window"
rm -rf "$WORK"
mkdir -p "$WORK/out" "$WORK/src"
cd "$ROOT"
swift build -c release --product GibbyCore >/dev/null 2>&1 || swift build -c release >/dev/null
FILES=()
for f in Sources/Gibby/*.swift Sources/Gibby/Settings/*.swift Sources/Gibby/Setup/*.swift; do
  [ "$(basename "$f")" = "main.swift" ] && continue
  FILES+=("$f")
done

cat > "$WORK/src/main.swift" <<'SWIFT'
import AppKit
import GibbyCore

MainActor.assumeIsolated {
    AppText.register()
    let out = CommandLine.arguments[1]
    L10n.set(language: "de")
    SettingsWindowController.frameName = "" // nichts in die Benutzer-Defaults schreiben
    let ctl = SettingsWindowController.shared
    guard let window = ctl.window, let content = window.contentView,
          let root = window.contentViewController.flatMap({ find(SettingsRootController.self, in: $0) }) else {
        print("FAIL: Fenster oder SettingsRootController fehlt"); exit(1)
    }
    var failures: [String] = []
    /// Rahmen mindestens Mindestgröße und ganz im sichtbaren Bereich?
    func fitted(_ label: String) {
        let f = window.frame
        let vis = (window.screen ?? NSScreen.main)?.visibleFrame ?? f
        let ok = f.width >= window.minSize.width - 0.5 && f.height >= window.minSize.height - 0.5 && vis.contains(f.insetBy(dx: 1, dy: 1))
        print("\(ok ? "OK  " : "FAIL") \(label): \(f) sichtbar \(vis)")
        if !ok { failures.append(label) }
    }
    // Fenstergrund wie im echten Fenster (sonst bleiben Lücken im Bild transparent)
    content.wantsLayer = true
    content.layer?.backgroundColor = window.backgroundColor.cgColor
    func settle() {
        for _ in 0..<2 {
            window.layoutIfNeeded()
            content.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.03))
        }
    }
    /// Anteil der Pixel im Bereich (Punkte, Ursprung oben links), die deutlich von der häufigsten Farbe abweichen.
    func ink(_ rep: NSBitmapImageRep, _ r: NSRect, scale: CGFloat) -> Double {
        let x0 = Int(r.minX * scale), x1 = Int(r.maxX * scale), y0 = Int(r.minY * scale), y1 = Int(r.maxY * scale)
        guard x1 > x0, y1 > y0 else { return 0 }
        var px: [(Int, Int, Int)] = []
        var count: [Int: Int] = [:]
        for y in stride(from: max(0, y0), to: min(rep.pixelsHigh, y1), by: 2) {
            for x in stride(from: max(0, x0), to: min(rep.pixelsWide, x1), by: 2) {
                guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                let p = (Int(c.redComponent * 255), Int(c.greenComponent * 255), Int(c.blueComponent * 255))
                px.append(p)
                count[(p.0 / 8) << 10 | (p.1 / 8) << 5 | (p.2 / 8), default: 0] += 1
            }
        }
        guard let mode = count.max(by: { $0.value < $1.value })?.key, !px.isEmpty else { return 0 }
        let m = ((mode >> 10) * 8 + 4, ((mode >> 5) & 31) * 8 + 4, (mode & 31) * 8 + 4)
        let off = px.filter { abs($0.0 - m.0) + abs($0.1 - m.1) + abs($0.2 - m.2) > 60 }.count
        return Double(off) / Double(px.count)
    }
    /// Ganzes Fenster rendern und Bereiche prüfen: Seitenleiste links, Inhalt rechts, Fußleiste unten.
    func shoot(_ name: String, emptySearch: Bool = false) {
        settle()
        let rep = content.bitmapImageRepForCachingDisplay(in: content.bounds)!
        content.cacheDisplay(in: content.bounds, to: rep)
        try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "\(out)/\(name).png"))
        let w = content.bounds.width, h = content.bounds.height, foot = SettingsFooter.height
        let scale = CGFloat(rep.pixelsWide) / w
        let side = ink(rep, NSRect(x: 0, y: 40, width: 200, height: h - foot - 80), scale: scale)
        let main = ink(rep, NSRect(x: 260, y: 40, width: w - 280, height: h - foot - 80), scale: scale)
        let bar = ink(rep, NSRect(x: 0, y: h - foot + 2, width: w, height: foot - 2), scale: scale)
        // Leere Suche: Inhalt bleibt bewusst leer, der Hinweis steht in der Seitenleiste
        let ok = side > 0.01 && (emptySearch || main > 0.01) && bar > 0.003
        print(String(format: "%@ %@ %.0fx%.0f Seitenleiste %.3f Inhalt %.3f Fußleiste %.3f", ok ? "OK  " : "FAIL", name, w, h, side, main, bar))
        if !ok { failures.append(name) }
    }
    let sizes: [(String, NSSize)] = [("min", window.minSize), ("860x620", NSSize(width: 860, height: 620)),
                                     ("1000x700", NSSize(width: 1000, height: 700))]
    let pages = ["overview", "general", "features", "terminal", "workflows", "contacts", "music", "passwords", "exclusions",
                 "appearance", "advanced", "info", "mail", "translation", "dictionary", "websearch", "clipboard", "snippets"]
    for dark in [false, true] {
        let ap = NSAppearance(named: dark ? .darkAqua : .aqua)!
        let mode = dark ? "dark" : "light"
        NSApplication.shared.appearance = ap
        window.appearance = ap
        root.select("overview")
        for (label, size) in sizes {
            window.setContentSize(size)
            shoot("window-\(label)-\(mode)")
        }
        window.setContentSize(NSSize(width: 860, height: 620))
        for p in pages {
            root.select(p)
            shoot("page-\(p)-\(mode)")
        }
        root.filter("zzqxj-nichts")
        shoot("search-empty-\(mode)", emptySearch: true)
        root.filter("")
        root.select("overview")
    }
    // Gespeicherte Rahmen älterer Versionen (Format der Defaults): zu klein, außerhalb des Bildschirms -> korrigiert
    let vis = NSScreen.main?.visibleFrame ?? .zero
    for saved in ["-5000 9000 500 300 0 0 1440 869 ", "100 100 860 480 0 0 1440 869 ",
                  "\(Int(vis.maxX) - 300) \(Int(vis.maxY) - 200) 1000 700 0 0 1440 869 "] {
        window.setFrame(from: saved)
        ctl.fitFrame()
        fitted("gespeicherter Rahmen \"\(saved)\" korrigiert")
    }
    print(failures.isEmpty ? "PASS" : "FAIL: \(failures.joined(separator: ", "))")
    exit(failures.isEmpty ? 0 : 1)
}

@MainActor func find<T: NSViewController>(_ t: T.Type, in vc: NSViewController) -> T? {
    if let x = vc as? T { return x }
    for c in vc.children { if let x = find(t, in: c) { return x } }
    return nil
}
SWIFT

swiftc -O -I .build/release .build/release/libGibbyCore.a "${FILES[@]}" "$WORK/src/main.swift" -o "$WORK/gibby-window-check" 2>&1 \
  | grep -E 'error' && { echo "FAIL: Harness baut nicht"; exit 1; }
[ -x "$WORK/gibby-window-check" ] || { echo "FAIL: Harness fehlt"; exit 1; }
# Eigenes Zuhause in $WORK: Standardkonfiguration, Caches und Downloads landen nur dort
mkdir -p "$WORK/home"
cd "$WORK"
HOME="$WORK/home" CFFIXED_USER_HOME="$WORK/home" perl -e 'alarm 180; exec @ARGV' ./gibby-window-check "$WORK/out"
