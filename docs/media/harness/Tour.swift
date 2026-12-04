import AppKit
import GibbyCore

/// Rechte für die Demo (render-media.sh leitet `Permission.isGranted` hierher um, keine echte TCC-Abfrage).
enum MediaDemo {
    nonisolated(unsafe) static var states: [Permission: Bool] = [:]
    nonisolated static func granted(_ p: Permission) -> Bool { states[p] ?? true }
}

/// Fenster-Szenen: Einstellungen (echter `SettingsFrameController`) und Einrichtungsassistent (echte `SetupView`).
@MainActor
enum Tour {
    static func pump(_ s: Double) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }

    /// Alle Unter-Views eines Typs, Ursprung oben links im `root`.
    static func find<T: NSView>(_ type: T.Type, in root: NSView) -> [(view: T, rect: CGRect)] {
        var out: [(T, CGRect)] = []
        func walk(_ v: NSView) {
            if let t = v as? T, !t.isHiddenOrHasHiddenAncestor {
                var r = t.convert(t.bounds, to: root)
                if !root.isFlipped { r.origin.y = root.bounds.height - r.maxY }
                out.append((t, r))
            }
            v.subviews.forEach(walk)
        }
        walk(root)
        return out
    }

    /// Zeiger gleitet zu `to` (ease in/out), dann Klick (kurz gedrückt).
    @MainActor final class Pointer {
        let t: Timeline
        var at: CGPoint
        let size: CGSize
        var image: CGImage
        var id: String
        let buttons: [Bool]
        init(_ t: Timeline, at: CGPoint, size: CGSize, image: CGImage, id: String, buttons: [Bool]) {
            self.t = t; self.at = at; self.size = size; self.image = image; self.id = id; self.buttons = buttons
        }
        func frame(_ s: Double, pressed: Bool = false, alpha: CGFloat = 1, pointer: Bool = true) {
            t.add(.window(id: id, image: image, size: size, pointer: pointer ? at : nil, pressed: pressed, alpha: alpha,
                          buttons: buttons), s)
        }
        func move(to p: CGPoint, duration: Double = 0.5) {
            let n = max(2, Int(duration * 30))
            let from = at
            for i in 1...n {
                let x = Double(i) / Double(n), e = x < 0.5 ? 2 * x * x : 1 - pow(-2 * x + 2, 2) / 2
                at = CGPoint(x: from.x + (p.x - from.x) * e, y: from.y + (p.y - from.y) * e)
                frame(duration / Double(n))
            }
        }
        func click() { frame(0.12, pressed: true) }
        func update(_ img: CGImage, _ newID: String) { image = img; id = newID }
    }

    static func settings(_ t: Timeline) {
        MediaDemo.states = [:]
        ConfigStore.shared.update { $0.theme = "system" }
        var ap = t.bar.appearance
        let size = NSSize(width: 900, height: 600 + SettingsFooter.height)
        let fc = SettingsFrameController()
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: true)
        window.appearance = ap
        window.titlebarAppearsTransparent = true
        window.contentViewController = fc
        window.setContentSize(size)
        fc.view.wantsLayer = true
        /// Wie `SettingsWindowController.applyTheme` und dessen Config-Beobachter: Erscheinungsbild, Grund, Seiten neu.
        func applyTheme() {
            GStyle.reload()
            window.appearance = GStyle.theme.nsAppearance ?? t.bar.appearance
            ap = window.appearance!
            ap.performAsCurrentDrawingAppearance { fc.view.layer?.backgroundColor = GStyle.background.cgColor }
            fc.root.languageChanged()
            fc.footer.reload()
            fc.root.refresh()
        }
        applyTheme()
        var n = 0
        func snap() -> (CGImage, String) {
            pump(0.4)
            fc.view.layoutSubtreeIfNeeded()
            var img: CGImage!
            ap.performAsCurrentDrawingAppearance { img = Paint.snapshot(fc.view) }
            n += 1
            return (img, "settings-\(t.dark)-\(n)")
        }
        func row(_ pane: SettingsPane) -> CGPoint {
            guard let table = find(NSTableView.self, in: fc.view).first, let i = SettingsPane.allCases.firstIndex(of: pane) else {
                fatalError("Seitenleiste nicht gefunden")
            }
            var r = table.view.convert(table.view.rect(ofRow: i), to: fc.view)
            if !fc.view.isFlipped { r.origin.y = fc.view.bounds.height - r.maxY }
            return CGPoint(x: r.minX + 70, y: r.midY + 2)
        }
        fc.root.select("overview")
        var (img, id) = snap()
        let p = Pointer(t, at: CGPoint(x: 560, y: 380), size: size, image: img, id: id, buttons: [true, true, true])
        for (i, a) in [0.3, 0.6, 0.85].enumerated() { _ = i; p.frame(0.04, alpha: a, pointer: false) }
        p.frame(1.6)
        for pane in [SettingsPane.general, .features, .appearance] {
            p.move(to: row(pane)); p.click()
            fc.root.select(pane.rawValue)
            (img, id) = snap(); p.update(img, id)
            p.frame(pane == .features ? 1.5 : 1.2)
        }
        // Theme-Galerie: Karten „Light“ und „Dark“ anklicken (wie ThemeCard.onClick)
        let cards = find(NSView.self, in: fc.view).filter { String(describing: type(of: $0.view)).contains("ThemeCard") }
        let ids = Theme.presets.map(\.id) + ["custom"]
        for preset in t.dark ? ["hell", "dunkel"] : ["dunkel", "hell"] {
            guard let i = ids.firstIndex(of: preset), cards.indices.contains(i) else { fatalError("Theme-Karte \(preset) fehlt") }
            let r = cards[i].rect
            p.move(to: CGPoint(x: r.midX, y: r.midY), duration: 0.45); p.click()
            ConfigStore.shared.update { $0.theme = preset }
            applyTheme()
            (img, id) = snap(); p.update(img, id)
            p.frame(1.0)
        }
        for pane in [SettingsPane.mail, .passwords, .info] {
            p.move(to: row(pane)); p.click()
            fc.root.select(pane.rawValue)
            // Info-Seite prüft die Rechte beim Aktivieren des Fensters (hier: Demo-Werte, keine TCC-Abfrage)
            NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
            (img, id) = snap(); p.update(img, id)
            p.frame(pane == .info ? 2.2 : 1.4)
        }
        ConfigStore.shared.update { $0.theme = "system" }
        applyTheme()
    }

    static func setup(_ t: Timeline) {
        let ap = t.bar.appearance
        var states = Dictionary(uniqueKeysWithValues: Permission.active.map { ($0, false) })
        let v = SetupView(logo: Demo.logo, states: states)
        let root = FlippedView()
        root.appearance = ap
        root.wantsLayer = true
        ap.performAsCurrentDrawingAppearance { root.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor }
        root.addSubview(v)
        v.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            v.topAnchor.constraint(equalTo: root.topAnchor), v.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            v.leadingAnchor.constraint(equalTo: root.leadingAnchor), v.trailingAnchor.constraint(equalTo: root.trailingAnchor),
        ])
        let size = v.fittingSize
        root.frame = NSRect(origin: .zero, size: size)
        var n = 0
        func snap() -> (CGImage, String) {
            pump(0.4)
            root.layoutSubtreeIfNeeded()
            var img: CGImage!
            ap.performAsCurrentDrawingAppearance { img = Paint.snapshot(root) }
            n += 1
            return (img, "setup-\(t.dark)-\(n)")
        }
        var (img, id) = snap()
        let p = Pointer(t, at: CGPoint(x: size.width * 0.55, y: size.height * 0.3), size: size, image: img, id: id,
                        buttons: [true, false, false])
        t.empty(0.3)
        for a in [0.3, 0.6, 0.85] { p.frame(0.04, alpha: a, pointer: false) }
        p.frame(1.6)
        for perm in Permission.active where !perm.isOptional {
            let allow = find(GButton.self, in: root).filter { $0.view.title == L10n.t("app.setup.allow") }
            guard let target = allow.min(by: { $0.rect.minY < $1.rect.minY }) else { break }
            p.move(to: CGPoint(x: target.rect.midX, y: target.rect.midY), duration: 0.4); p.click()
            states[perm] = true
            v.update(states)
            (img, id) = snap(); p.update(img, id)
            p.frame(0.6)
        }
        guard let done = find(GButton.self, in: root).first(where: { $0.view.title == L10n.t("app.setup.done") }) else {
            fatalError("Fertig fehlt")
        }
        p.move(to: CGPoint(x: done.rect.midX, y: done.rect.midY), duration: 0.45); p.frame(0.5); p.click()
        t.empty(0.8)
    }
}
