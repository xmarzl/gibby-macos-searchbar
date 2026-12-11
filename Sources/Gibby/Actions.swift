import AppKit
import ApplicationServices
import GibbyCore
import IOKit.pwr_mgt
import os

/// Ergebnis einer Aktion für das Panel.
enum ActionOutcome {
    case close(restoreFocus: Bool)
    case autocomplete(String)
    case failed(ActionFailure)
}

/// Führt `ItemAction`-Fälle aus. Nur öffentliche Wege: NSWorkspace, IOKit, AppleScript (System Events), pmset.
/// AppleScript und pmset laufen asynchron; Fehler kommen danach über `didFail`. Kein Fehlschlag bleibt still.
@MainActor
enum Actions {
    /// Asynchroner Fehlschlag (AppleScript, pmset, IOKit), auf dem Main-Thread gepostet, nachdem das Panel schon zu ist.
    /// `userInfo["failure"]`: `ActionFailure`; `userInfo["direct"]`: true = vom Nutzer gerade ausgelöst (immer zeigen).
    /// Ältere Absender schicken nur `userInfo["message"]` (Text).
    static let didFail = Notification.Name("GibbyActionDidFail")

    /// Beginn und Ergebnis jedes Fremdprozesses und Skripts: `/usr/bin/log show --predicate 'subsystem == "local.gibby"'`.
    /// Öffentlich nur Aktionsname und Codes, die Ausgabe bleibt privat.
    nonisolated private static let log = Logger(subsystem: "local.gibby", category: "actions")

    static func run(_ action: ItemAction) -> ActionOutcome {
        switch action {
        case .openApp(let path), .openFile(let path):
            open(URL(fileURLWithPath: path), name: "open", failure: .text(L10n.t("app.action.openFailed")))
            return .close(restoreFocus: false)
        case .revealFile(let path):
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
            return .close(restoreFocus: false)
        case .openURL(let s):
            guard let url = URL(string: s) else { return .failed(.text(L10n.t("app.action.invalidURL"))) }
            open(url, name: "openURL", failure: .text(L10n.t("app.action.invalidURL")))
            return .close(restoreFocus: false)
        case .translation(let row):
            return run(.copyText(row.text))
        case .copyText(let text):
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.setString(text, forType: .string)
            return .close(restoreFocus: true)
        case .system(let cmd, let target):
            return system(cmd, target: target)
        case .openSettings(let page):
            NSApp.activate(ignoringOtherApps: true)
            SettingsWindowController.shared.show(page: page)
            return .close(restoreFocus: false)
        case .autocomplete(let text):
            return .autocomplete(text)
        case .ssh(let host):
            return ssh(host)
        case .contact(let id):
            return run(.openURL(Contact.url(id: id)))
        case .music(let cmd):
            return music(MusicScript.command(cmd), [])
        case .musicPlay(let kind, let id):
            return music(MusicScript.play, [kind.rawValue, id])
        case .musicAccess:
            PermissionRequest.requestMusic()
            return .close(restoreFocus: false)
        case .setupAssistant:
            // Direkter Klick des Nutzers: öffnet auch bei „Dieses Fenster nicht mehr anzeigen“
            NotificationCenter.default.post(name: SetupAssistant.openRequest, object: nil)
            return .close(restoreFocus: false)
        case .mail(let m):
            return mail(m)
        case .clipboard, .snippet, .workflow, .workflowItem, .password, .passwordUnlock:
            // Fügt bzw. führt der Launcher aus (`Paster`, Workflows, Passwörter), er kennt die vorige App
            return .close(restoreFocus: true)
        }
    }

    // MARK: Mails

    /// In Apple Mail öffnen: `message://` mit Message-ID; ohne ID (oder wenn das nicht klappt) die emlx-Datei im Finder zeigen.
    private static func mail(_ m: MailMessage) -> ActionOutcome {
        let file = URL(fileURLWithPath: m.path)
        if let s = m.url, let url = URL(string: s) {
            open(url, name: "mail") { DispatchQueue.main.async { NSWorkspace.shared.activateFileViewerSelecting([file]) } }
        } else {
            NSWorkspace.shared.activateFileViewerSelecting([file])
        }
        return .close(restoreFocus: false)
    }

    // MARK: Musik

