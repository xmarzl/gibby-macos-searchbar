import AppKit
import GibbyCore

// Offscreen-Renderer für die README-Animationen. Startet keine App, zeigt kein Fenster.
// Aufruf (über scripts/render-media.sh): media <Ausgabeordner> <Logo.png>; MEDIA_ONLY=szene,szene rendert nur diese.

@MainActor
enum Media {
    static let launcherWidth: CGFloat = 900
    static let top: CGFloat = 60
    static let tourSize = CGSize(width: 1040, height: 800)
    static let tourSpeed = 0.6
    static let gifWidth = 900

    static var composites: [String: CGImage] = [:]

    static func canvasSize(_ steps: [Step], _ bar: Bar) -> CGSize {
        var h: CGFloat = 0
        for s in steps {
            switch s.visual {
            case .window(_, _, let size, _, _, _, _): return CGSize(width: size.width + 120, height: size.height + 132)
            case .bar(let st, _, _): h = max(h, bar.height(st))
            default: break
            }
        }
        return CGSize(width: launcherWidth, height: (top + max(h, 200) + 92).rounded())
    }

    static func key(_ v: Visual) -> String {
        switch v {
        case .empty: "e"
        case .bar(let s, let a, let k): "b\(a)|\(k)|" + s.key
        case .large(let text): "l" + text
        case .window(let id, _, _, let p, let pressed, let a, _): "w\(id)|\(p.map { "\($0.x),\($0.y)" } ?? "-")|\(pressed)|\(a)"
        }
    }

    static func compose(_ v: Visual, canvas: CGSize, dark: Bool, bar: Bar) -> CGImage {
        let k = "\(canvas.width)x\(canvas.height)|" + key(v)
        if let hit = composites[k] { return hit }
        let img: CGImage
        switch v {
        case .empty:
            img = Paint.canvas(canvas, dark: dark) { _ in }
        case .bar(let s, let alpha, let scale):
            let panel = bar.image(s)
            let rect = CGRect(x: ((canvas.width - bar.width) / 2).rounded(), y: top, width: bar.width, height: bar.height(s))
            var shadow = CGColor(gray: 0, alpha: 0.35)
            bar.appearance.performAsCurrentDrawingAppearance { shadow = bar.theme.panelShadow.color.cgColor }
            img = Paint.canvas(canvas, dark: dark) { ctx in
                ctx.saveGState()
                if scale != 1 {
                    ctx.translateBy(x: rect.midX, y: rect.midY)
                    ctx.scaleBy(x: scale, y: scale)
                    ctx.translateBy(x: -rect.midX, y: -rect.midY)
                }
                ctx.setAlpha(alpha)
                ctx.beginTransparencyLayer(auxiliaryInfo: nil)
                Paint.shadow(ctx, rect, radius: bar.theme.panelRadius, color: shadow, blur: bar.theme.shadowBlur,
                             offset: bar.theme.shadowOffsetY)
                Paint.draw(ctx, panel, rect)
                ctx.endTransparencyLayer()
                ctx.restoreGState()
            }
        case .large(let text):
            let label = LargeLabel.image(text, screen: canvas, theme: bar.theme)
            img = Paint.canvas(canvas, dark: dark) { ctx in
                ctx.setFillColor(CGColor(gray: 0, alpha: 0.8))
                ctx.fill(CGRect(origin: .zero, size: canvas))
                Paint.draw(ctx, label.image, CGRect(x: (canvas.width - label.size.width) / 2, y: (canvas.height - label.size.height) / 2,
                                                    width: label.size.width, height: label.size.height))
            }
        case .window(let id, let image, let size, let pointer, let pressed, let alpha, let buttons):
            let rect = CGRect(x: ((canvas.width - size.width) / 2).rounded(), y: ((canvas.height - size.height) / 2 - 6).rounded(),
                              width: size.width, height: size.height)
            let baseKey = "\(canvas.width)x\(canvas.height)|base|\(id)|\(alpha)"
            let base = composites[baseKey] ?? Paint.canvas(canvas, dark: dark) { ctx in
                Paint.window(ctx, image, rect, dark: dark, buttons: buttons, alpha: alpha)
            }
            composites[baseKey] = base
            if let pointer {
                img = Paint.canvas(canvas, dark: dark) { ctx in
                    Paint.draw(ctx, base, CGRect(origin: .zero, size: canvas))
                    Paint.pointer(ctx, CGPoint(x: rect.minX + pointer.x, y: rect.minY + pointer.y), pressed: pressed)
                }
            } else {
                img = base
            }
        }
        composites[k] = img
        return img
    }

