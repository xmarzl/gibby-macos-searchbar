import AppKit
import ApplicationServices
import GibbyCore

/// Beobachtet `NSPasteboard.general.changeCount` (0,5 s, Timer mit Toleranz) und nimmt Änderungen in den Verlauf auf.
/// Läuft nur, wenn die Funktion an ist. Ausgeschlossene Typen und Apps werden geprüft, bevor der Inhalt gelesen wird.
@MainActor
final class ClipboardWatcher {
    static let shared = ClipboardWatcher()

    var store: ClipboardStore?
    private var timer: Timer?
    private var lastCount = NSPasteboard.general.changeCount
    /// Eigene Änderung (Eintrag oder Snippet einfügen): nicht erneut aufnehmen.
    private var skipCount: Int?
    private let queue = DispatchQueue(label: "gibby.clipboard.capture", qos: .utility)

    /// Startet oder stoppt nach `config.clipboard.enabled`.
    func update() {
        let on = ConfigStore.shared.config.clipboard.enabled && store != nil
        if on, timer == nil {
            lastCount = NSPasteboard.general.changeCount   // Vorhandenes beim Einschalten nicht aufnehmen
            let t = Timer(timeInterval: 0.5, repeats: true) { _ in MainActor.assumeIsolated { ClipboardWatcher.shared.poll() } }
            t.tolerance = 0.2
            RunLoop.main.add(t, forMode: .common)
            timer = t
        } else if !on, let t = timer {
            t.invalidate()
            timer = nil
        }
    }

    /// Nach einem eigenen Schreibvorgang aufrufen.
    func skipCurrent() { skipCount = NSPasteboard.general.changeCount }

    private func poll() {
        let pb = NSPasteboard.general
        let count = pb.changeCount
        guard count != lastCount else { return }
        lastCount = count
        guard count != skipCount, let store else { return }
        let cfg = ConfigStore.shared.config.clipboard
        let types = (pb.types ?? []).map(\.rawValue)
        let app = pb.string(forType: NSPasteboard.PasteboardType("org.nspasteboard.source"))
            ?? NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        guard !ClipboardStore.shouldIgnore(types: types, app: app, config: cfg) else { return }
        // Vorrang: Dateien, dann Text, dann Bild (Tabellen liefern Text und Bild, gemeint ist der Text)
        let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        if !urls.isEmpty {
            let paths = urls.map(\.path)
            queue.async { store.record(.files(paths), types: types, app: app, config: cfg) }
        } else if let text = pb.string(forType: .string), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            queue.async { store.record(.text(text), types: types, app: app, config: cfg) }
        } else if cfg.images, let data = pb.data(forType: .png) ?? pb.data(forType: .tiff) {
            let isPNG = pb.availableType(from: [.png]) != nil
            queue.async {
                guard let rep = NSBitmapImageRep(data: data),
                      let png = isPNG ? data : rep.representation(using: .png, properties: [:]) else { return }
                store.record(.image(png: png, width: rep.pixelsWide, height: rep.pixelsHigh), types: types, app: app, config: cfg)
            }
        }
    }
}

/// Geheimnisse (Passwort, Benutzername, Einmalcode) in die Zwischenablage: als verborgen markiert
/// (`org.nspasteboard.ConcealedType`, Verläufe speichern es nicht), nach `seconds` geleert, aber nur,
/// wenn seitdem niemand etwas anderes kopiert hat (`changeCount` noch unserer).
/// Nur dieser Mac (`currentHostOnly`): kein Universal Clipboard für Geheimnisse.
@MainActor
enum SecretPasteboard {
    /// `changeCount` und Anbieter nach dem letzten eigenen Kopieren, nil = nichts (mehr) von uns.
    private static var ours: (count: Int, provider: PasswordProviderID)?

    /// Hält die Zwischenablage noch ein Geheimnis von uns (Update wartet, sonst leert das Beenden es zu früh).
    static var isHolding: Bool { ours.map { NSPasteboard.general.changeCount == $0.count } ?? false }

    static func copy(_ value: String, provider: PasswordProviderID, clearAfter seconds: Int) {
        let pb = NSPasteboard.general
        pb.prepareForNewContents(with: .currentHostOnly)
        pb.setString(value, forType: .string)
        pb.setString("", forType: NSPasteboard.PasteboardType(SecretClipboard.concealedType))
        ClipboardWatcher.shared.skipCurrent()
        let count = pb.changeCount
        ours = (count, provider)
        DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(seconds)) {
            MainActor.assumeIsolated { if ours?.count == count { clearIfOurs() } }
        }
    }

    /// Leert die Zwischenablage, wenn sie noch unser Geheimnis hält (Ablauf, Sperren, Beenden).
    /// Mit `provider` nur, wenn das Geheimnis von diesem Anbieter stammt.
    static func clearIfOurs(provider: PasswordProviderID? = nil) {
        guard let (count, from) = ours, provider == nil || provider == from else { return }
        ours = nil
        if NSPasteboard.general.changeCount == count { NSPasteboard.general.clearContents() }
    }
}

