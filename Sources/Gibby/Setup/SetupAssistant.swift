import AppKit
import GibbyCore

/// Einrichtungsassistent: fragt nach „Beim Anmelden starten“, zeigt fehlende Systemrechte und führt zur Freigabe.
/// Beim Start einmalig nach der Installation (bzw. nach dem Update mit der Autostart-Frage), danach immer, wenn ein
/// Recht fehlt, außer der Nutzer hat „Dieses Fenster nicht mehr anzeigen“ gewählt (`SetupLaunch.reason`).
/// Öffnen von überall: `NotificationCenter.default.post(name: SetupAssistant.openRequest, object: nil)`.
@MainActor
final class SetupAssistant: NSObject, NSWindowDelegate {
    static let shared = SetupAssistant()
    static let openRequest = Notification.Name("GibbyOpenSetupAssistant")
    /// UserDefaults: „Dieses Fenster nicht mehr anzeigen“.
    static let suppressKey = "setupAssistantSuppressed"
    static var suppressed: Bool {
        get { UserDefaults.standard.bool(forKey: suppressKey) }
        set { UserDefaults.standard.set(newValue, forKey: suppressKey) }
    }

    private var window: SetupWindow?
    private var view: SetupView?
    private var timer: Timer?
    private var checking = false
    /// Zeilen und Zwecktexte der aktuellen Ansicht (`rowsKey` beim Bau).
    private var shown = ""
    private static var rowsKey: String { Permission.active.map { $0.rawValue + $0.purpose }.joined(separator: "\u{1}") }

    /// Einmal beim App-Start: Observer anlegen, bei Bedarf anzeigen. `configExisted`: config.json lag vor diesem Start da.
    func start(configExisted: Bool) {
        let center = NotificationCenter.default
        center.addObserver(forName: Self.openRequest, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.show() }
        }
        center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.check() }
        }
        for name in [L10n.didChange, Theme.didChange] {
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.rebuild() }
            }
        }
        // Kontakte oder Musik an/aus: andere Zeilen
        center.addObserver(forName: ConfigStore.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.view?.syncLogin()
                guard let self, self.shown != Self.rowsKey else { return }
                self.rebuild()
                self.check()
            }
        }
        UserDefaults.standard.removeObject(forKey: "setupAssistantClosedVersion")   // Altlast 0.5.0
        let defaults = UserDefaults.standard
        if !defaults.bool(forKey: SetupLaunch.firstRunKey) {
            // Einmalig: Frage zum Autostart (Schalter wirkt sofort), unabhängig von den Rechten
            let reason = SetupLaunch.reason(firstRunDone: false, configExisted: configExisted, missingRequired: false,
                                            suppressed: Self.suppressed)
            defaults.set(true, forKey: SetupLaunch.firstRunKey)
            let current = LaunchAtLogin.isOn(ConfigStore.shared.config)
            let on = SetupLaunch.loginDefault(reason, current: current)
            if on != current { ConfigStore.shared.update { LaunchAtLogin.set(on, in: &$0) } }
            show()
            return
        }
        guard !Self.suppressed else { return }
        DispatchQueue.global(qos: .utility).async {
            let missing = Permission.snapshot().contains { !$0.key.isOptional && !$0.value }
            guard SetupLaunch.reason(firstRunDone: true, configExisted: true, missingRequired: missing, suppressed: false) != nil
            else { return }
            DispatchQueue.main.async { MainActor.assumeIsolated { SetupAssistant.shared.show() } }
        }
    }

    func show() {
        if window == nil { build() }
        guard let window else { return }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
        startTimer()
        check()
    }

    // MARK: Aufbau

    private func build() {
        let w = SetupWindow(contentRect: NSRect(x: 0, y: 0, width: SetupView.width, height: 400),
                            styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: true)
        w.isReleasedWhenClosed = false
        w.titlebarAppearsTransparent = true
        w.titleVisibility = .hidden
        w.isMovableByWindowBackground = true
        w.animationBehavior = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? .none : .default
        w.delegate = self
        window = w
        rebuild()
        w.center()
    }

    /// Inhalt neu aufbauen (Sprache, Theme). Zustand bleibt.
    private func rebuild() {
        guard let window else { return }
        shown = Self.rowsKey
        GStyle.reload()
        window.title = L10n.t("app.setup.window")
        window.appearance = GStyle.theme.nsAppearance
        let v = SetupView(logo: Self.logo(), states: view?.states ?? [:])
        v.onAllow = { [weak self] p in PermissionRequest.start(p) { self?.check() } }
        v.onLater = { [weak window] in window?.performClose(nil) }
        v.onDone = { [weak window] in window?.performClose(nil) }
        v.onSuppress = { Self.suppressed = $0 }
        v.onLogin = { on in ConfigStore.shared.update { LaunchAtLogin.set(on, in: &$0) } }
        view = v
        let root = SetupView.background()
        root.addSubview(v)
        v.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            v.topAnchor.constraint(equalTo: root.topAnchor),
            v.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            v.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            v.trailingAnchor.constraint(equalTo: root.trailingAnchor),
        ])
        window.contentView = root
        window.setContentSize(v.fittingSize)
    }

    /// Logo aus dem Bundle, sonst App-Icon, sonst Symbol.
    static func logo() -> NSImage {
        Bundle.main.image(forResource: "Logo") ?? Bundle.main.image(forResource: "AppIcon") ?? SetupView.fallbackLogo()
    }

    // MARK: Status

    private func startTimer() {
        guard timer == nil else { return }
        let t = Timer(timeInterval: 1, repeats: true) { _ in
            MainActor.assumeIsolated { SetupAssistant.shared.check() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    /// Prüft im Hintergrund (Automation darf den Hauptthread nicht blockieren) und aktualisiert die Zeilen.
    private func check() {
        guard window?.isVisible == true, !checking else { return }
        checking = true
        DispatchQueue.global(qos: .userInitiated).async {
            let states = Permission.snapshot()
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    let me = SetupAssistant.shared
                    me.checking = false
                    me.view?.update(states)
                }
            }
        }
    }

    func windowWillClose(_ notification: Notification) {
        timer?.invalidate()
        timer = nil
    }
}

