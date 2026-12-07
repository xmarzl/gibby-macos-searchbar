import AppKit
import Carbon.HIToolbox
import Quartz
import GibbyCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let engine = SearchEngine()
    private var launcher: LauncherController?
    private var statusItem: NSStatusItem?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Vor allem anderen: lag config.json schon da (Bestandsnutzer)? Später schreibt der Start sie selbst.
        let configExisted = FileManager.default.fileExists(atPath: ConfigStore.shared.url.path)
        AppText.register()
        SettingsWindowController.engine = engine
        L10n.set(language: ConfigStore.shared.config.language)
        NSApp.mainMenu = Self.editMenu()
        let dir = EngineConfig.default.dataDirectory
        engine.runningApps = {
            // Filter je Befehl in `SystemCommand.targets`; Name wie im Finder
            NSWorkspace.shared.runningApplications.compactMap { a in
                guard !a.isTerminated, let id = a.bundleIdentifier, let path = a.bundleURL?.path else { return nil }
                return RunningApp(name: AppScanner.displayName(atPath: path), bundleID: id, path: path,
                                  isRegular: a.activationPolicy == .regular, isHidden: a.isHidden)
            }
        }
        // Musik nur abfragen, wenn die App läuft (nie dafür starten) und das Recht erteilt ist (Prüfung ohne Systemabfrage)
        engine.music = AppleMusic(artworkDirectory: dir.appendingPathComponent("music", isDirectory: true),
            isRunning: { !NSRunningApplication.runningApplications(withBundleIdentifier: AppleMusic.bundleID).isEmpty },
            isAuthorized: { Permission.automation(AppleMusic.bundleID, ask: false) == noErr })
        // Passwort-Manager über ihre CLIs; Pfad je Aufruf aus der Einstellung bzw. den Standardorten
        let cli = { (p: PasswordProviderID) -> @Sendable () -> String? in
            { CommandRunner.locate(custom: ConfigStore.shared.config.passwords[p].path, candidates: CommandRunner.candidates(p)) }
        }
        // Vor jedem Aufruf: Besitzer und Schreibrechte von CLI und Ordner, bei op die Team-ID der Signatur
        engine.passwordProviders = [OnePasswordCLI(path: cli(.onePassword), verify: CommandRunner.trustPolicy(.onePassword)),
                                    BitwardenCLI(path: cli(.bitwarden), verify: CommandRunner.trustPolicy(.bitwarden))]
        startPasswordLocks()
        // Mail-Suche in den Dateien von Apple Mail nur mit Festplattenvollzugriff (Prüfung ohne Systemdialog, auf der Mail-Queue)
        engine.mailAccess = { Permission.fullDisk.isGranted }
        // Wörterbuch: nur lokale macOS-Wörterbücher (Dictionary Services), Abfrage auf der Queue der Suche
        engine.dictionary = { Definitions.lookup($0) }
        // Übersetzung: DeepL (nur eingeschaltet und nach dem Keyword), Schlüssel nur aus dem Schlüsselbund
        engine.translationProviders = [DeepLProvider(keys: KeychainSecretStore.deepl)]
        ContactsLoader.shared.start(engine)
        makeLauncher()
        purgeLegacySSHKeychain()
        Updater.shared.start()

        let (spec, configProblem) = HotKeySpec.load(from: dir.appendingPathComponent("config.json"))
        currentSpec = spec
        configProblems = configProblem.map { [$0] } ?? []
        registerHotkey(spec)
        ClipboardWatcher.shared.store = engine.clipboard
        applyClipboard()
        applyLogin(ConfigStore.shared.config.launchAtLogin, silent: true)
        lastHotkey = ConfigStore.shared.config.hotkey
        lastLogin = ConfigStore.shared.config.launchAtLogin
        lastTheme = ConfigStore.shared.config.theme
        lastLanguage = ConfigStore.shared.config.language
        refreshProblems(openPanel: true)
        NotificationCenter.default.addObserver(forName: ConfigStore.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.configChanged() }
        }
        // Nach dem Config-Observer: der Schalter im Assistenten wirkt sofort (auch beim ersten Start)
        SetupAssistant.shared.start(configExisted: configExisted)
        // „Kontrast erhöhen“ des Systems geändert: Design neu (Suchleiste und Einstellungen)
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.makeLauncher()
                NotificationCenter.default.post(name: Theme.didChange, object: nil)
            }
        }
        NotificationCenter.default.addObserver(forName: Notification.Name("GibbyKnowledgeDidReset"), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.engine.resetKnowledge() }
        }
        NotificationCenter.default.addObserver(forName: L10n.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshProblems(openPanel: false) }
        }
        // Menü: Eintrag „Update X installieren“, solange ein Update auf Zustimmung wartet
        NotificationCenter.default.addObserver(forName: Updater.statusDidChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { guard let self else { return }; self.setupStatusItem(spec: self.currentSpec, problems: self.menuProblems) }
        }
    }

    /// Einmalig: Schlüsselbund-Einträge des entfernten SSH-Passwortspeichers löschen (ohne sie zu lesen, ohne Anzeige).
    private func purgeLegacySSHKeychain() {
        let mark = GibbyConfig.sshKeychainPurged
        guard !ConfigStore.shared.config.migrations.contains(mark) else { return }
        // Merker nur bei Erfolg; sonst beim nächsten Start erneut versuchen
        guard SSHKeychain.purgeDone(SSHKeychain.removeAll()) else { return }
        ConfigStore.shared.update { $0.migrations.append(mark) }
    }

    /// Sperren bei Bildschirmsperre und nach Leerlauf (Prüfung jede Minute); Listen und Sitzung nur im Speicher.
    private var idleTimer: Timer?
    private func startPasswordLocks() {
        lastPasswords = ConfigStore.shared.config.passwords
        DistributedNotificationCenter.default().addObserver(forName: Notification.Name("com.apple.screenIsLocked"), object: nil,
                                                            queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.engine.lockPasswords() }
        }
        // Gesperrt: eine noch von uns belegte Zwischenablage leeren
        NotificationCenter.default.addObserver(forName: SearchEngine.passwordsDidLock, object: nil, queue: .main) { note in
            let p = SearchEngine.lockedProvider(note)
            MainActor.assumeIsolated { SecretPasteboard.clearIfOurs(provider: p) }
        }
        let t = Timer(timeInterval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if !self.engine.lockIdlePasswords() { self.engine.pruneExpiredPasswords() }
            }
        }
        t.tolerance = 10
        RunLoop.main.add(t, forMode: .common)
        idleTimer = t
    }

    /// Launcher mit `Theme.current` (neu) aufbauen, z. B. nach Theme-Wechsel.
    private func makeLauncher() {
        launcher?.hide(restoreFocus: false)
        let launcher = LauncherController(engine: engine, theme: Theme.current)
        launcher.onHide = { Updater.shared.panelDidClose() }
        Updater.shared.launcher = launcher
        self.launcher = launcher
    }

    // MARK: Config-Änderungen

    private var currentSpec = HotKeySpec.default
    private var configProblems: [String] = []
    private var hotkeyProblems: [String] = []
    private var loginProblems: [String] = []
    private var clipProblems: [String] = []
    /// Zuletzt angewandter Zwischenablage-Hotkey (nil = keiner registriert).
    private var clipHotkey: String?
    private var lastHotkey = ""
    private var lastLogin = false
    private var lastTheme = ""
    private var lastLanguage = ""
    private var lastPasswords = PasswordsConfig()
    private var lastStoreProblems: [String] = []
    /// Zuletzt im Menü gezeigte Probleme (Menü wird bei Update-Status neu aufgebaut).
    private var menuProblems: [String] = []

    private func configChanged() {
        let c = ConfigStore.shared.config
        if ConfigStore.shared.problems != lastStoreProblems { refreshProblems(openPanel: false) }
        // Andere Schreibweise derselben Kombination: nicht neu anmelden (sonst meldet Carbon sie als belegt)
        if !HotKeyNames.same(c.hotkey, lastHotkey) {
            lastHotkey = c.hotkey
            configProblems = []
            if let spec = HotKeySpec.parse(c.hotkey) {
                currentSpec = spec
                registerHotkey(spec)
            } else {
                hotkeyProblems = [L10n.t("app.hotkey.unknown", ["hotkey": c.hotkey])]
            }
            refreshProblems(openPanel: false)
        }
        applyClipboard()
        // Funktion oder Anbieter aus, Pfad geändert: sofort sperren
        if c.passwords.needsLock(from: lastPasswords) { engine.lockPasswords() }
        lastPasswords = c.passwords
        if c.launchAtLogin != lastLogin {
            lastLogin = c.launchAtLogin
            applyLogin(c.launchAtLogin, silent: false)
            refreshProblems(openPanel: false)
        }
        if c.language != lastLanguage {
            lastLanguage = c.language
            L10n.set(language: c.language)
        }
        if c.theme != lastTheme {
            lastTheme = c.theme
            makeLauncher()
            NotificationCenter.default.post(name: Theme.didChange, object: nil)
            refreshProblems(openPanel: false)
        }
    }

    private func registerHotkey(_ spec: HotKeySpec) {
        let status = GlobalHotKey.register(spec) { [weak self] in self?.launcher?.toggle() }
        hotkeyProblems = status == noErr ? [] : [L10n.t("app.hotkey.unavailable", ["hotkey": spec.display, "code": "\(status)"])]
    }

    /// Watcher an/aus, Hotkey der Zwischenablage (eigener Slot) nach Funktion, Schalter und Kombination.
    private func applyClipboard() {
        ClipboardWatcher.shared.update()
        let c = ConfigStore.shared.config.clipboard
        let want = c.enabled && c.hotkeyEnabled ? c.hotkey : nil
        guard !HotKeyNames.same(want, clipHotkey) else { return }
        clipHotkey = want
        clipProblems = []
        if let want {
            if let spec = HotKeySpec.parse(want) {
                let status = GlobalHotKey.register(spec, slot: .clipboard) { [weak self] in self?.launcher?.toggleClipboard() }
                if status != noErr {
                    GlobalHotKey.unregister(.clipboard)
                    clipProblems = [L10n.t("app.hotkey.unavailable", ["hotkey": spec.display, "code": "\(status)"])]
                }
            } else {
                GlobalHotKey.unregister(.clipboard)
                clipProblems = [L10n.t("app.hotkey.unknown", ["hotkey": want])]
            }
        } else {
            GlobalHotKey.unregister(.clipboard)
        }
        refreshProblems(openPanel: false)
    }

    private func applyLogin(_ on: Bool, silent: Bool) {
        loginProblems = LoginItem.apply(on, silent: silent)
    }

    /// Statuszeile und Menü-Icon aus allen aktuellen Problemen neu aufbauen.
    private func refreshProblems(openPanel: Bool) {
        lastStoreProblems = ConfigStore.shared.problems
        let problems = configProblems + hotkeyProblems + clipProblems + loginProblems + lastStoreProblems
        menuProblems = problems
        setupStatusItem(spec: currentSpec, problems: problems)
        guard let launcher else { return }
        if problems.isEmpty { launcher.setStatusLine(nil); return }
        let text = problems.joined(separator: " ")
        FileHandle.standardError.write(Data("gibby: \(text)\n".utf8))
        launcher.setStatusLine(text)
        if openPanel { launcher.show() }
    }

    func applicationWillTerminate(_ notification: Notification) {
        // Laufende Eingabe in den Einstellungen übernehmen (Beenden, Neustart nach Update).
        for w in NSApp.windows where w.isVisible { w.makeFirstResponder(nil) }
        engine.lockPasswords()
        SecretPasteboard.clearIfOurs()
        engine.flush()
        engine.clipboard.flush()
        engine.history.flush()
        Updater.shared.discardPending()
    }

    /// Unsichtbares Hauptmenü, damit Cmd+X/C/V/A/Z im Suchfeld greifen (Accessory-App zeigt keine Menüleiste).
    private static func editMenu() -> NSMenu {
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        let redo = edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        let editItem = NSMenuItem()
        editItem.submenu = edit
        let main = NSMenu()
        main.addItem(NSMenuItem()) // App-Menü-Platz
        main.addItem(editItem)
        return main
    }

    private func setupStatusItem(spec: HotKeySpec, problems: [String]) {
        let item = statusItem ?? NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let symbol = problems.isEmpty ? "magnifyingglass" : "exclamationmark.triangle"
        item.button?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: "gibby")
        item.button?.image?.isTemplate = true
        let menu = NSMenu()
        for p in problems {
            let warn = NSMenuItem(title: p, action: nil, keyEquivalent: "")
            warn.isEnabled = false
            menu.addItem(warn)
        }
        if !problems.isEmpty { menu.addItem(.separator()) }
        let open = NSMenuItem(title: L10n.t("app.menu.open", ["hotkey": spec.display]), action: #selector(openLauncher), keyEquivalent: "")
        open.target = self
        menu.addItem(open)
        if let v = Updater.shared.readyVersion {
            let update = NSMenuItem(title: L10n.t("app.menu.installUpdate", ["version": v]), action: #selector(installUpdate),
                                    keyEquivalent: "")
            update.target = self
            menu.addItem(update)
        }
        menu.addItem(.separator())
        let setup = NSMenuItem(title: L10n.t("app.menu.setup"), action: #selector(openSetup), keyEquivalent: "")
        setup.target = self
        menu.addItem(setup)
        let prefs = NSMenuItem(title: L10n.t("app.menu.settings"), action: #selector(openSettings), keyEquivalent: ",")
        prefs.target = self
        menu.addItem(prefs)
        menu.addItem(NSMenuItem(title: L10n.t("app.menu.quit"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        item.menu = menu
        statusItem = item
    }

    @objc private func openSettings() {
        NSApp.activate(ignoringOtherApps: true)
        SettingsWindowController.shared.show(page: nil)
    }

    @objc private func openLauncher() { launcher?.show() }

    @objc private func openSetup() { SetupAssistant.shared.show() }

    @objc private func installUpdate() { Updater.shared.approve() }

    // Quick Look (Universal Actions): der App-Delegate steht in der Responder-Kette und steuert das Panel.
    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { true }
    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) { MainActor.assumeIsolated { QuickLook.shared.begin(panel) } }
    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {}
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