    static func even(_ v: CGFloat) -> Int { Int((v / 2).rounded()) * 2 }

    static func run(out: String, only: Set<String>?) {
        let outURL = URL(fileURLWithPath: out)
        let tour = only == nil
            ? MP4Writer(url: outURL.appendingPathComponent("gibby-tour.mp4"), width: even(tourSize.width * 1.5),
                        height: even(tourSize.height * 1.5), quality: 0.7)
            : nil
        var tourSeconds = 0.0
        for scene in Scenes.all where only?.contains(scene.name) ?? true {
            for dark in [true, false] {
                let ap = NSAppearance(named: dark ? .darkAqua : .aqua)!
                NSApplication.shared.appearance = ap
                let bar = Bar(dark: dark)
                let t = Timeline(dark: dark, bar: bar)
                scene.build(t)
                let canvas = canvasSize(t.steps, bar)
                let gifH = Int((canvas.height * CGFloat(gifWidth) / canvas.width).rounded())
                let gif = GIFWriter(width: gifWidth, height: gifH)
                let mp4 = dark ? MP4Writer(url: outURL.appendingPathComponent(scene.name + ".mp4"), width: even(canvas.width * 1.5),
                                           height: even(canvas.height * 1.5), quality: 0.7) : nil
                composites = [:]
                for s in t.steps {
                    let img = compose(s.visual, canvas: canvas, dark: dark, bar: bar)
                    gif.add(img, seconds: s.seconds, radius: Paint.cornerRadius * CGFloat(gifWidth) / canvas.width)
                    mp4?.add(img, seconds: s.seconds)
                    if dark, let tour {
                        tour.add(compose(s.visual, canvas: tourSize, dark: true, bar: bar), seconds: s.seconds * tourSpeed)
                        tourSeconds += s.seconds * tourSpeed
                    }
                }
                mp4?.finish()
                gif.write(to: outURL.appendingPathComponent("\(scene.name)-\(dark ? "dark" : "light").gif"))
                composites = [:]
                print(String(format: "%@ %@ %.1f s, %dx%d", scene.name, dark ? "dark" : "light", t.duration, Int(canvas.width), Int(canvas.height)))
            }
        }
        tour?.finish()
        if tour != nil { print(String(format: "gibby-tour %.1f s", tourSeconds)) }
    }
}

/// Große Schrift wie `LargeTypeWindow`: weiß, zentriert, umbrochen, so groß wie in 88 % × 80 % des Bildschirms passt.
@MainActor
enum LargeLabel {
    static func image(_ text: String, screen: CGSize, theme: Theme) -> (image: CGImage, size: CGSize) {
        let label = NSTextField(wrappingLabelWithString: text)
        label.textColor = .white
        label.alignment = .center
        label.isSelectable = false
        label.maximumNumberOfLines = 0
        label.lineBreakMode = .byWordWrapping
        let box = NSSize(width: screen.width * 0.88, height: screen.height * 0.8)
        func measure() -> NSSize {
            label.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: box.width, height: .greatestFiniteMagnitude)) ?? .zero
        }
        var lo: CGFloat = 18, hi: CGFloat = 280
        while hi - lo > 1 {
            let mid = ((lo + hi) / 2).rounded()
            label.font = theme.font(mid, .medium)
            let s = measure()
            if s.width <= box.width && s.height <= box.height { lo = mid } else { hi = mid }
        }
        label.font = theme.font(lo, .medium)
        let fit = measure()
        label.frame = NSRect(x: 0, y: 0, width: box.width, height: fit.height)
        return (Paint.snapshot(label), label.frame.size)
    }
}

MainActor.assumeIsolated {
    NSApplication.shared.setActivationPolicy(.prohibited)
    let args = CommandLine.arguments
    guard args.count >= 3 else { print("usage: media <out> <logo>"); exit(2) }
    Demo.setUp(logoPath: args[2])
    // Suchverlauf (ältere Eingaben zuerst aufgenommen, neueste oben)
    for q in ["wiki swift", "mail invoice", "= sqrt(144)"] { Demo.engine.recordHistory(q, item: nil) }
    SettingsWindowController.engine = Demo.engine
    let only = ProcessInfo.processInfo.environment["MEDIA_ONLY"].map { Set($0.split(separator: ",").map(String.init)) }
    Media.run(out: args[1], only: only)
    Demo.engine.flush()
}