/// Esc und Cmd+W schließen (die App hat kein sichtbares Menü).
private final class SetupWindow: NSWindow {
    override func cancelOperation(_ sender: Any?) { performClose(nil) }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
           event.charactersIgnoringModifiers?.lowercased() == "w" {
            performClose(nil)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

// MARK: Ansicht

/// Inhalt des Assistenten: Kopf (Logo, Begrüßung), Karte „Beim Anmelden starten“, eine Karte mit je einer Zeile pro Recht,
/// unten „Später“ und „Fertig“.
@MainActor
final class SetupView: NSView {
    static let width: CGFloat = 520

    var onAllow: (Permission) -> Void = { _ in }
    var onLater: () -> Void = {}
    var onDone: () -> Void = {}
    var onSuppress: (Bool) -> Void = { _ in }
    var onLogin: (Bool) -> Void = { _ in }
    private(set) var states: [Permission: Bool]
    private var rows: [Permission: PermissionRow] = [:]
    private let done = GButton(L10n.t("app.setup.done"), style: .primary)
    private let login = LoginRow()

    init(logo: NSImage, states: [Permission: Bool]) {
        self.states = states
        super.init(frame: .zero)

        let logoView = NSImageView(image: logo)
        logoView.imageScaling = .scaleProportionallyUpOrDown
        logoView.setAccessibilityElement(false)
        logoView.translatesAutoresizingMaskIntoConstraints = false

        let title = NSTextField(labelWithString: L10n.t("app.setup.title"))
        title.font = .systemFont(ofSize: 22, weight: .bold)
        title.textColor = GStyle.text
        title.alignment = .center
        title.setAccessibilityRole(.staticText)

        let intro = NSTextField(wrappingLabelWithString: L10n.t("app.setup.intro"))
        intro.font = .systemFont(ofSize: 13)
        intro.textColor = GStyle.secondary
        intro.alignment = .center
        intro.preferredMaxLayoutWidth = Self.width - 120

        // Autostart: eigene Karte über den Rechten, gleicher Wert wie unter Allgemein und Info
        let start = SetupCard()
        login.toggle.onAction = { [weak self] in
            guard let self else { return }
            self.onLogin(self.login.toggle.isOn)
        }
        start.add(login)

        let card = SetupCard()
        for p in Permission.active {
            let row = PermissionRow(p)
            row.allow.onAction = { [weak self] in self?.onAllow(p) }
            rows[p] = row
            card.add(row)
        }

        let later = GButton(L10n.t("app.setup.later")) { [weak self] in self?.onLater() }
        done.onAction = { [weak self] in self?.onDone() }
        done.keyEquivalent = "\r"
        let footer = NSStackView(views: [later, done])
        footer.spacing = 8

        // Links unten: Schalter links, Beschriftung rechts (wie überall in gibby).
        let suppress = GSwitch(SetupAssistant.suppressed)
        suppress.onAction = { [weak self, weak suppress] in self?.onSuppress(suppress?.isOn == true) }
        suppress.setAccessibilityLabel(L10n.t("app.setup.suppress"))
        let suppressLabel = NSTextField(labelWithString: L10n.t("app.setup.suppress"))
        suppressLabel.font = .systemFont(ofSize: 12)
        suppressLabel.textColor = GStyle.secondary
        suppressLabel.setAccessibilityElement(false)
        let suppressRow = NSStackView(views: [suppress, suppressLabel])
        suppressRow.spacing = 4
        suppressRow.alignment = .centerY
        suppressRow.translatesAutoresizingMaskIntoConstraints = false
        addSubview(suppressRow)

        for v in [logoView, title, intro, start, card, footer] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        let side: CGFloat = 28
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: Self.width),
            logoView.topAnchor.constraint(equalTo: topAnchor, constant: 36),
            logoView.centerXAnchor.constraint(equalTo: centerXAnchor),
            logoView.widthAnchor.constraint(equalToConstant: 88),
            logoView.heightAnchor.constraint(equalToConstant: 88),
            title.topAnchor.constraint(equalTo: logoView.bottomAnchor, constant: 14),
            title.centerXAnchor.constraint(equalTo: centerXAnchor),
            intro.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 6),
            intro.centerXAnchor.constraint(equalTo: centerXAnchor),
            intro.widthAnchor.constraint(lessThanOrEqualToConstant: Self.width - 120),
            start.topAnchor.constraint(equalTo: intro.bottomAnchor, constant: 24),
            start.leadingAnchor.constraint(equalTo: leadingAnchor, constant: side),
            start.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -side),
            card.topAnchor.constraint(equalTo: start.bottomAnchor, constant: 12),
            card.leadingAnchor.constraint(equalTo: leadingAnchor, constant: side),
            card.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -side),
            footer.topAnchor.constraint(equalTo: card.bottomAnchor, constant: 20),
            footer.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -side + GControl.pad),
            suppressRow.leadingAnchor.constraint(equalTo: leadingAnchor, constant: side - GControl.pad),
            suppressRow.centerYAnchor.constraint(equalTo: footer.centerYAnchor),
            footer.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -20),
        ])
        update(states, animated: false)
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Schalter auf den gespeicherten Wert (nach Änderung unter Allgemein oder Info).
    func syncLogin() {
        login.toggle.isOn = LaunchAtLogin.isOn(ConfigStore.shared.config)
    }

    func update(_ new: [Permission: Bool], animated: Bool = true) {
        states = new
        for (p, row) in rows { row.setGranted(new[p] == true, animated: animated) }
        done.isEnabled = rows.keys.allSatisfy { $0.isOptional || new[$0] == true }
    }

    /// Fenstergrund: Milchglas; Themes mit deckender Tönung (hoher Kontrast, farbenblind) deckend.
    static func background() -> NSView {
        if opaqueTheme { return GBackground { GStyle.background } }
        let glass = NSVisualEffectView()
        glass.material = .underWindowBackground
        glass.blendingMode = .behindWindow
        glass.state = .active
        return glass
    }

    static var opaqueTheme: Bool {
        let t = GStyle.theme.panelTint
        return [t.light, t.dark].allSatisfy { (ColorToken.parse($0)?.alphaComponent ?? 0) == 1 }
    }

    static func fallbackLogo() -> NSImage {
        badge("magnifyingglass", .controlAccentColor, size: 88)
    }

    /// Weißes Symbol auf abgerundetem Quadrat mit leichtem Verlauf (wie in den Systemeinstellungen).
    static func badge(_ symbol: String, _ color: NSColor, size: CGFloat) -> NSImage {
        NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            let path = NSBezierPath(roundedRect: rect, xRadius: size * 0.225, yRadius: size * 0.225)
            let base = color.usingColorSpace(.sRGB) ?? color
            NSGradient(starting: base.blended(withFraction: 0.2, of: .white) ?? base, ending: base)?.draw(in: path, angle: -90)
            let config = NSImage.SymbolConfiguration(pointSize: size * 0.5, weight: .semibold)
                .applying(.init(paletteColors: [.white]))
            if let s = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(config) {
                s.draw(in: NSRect(x: (rect.width - s.size.width) / 2, y: (rect.height - s.size.height) / 2,
                                  width: s.size.width, height: s.size.height))
            }
            return true
        }
    }
}