    /// AppleScript an die Musik-App, Eingaben nur als argv. Fehler kommen über `didFail`, fehlendes Recht mit Hinweis-Treffer.
    private static func music(_ source: String, _ args: [String]) -> ActionOutcome {
        launch("music", "/usr/bin/osascript", MusicScript.arguments(source, args), app: musicApp)
        return .close(restoreFocus: true)
    }

    private static let musicApp = "Music"

    // MARK: SSH

    /// SSH im Standardterminal: iTerm2 per AppleScript (neues Fenster mit `ssh [-p port] [user@]host`), sonst
    /// `open -b <id> ssh://…`. gibby gibt nie ein Passwort ein: Anmeldung per SSH-Key oder Eingabe im Terminal.
    private static func ssh(_ h: SSHHost) -> ActionOutcome {
        guard let target = h.sshTarget, let cmd = h.sshCommandLine else { return .failed(.text(L10n.t("app.ssh.invalid"))) }
        let (host, login) = (target.host, target.login)
        let saved = ConfigStore.shared.config.terminal
        let id = saved.isEmpty ? "com.apple.Terminal" : saved
        guard NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) != nil else {
            return .failed(.text(L10n.t("app.ssh.noTerminal", ["id": id])))
        }
        if id == "com.googlecode.iterm2" {
            let line = cmd.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
            script("ssh.iterm", "tell application id \"\(id)\"\nactivate\ncreate window with default profile command \"\(line)\"\nend tell", app: terminalName(id))
            return .close(restoreFocus: false)
        }
        var c = URLComponents()
        c.scheme = "ssh"
        c.user = login
        c.host = host.contains(":") ? "[\(host)]" : host
        c.port = target.port
        guard let url = c.url?.absoluteString else { return .failed(.text(L10n.t("app.ssh.invalid"))) }
        // `open` abseits des Hauptthreads; Exit-Code != 0 heißt: Terminal kann ssh:// nicht öffnen (Meldung über `didFail`).
        let message = L10n.t("app.ssh.openFailed", ["id": id])
        DispatchQueue.global(qos: .userInitiated).async {
            let r = runProcess("ssh.open", "/usr/bin/open", ["-b", id, url])
            if r.status != 0 { report(.text(message)) }
        }
        return .close(restoreFocus: false)
    }

    /// Anzeigename des Terminals für Fehlermeldungen.
    private static func terminalName(_ id: String) -> String {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: id).map {
            AppScanner.displayName(atPath: $0.path)
        } ?? id
    }

    /// Cmd+Enter: Datei im Finder zeigen, soweit die Aktion einen Pfad hat.
    static func reveal(_ action: ItemAction) -> Bool {
        switch action {
        case .openApp(let p), .openFile(let p), .revealFile(let p):
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: p)])
            return true
        case .mail(let m):
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: m.path)])
            return true
        default:
            return false
        }
    }

    // MARK: System

    private static func system(_ cmd: SystemCommand, target: String?) -> ActionOutcome {
        let apps = NSWorkspace.shared.runningApplications
        let me = ProcessInfo.processInfo.processIdentifier
        func targetApps() -> [NSRunningApplication] {
            guard let target else { return [] }
            return apps.filter { $0.bundleIdentifier == target && $0.processIdentifier != me }
        }
        switch cmd {
        case .screensaver:
            open(URL(fileURLWithPath: "/System/Library/CoreServices/ScreenSaverEngine.app"), name: "screensaver",
                 failure: .text(L10n.t("action.failed", ["error": "ScreenSaverEngine"])))
        case .showTrash:
            script("showTrash", "tell application \"Finder\"\nactivate\nopen trash\nend tell", app: "Finder")
        case .emptyTrash:
            script("emptyTrash", "tell application \"Finder\" to empty trash", app: "Finder")
        case .logout:
            script("logout", "tell application \"System Events\" to log out", app: "System Events")
        case .sleep:
            sleep()
        case .restart:
            script("restart", "tell application \"System Events\" to restart", app: "System Events")
        case .shutdown:
            script("shutdown", "tell application \"System Events\" to shut down", app: "System Events")
        case .lock:
            // Tastenkombination Ctrl+Cmd+Q über System Events; braucht das Bedienungshilfen-Recht.
            // Ohne Recht: Meldung und Hinweis-Treffer (öffnet den Assistenten), keine Systemabfrage.
            guard AXIsProcessTrusted() else { return .failed(.accessibilityMissing) }
            script("lock", "tell application \"System Events\" to keystroke \"q\" using {control down, command down}", app: "System Events")
        case .sleepDisplays:
            launch("sleepDisplays", "/usr/bin/pmset", ["displaysleepnow"], app: nil)
        case .hide:
            targetApps().forEach { _ = $0.hide() }
        case .quit:
            targetApps().forEach { _ = $0.terminate() }
        case .forceQuit:
            targetApps().forEach { _ = $0.forceTerminate() }
        case .quitAll:
            for a in apps where a.activationPolicy == .regular && a.processIdentifier != me
                && a.bundleIdentifier != "com.apple.finder" { _ = a.terminate() }
        case .volumeUp:
            script("volumeUp", "set volume output volume ((output volume of (get volume settings)) + 6)", app: nil)
        case .volumeDown:
            script("volumeDown", "set volume output volume ((output volume of (get volume settings)) - 6)", app: nil)
        case .mute:
            script("mute", "set volume output muted (not (output muted of (get volume settings)))", app: nil)
        case .eject:
            if let target { eject([URL(fileURLWithPath: target)]) } else { eject(externalVolumes()) }
        case .ejectAll:
            eject(externalVolumes())
        }
        return .close(restoreFocus: false)
    }

    private static func externalVolumes() -> [URL] {
        let keys: [URLResourceKey] = [.volumeIsRootFileSystemKey, .volumeIsInternalKey]
        let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) ?? []
        return urls.filter {
            let v = try? $0.resourceValues(forKeys: Set(keys))
            return v?.volumeIsRootFileSystem != true && v?.volumeIsInternal != true
        }
    }

    /// Auswerfen asynchron (kann bei belegten Volumes dauern), Fehler über `didFail`.
    private static func eject(_ urls: [URL]) {
        for u in urls {
            FileManager.default.unmountVolume(at: u, options: [.allPartitionsAndEjectDisk]) { error in
                guard let error else { return }
                report(.text(L10n.t("action.failed", ["error": error.localizedDescription])))
            }
        }
    }

    // MARK: Ruhezustand

    /// IOKit, dann System Events, dann pmset (`SleepChain`). „Ohne Fehler zurück“ zählt bei Skript und pmset erst,
    /// wenn macOS den Ruhezustand ankündigt: System Events meldet auch dann Erfolg, wenn loginwindow ihn nicht
    /// auslösen darf (z. B. SleepDisabled, IOPMSleepSystem 0xE00002E2).
    private static func sleep() {
        SleepSignal.shared.start()
        DispatchQueue.global(qos: .userInitiated).async {
            let denied = Permission.automation("com.apple.systemevents", ask: false) == OSStatus(errAEEventNotPermitted)
            let outcome = SleepChain.run(
                iokit: iokitSleep,
                automationDenied: denied,
                script: { confirmed(Date()) { runProcess("sleep.script", "/usr/bin/osascript", ["-e", "tell application \"System Events\" to sleep"]) } },
                pmset: { confirmed(Date()) { runProcess("sleep.pmset", "/usr/bin/pmset", ["sleepnow"]) } })
            switch outcome {
            case .done(let step): log.info("sleep done via \(step.rawValue, privacy: .public)")
            case .cancelled: log.info("sleep cancelled")
            case .failed(let failure, let tried):
                log.info("sleep failed after \(tried.map(\.rawValue).joined(separator: ","), privacy: .public)")
                report(failure)
            }
        }
    }

    /// `IOPMSleepSystem` über den Root-Domain-Port, ohne Root.
    nonisolated private static func iokitSleep() -> SleepStepResult {
        log.info("sleep.iokit start")
        let port = IOPMFindPowerManagement(kIOMainPortDefault)
        guard port != 0 else {
            log.info("sleep.iokit no port")
            return .failed(code: -1, output: "IOPMFindPowerManagement")
        }
        defer { IOServiceClose(port) }
        let r = IOPMSleepSystem(port)
        log.info("sleep.iokit result \(String(format: "0x%08X", UInt32(bitPattern: r)), privacy: .public)")
        return r == 0 ? .ok : .failed(code: r, output: String(format: "IOReturn 0x%08X", UInt32(bitPattern: r)))
    }

    /// Exit 0 heißt nur „angenommen“: erst die Ankündigung des Ruhezustands (bis 5 s) zählt als Erfolg.
    nonisolated private static func confirmed(_ start: Date, _ run: () -> (status: Int32, output: String)) -> SleepStepResult {
        let r = run()
        guard r.status == 0 else { return .failed(code: r.status, output: r.output) }
        return SleepSignal.shared.wait(since: start, seconds: 5) ? .ok : .noEffect
    }

    // MARK: Prozesse

    /// AppleScript über osascript. `app`: gesteuerte App, für die Meldung bei fehlendem Automation-Recht.
    private static func script(_ name: String, _ source: String, app: String?) {
        launch(name, "/usr/bin/osascript", ["-e", source], app: app)
    }

    /// Startet ein Programm abseits des Hauptthreads (Papierkorb leeren kann dauern, die Rechteabfrage wartet
    /// auf den Nutzer). Scheitert es, kommt `didFail` (direkt, mit Hinweis-Treffer bei fehlendem Recht);
    /// Abbruch durch den Nutzer (-128) bleibt still.
    private static func launch(_ name: String, _ path: String, _ arguments: [String], app: String?) {
        DispatchQueue.global(qos: .userInitiated).async {
            let r = runProcess(name, path, arguments)
            if let failure = ActionFailure.script(exitCode: r.status, output: r.output, app: app) { report(failure) }
        }
    }

    /// Läuft synchron (nur abseits des Hauptthreads). Ausgabe: stderr und stdout zusammen. Start-Fehler: Status -1.
    nonisolated private static func runProcess(_ name: String, _ path: String, _ arguments: [String]) -> (status: Int32, output: String) {
        log.info("\(name, privacy: .public) start")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = arguments
        let pipe = Pipe()
        p.standardError = pipe
        p.standardOutput = pipe
        var output = ""
        var status: Int32 = -1
        do {
            try p.run()
            output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            p.waitUntilExit()
            status = p.terminationStatus
        } catch {
            output = error.localizedDescription
        }
        log.info("\(name, privacy: .public) exit \(status, privacy: .public) error \(ActionLog.errorNumber(output), privacy: .public) output \(ActionLog.clip(output), privacy: .private)")
        return (status, output)
    }

    /// Eigene Schlange für das Öffnen: LaunchServices kann lange blockieren (gemessen 11.12.2026: über 90 s im
    /// Sandbox-Aufruf). Der Hauptthread wartet deshalb nie darauf, die Leiste schließt sofort.
    nonisolated private static let openQueue = DispatchQueue(label: "local.gibby.open", qos: .userInitiated, attributes: .concurrent)

    /// App, Datei oder Adresse abseits des Hauptthreads öffnen. Fehlschlag: `onFailure`, sonst Meldung `failure` über `didFail`.
    nonisolated static func open(_ url: URL, with app: URL? = nil, name: String, failure: ActionFailure? = nil,
                                 onFailure: (@Sendable () -> Void)? = nil) {
        openQueue.async {
            let done: @Sendable (NSRunningApplication?, Error?) -> Void = { _, error in
                guard let error else { return }
                log.info("\(name, privacy: .public) failed \(ActionLog.clip(error.localizedDescription), privacy: .private)")
                if let onFailure { onFailure() } else if let failure { report(failure) }
            }
            let config = NSWorkspace.OpenConfiguration()
            if let app {
                NSWorkspace.shared.open([url], withApplicationAt: app, configuration: config, completionHandler: done)
            } else {
                NSWorkspace.shared.open(url, configuration: config, completionHandler: done)
            }
        }
    }

    /// Meldung einer gerade vom Nutzer ausgelösten Aktion, von jedem Thread aus.
    nonisolated private static func report(_ failure: ActionFailure) {
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: didFail, object: nil, userInfo: ["failure": failure, "direct": true])
        }
    }
}

/// Merkt sich die letzte Ankündigung des Ruhezustands (`NSWorkspace.willSleepNotification`).
final class SleepSignal: @unchecked Sendable {
    static let shared = SleepSignal()
    private let lock = NSLock()
    private var last = Date.distantPast
    private var started = false

    @MainActor func start() {
        guard !lock.withLock({ let s = started; started = true; return s }) else { return }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: nil) { _ in
            SleepSignal.shared.lock.withLock { SleepSignal.shared.last = Date() }
        }
    }

    /// Wartet höchstens `seconds` auf eine Ankündigung nach `since`.
    func wait(since: Date, seconds: TimeInterval) -> Bool {
        let end = Date(timeIntervalSinceNow: seconds)
        repeat {
            if lock.withLock({ last > since }) { return true }
            Thread.sleep(forTimeInterval: 0.1)
        } while Date() < end
        return lock.withLock { last > since }
    }
}