/// Legt Verlaufseinträge und Snippets in die Zwischenablage und fügt sie in die vorige App ein (Cmd+V per CGEvent).
@MainActor
enum Paster {
    /// Schreibt den Inhalt der Aktion in die Zwischenablage. Rückgabe: Pfeil-links nach dem Einfügen ({cursor}),
    /// nil wenn es den Eintrag nicht mehr gibt.
    static func put(_ action: ItemAction, store: ClipboardStore) -> Int? {
        let pb = NSPasteboard.general
        switch action {
        case .clipboard(let id):
            guard let e = store.entry(id: id) else { return nil }
            switch e.kind {
            case .text:
                guard let text = store.text(e) else { return nil }
                pb.clearContents()
                pb.setString(text, forType: .string)
            case .files:
                pb.clearContents()
                pb.writeObjects(e.files.map { URL(fileURLWithPath: $0) as NSURL })
            case .image:
                guard let url = store.imageURL(e), let data = try? Data(contentsOf: url) else { return nil }
                pb.clearContents()
                pb.setData(data, forType: .png)
            }
            ClipboardWatcher.shared.skipCurrent()
            store.touch(id: id)
            return 0
        case .snippet(let id):
            guard let s = snippet(id) else { return nil }
            return write(Snippet.expand(s.text, clipboard: pb.string(forType: .string)))
        default:
            return nil
        }
    }

    private static func snippet(_ id: String) -> Snippet? {
        ConfigStore.shared.config.snippets.items.first { $0.id == id }
    }

    /// Eingesetzten Snippet-Text in die Zwischenablage, Rückgabe: Pfeil-links für `{cursor}`.
    private static func write(_ r: (text: String, cursorLeft: Int)) -> Int {
        let pb = NSPasteboard.general
        pb.clearContents()
        // Flüchtig markiert: Verlauf (auch fremder) nimmt eingefügte Snippets nicht auf
        pb.setString(r.text, forType: .string)
        pb.setString("", forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType"))
        ClipboardWatcher.shared.skipCurrent()
        return r.cursorLeft
    }

    /// Snippet mit `{workflow:…}`-Platzhalter (dann läuft `putSnippet` statt `put`).
    static func hasWorkflows(_ action: ItemAction) -> Bool {
        guard case .snippet(let id) = action, let s = snippet(id) else { return false }
        return !SnippetWorkflows.keywords(in: s.text).isEmpty
    }

    /// Wie `put` für ein Snippet mit Workflow-Platzhaltern: die Workflows laufen im Hintergrund (je höchstens 5 s, 10 KB),
    /// danach kommt der Text in die Zwischenablage. Fehler (aus, unbekannt, Zeitlimit): nichts eingefügt, Text in `done`.
    static func putSnippet(_ id: String, workflows store: WorkflowStore,
                           done: @escaping @MainActor (Result<Int, SnippetWorkflows.Failure>) -> Void) {
        // Gelöscht zwischen Auswahl und Lauf: leerer Text, der Aufrufer gibt nur einen Signalton
        guard let s = snippet(id) else { return done(.failure(.init(message: ""))) }
        let clipboard = NSPasteboard.general.string(forType: .string)
        let on = ConfigStore.shared.config.isEnabled(feature: "workflows")
        let all = store.items
        DispatchQueue.global(qos: .userInitiated).async {
            let result = SnippetWorkflows.resolve(s.text, workflows: all, featureOn: on, clipboard: clipboard) { w, arg in
                WorkflowRunner.run(w, argument: arg, in: store.folder(id: w.id), maxOutput: SnippetWorkflows.maxOutput)
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    done(result.map { write(Snippet.expand(s.text, clipboard: clipboard, workflows: $0)) })
                }
            }
        }
    }