/// Gruppierte Fläche wie in den Systemeinstellungen, Haarlinien zwischen den Zeilen.
private final class SetupCard: NSView {
    private let stack = NSStackView()

    init() {
        super.init(frame: .zero)
        stack.orientation = .vertical
        stack.spacing = 0
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    func add(_ row: NSView) {
        stack.addArrangedSubview(row)
        row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let r = GStyle.radius + 2
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: r, yRadius: r)
        (SetupView.opaqueTheme ? GStyle.surface : ColorToken(light: "#FFFFFF99", dark: "#FFFFFF0F").color).setFill()
        path.fill()
        GStyle.alpha(GStyle.text, SetupView.opaqueTheme ? 0.3 : 0.09).setStroke()
        path.stroke()
        GStyle.separator.setFill()
        for row in stack.arrangedSubviews.dropFirst() {
            let y = isFlipped ? row.frame.minY : row.frame.maxY
            NSRect(x: PermissionRow.textInset, y: y - 0.25, width: bounds.width - PermissionRow.textInset - 1, height: 0.5).fill()
        }
    }
}

/// Zeile „Beim Anmelden starten“: Schalter links (wie überall in gibby), Name und Zweck daneben.
private final class LoginRow: NSView {
    let toggle = GSwitch(LaunchAtLogin.isOn(ConfigStore.shared.config))