    /// Cmd+V in `app`, sobald sie vorn ist, 120 ms später `left`-mal Pfeil-links (erst nachdem das Ziel eingefügt hat).
    /// Kommt `app` nicht rechtzeitig nach vorn oder fehlt das Bedienungshilfen-Recht, bleibt es beim Kopieren;
    /// ohne Recht öffnet sich der Einrichtungsassistent.
    static func paste(into app: NSRunningApplication?, left: Int) {
        guard AXIsProcessTrusted() else {
            NotificationCenter.default.post(name: SetupAssistant.openRequest, object: nil)
            return
        }
        guard let app else { return }
        waitForFront(app, tries: 12) {
            key(9, flags: .maskCommand)   // kVK_ANSI_V
            guard left > 0 else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                MainActor.assumeIsolated {
                    // Nur, wenn das Ziel noch vorn ist
                    guard NSWorkspace.shared.frontmostApplication == app else { return }
                    for _ in 0..<min(left, 2000) { key(123, flags: []) }   // kVK_LeftArrow
                }
            }
        }
    }

    /// Wartet bis zu 0,6 s, bis `app` vorn ist (Fokus kommt nach dem Schließen der Leiste asynchron zurück).
    /// Danach ohne `then`: der Inhalt bleibt nur in der Zwischenablage.
    private static func waitForFront(_ app: NSRunningApplication, tries: Int, then: @escaping @MainActor () -> Void) {
        if NSWorkspace.shared.frontmostApplication == app {
            // Kurz Luft lassen, damit das Ziel-Fenster wirklich key ist
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                MainActor.assumeIsolated { if NSWorkspace.shared.frontmostApplication == app { then() } }
            }
            return
        }
        guard tries > 0 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            MainActor.assumeIsolated { waitForFront(app, tries: tries - 1, then: then) }
        }
    }

    private static func key(_ code: CGKeyCode, flags: CGEventFlags) {
        let src = CGEventSource(stateID: .combinedSessionState)
        for down in [true, false] {
            let e = CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: down)
            e?.flags = flags
            e?.post(tap: .cghidEventTap)
        }
    }
}

/// Vorschaubilder für Bild-Einträge: im Hintergrund per ImageIO verkleinert (nur die nötigen Pixel im Speicher),
/// höchstens `limit` Bilder im Cache (zuletzt benutzte bleiben).
@MainActor
final class Thumbnails {
    static let shared = Thumbnails()
    private let limit = 100
    private var cache: [String: NSImage] = [:]
    private var order: [String] = []
    private var loading: Set<String> = []

    /// Vorschau in `points` (Retina: doppelte Pixel), sonst nil; `ready` meldet, wenn sie fertig geladen ist.
    func image(_ path: String, points: CGFloat, ready: @escaping @MainActor () -> Void) -> NSImage? {
        let key = "\(Int(points)):" + path
        if let hit = cache[key] {
            order.removeAll { $0 == key }
            order.append(key)
            return hit
        }
        guard loading.insert(key).inserted else { return nil }
        let pixels = points * 2
        DispatchQueue.global(qos: .userInitiated).async {
            let cg = Self.make(path, pixels: pixels)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    let t = Thumbnails.shared
                    t.loading.remove(key)
                    guard let cg else { return }
                    t.cache[key] = NSImage(cgImage: cg, size: NSSize(width: CGFloat(cg.width) / 2, height: CGFloat(cg.height) / 2))
                    t.order.append(key)
                    if t.order.count > t.limit { t.cache[t.order.removeFirst()] = nil }
                    ready()
                }
            }
        }
        return nil
    }

    nonisolated private static func make(_ path: String, pixels: CGFloat) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil) else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: max(1, Int(pixels)),
        ]
        return CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
    }
}

/// Markierter Text der vorderen App per Bedienungshilfen (AXFocusedUIElement → AXSelectedText), ohne Tastendruck.
/// Nur lesen, nur im Speicher; jede Abfrage höchstens 0,2 s, damit eine hängende App die Leiste nicht aufhält.
@MainActor
enum SelectionReader {
    /// Nur wenn ein aktivierter Workflow die Markierung als Eingabe nutzt, sonst nil (keine Abfrage).
    static func readIfNeeded(_ workflows: [Workflow]) -> SelectionRead? {
        guard ConfigStore.shared.config.isEnabled(feature: "workflows"),
              workflows.contains(where: { $0.enabled && $0.input == .selection }) else { return nil }
        return read()
    }

    static func read() -> SelectionRead {
        guard AXIsProcessTrusted() else { return .noAccess }
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.2)
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(system, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
              let focused, CFGetTypeID(focused) == AXUIElementGetTypeID() else { return .empty }
        let element = focused as! AXUIElement   // Typ oben geprüft
        AXUIElementSetMessagingTimeout(element, 0.2)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXSelectedTextAttribute as CFString, &value) == .success,
              let text = value as? String, !text.isEmpty else { return .empty }
        return .text(text)
    }
}