    init() {
        super.init(frame: .zero)
        let name = NSTextField(labelWithString: L10n.t("app.setup.login.name"))
        name.font = .systemFont(ofSize: 13, weight: .semibold)
        name.textColor = GStyle.text
        let purpose = NSTextField(wrappingLabelWithString: L10n.t("app.setup.login.purpose"))
        purpose.font = .systemFont(ofSize: 12)
        purpose.textColor = GStyle.secondary
        purpose.preferredMaxLayoutWidth = Self.textWidth
        let text = NSStackView(views: [name, purpose])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 2
        text.setAccessibilityElement(false)
        toggle.setAccessibilityLabel(L10n.t("app.setup.login.name"))
        toggle.setAccessibilityHelp(L10n.t("app.setup.login.purpose"))
        for v in [toggle, text] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        NSLayoutConstraint.activate([
            heightAnchor.constraint(greaterThanOrEqualToConstant: 58),
            toggle.centerXAnchor.constraint(equalTo: leadingAnchor, constant: 14 + PermissionRow.iconSize / 2),
            toggle.centerYAnchor.constraint(equalTo: centerYAnchor),
            text.leadingAnchor.constraint(equalTo: leadingAnchor, constant: PermissionRow.textInset),
            text.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: 10),
            text.centerYAnchor.constraint(equalTo: centerYAnchor),
            text.widthAnchor.constraint(equalToConstant: Self.textWidth),
        ])
    }

    /// Ohne Statusspalte: Text bis zum rechten Rand der Karte.
    static let textWidth: CGFloat = SetupView.width - 56 - PermissionRow.textInset - 12

    required init?(coder: NSCoder) { fatalError() }
}

/// Eine Zeile: Icon, Name, Zweck, rechts „Erlauben“ oder Haken mit „Erteilt“ (Form und Wort, nicht nur Farbe).
private final class PermissionRow: NSView {
    static let iconSize: CGFloat = 32
    static let textInset: CGFloat = 14 + iconSize + 12
    static let statusWidth: CGFloat = 96
    /// Breite des Textblocks (Karte = Fensterbreite - 2 * 28), damit der Zweck-Satz umbricht statt abzuschneiden.
    static let textWidth: CGFloat = SetupView.width - 56 - textInset - 12 - statusWidth - 12

    let permission: Permission
    let allow = GButton(L10n.t("app.setup.allow"))
    private let granted = NSStackView()
    private var isGranted: Bool?

    init(_ p: Permission) {
        permission = p
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)

        let icon = NSImageView(image: SetupView.badge(p.symbol, p.color, size: Self.iconSize))
        icon.setAccessibilityElement(false)
        let name = NSTextField(labelWithString: p.name)
        name.font = .systemFont(ofSize: 13, weight: .semibold)
        name.textColor = GStyle.text
        let purpose = NSTextField(wrappingLabelWithString: p.purpose)
        purpose.font = .systemFont(ofSize: 12)
        purpose.textColor = GStyle.secondary
        purpose.preferredMaxLayoutWidth = Self.textWidth
        let text = NSStackView(views: [name, purpose])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 2

        allow.setAccessibilityLabel(L10n.t("app.setup.allowLabel", ["name": p.name]))

        // Weißer Haken im Kreis in Theme-Farbe (an/aus-Farbe, farbenblind: Blau).
        let config = NSImage.SymbolConfiguration(pointSize: 15, weight: .semibold).applying(.init(paletteColors: [.white, GStyle.on]))
        let check = NSImageView(image: NSImage(systemSymbolName: "checkmark.circle.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(config) ?? NSImage())
        check.setAccessibilityElement(false)
        let word = NSTextField(labelWithString: L10n.t("app.setup.granted"))
        word.font = .systemFont(ofSize: 12.5, weight: .medium)
        word.textColor = GStyle.text
        granted.setViews([check, word], in: .leading)
        granted.spacing = 5

        let status = NSView()
        for v in [icon, text, status, allow, granted] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false }
        for v in [icon, text, status] as [NSView] { addSubview(v) }
        status.addSubview(allow)
        status.addSubview(granted)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(greaterThanOrEqualToConstant: 58),
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: Self.iconSize),
            icon.heightAnchor.constraint(equalToConstant: Self.iconSize),
            text.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Self.textInset),
            text.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: 10),
            text.centerYAnchor.constraint(equalTo: centerYAnchor),
            text.widthAnchor.constraint(equalToConstant: Self.textWidth),
            text.trailingAnchor.constraint(lessThanOrEqualTo: status.leadingAnchor, constant: -12),
            status.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            status.centerYAnchor.constraint(equalTo: centerYAnchor),
            status.widthAnchor.constraint(equalToConstant: Self.statusWidth),
            status.heightAnchor.constraint(equalTo: allow.heightAnchor),
            allow.trailingAnchor.constraint(equalTo: status.trailingAnchor),
            allow.centerYAnchor.constraint(equalTo: status.centerYAnchor),
            granted.trailingAnchor.constraint(equalTo: status.trailingAnchor, constant: -GControl.pad - 4),
            granted.centerYAnchor.constraint(equalTo: status.centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    func setGranted(_ on: Bool, animated: Bool) {
        guard on != isGranted else { return }
        let first = isGranted == nil
        isGranted = on
        if animated, !first, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            wantsLayer = true
            let t = CATransition()
            t.type = .fade
            t.duration = 0.2
            layer?.add(t, forKey: "status")
        }
        allow.isHidden = on
        granted.isHidden = !on
        if on, window?.firstResponder === allow { window?.makeFirstResponder(nil) }
        let state = L10n.t(on ? "app.setup.granted" : "app.setup.missing")
        setAccessibilityLabel("\(permission.name), \(state)")
    }
}
