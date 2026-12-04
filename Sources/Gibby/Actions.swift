import AppKit
import ApplicationServices
import GibbyCore

/// Ergebnis einer Aktion für das Panel.
enum ActionOutcome {
    case close(restoreFocus: Bool)
    case autocomplete(String)
    case failed(String)
}

/// Führt `ItemAction`-Fälle aus. Nur öffentliche Wege: NSWorkspace, AppleScript (System Events), pmset.
/// AppleScript und pmset laufen asynchron; Fehler kommen danach über `didFail`.
@MainActor
enum Actions {
    /// Asynchroner Fehlschlag (AppleScript, pmset), auf dem Main-Thread gepostet, nachdem das Panel schon zu ist.
    /// `userInfo["message"]`: fertiger Text für die Statuszeile.
    static let didFail = Notification.Name("GibbyActionDidFail")

    static func run(_ action: ItemAction) -> ActionOutcome {
        switch action {
        case .openApp(let path), .openFile(let path):
            return NSWorkspace.shared.open(URL(fileURLWithPath: path)) ? .close(restoreFocus: false) : .failed(L10n.t("app.action.openFailed"))
        case .revealFile(let path):
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
            return .close(restoreFocus: false)
        case .openURL(let s):
            guard let url = URL(string: s), NSWorkspace.shared.open(url) else { return .failed(L10n.t("app.action.invalidURL")) }
            return .close(restoreFocus: false)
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
        case .mail(let m):
            return mail(m)
        case .clipboard, .snippet, .workflow, .workflowItem, .password, .passwordUnlock:
            // Fügt bzw. führt der Launcher aus (`Paster`, Workflows, Passwörter), er kennt die vorige App
            return .close(restoreFocus: true)
        }
    }

    // MARK: Mails

    /// In Apple Mail öffnen: `message://` mit Message-ID, ohne ID die emlx-Datei mit Mail.
    private static func mail(_ m: MailMessage) -> ActionOutcome {
        if let s = m.url, let url = URL(string: s), NSWorkspace.shared.open(url) { return .close(restoreFocus: false) }
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: MailSearch.appBundleID) else {
            return .failed(L10n.t("app.action.openFailed"))
        }
        NSWorkspace.shared.open([URL(fileURLWithPath: m.path)], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
        return .close(restoreFocus: false)
    }

    // MARK: Musik

    /// AppleScript an die Musik-App, Eingaben nur als argv. Fehler kommen über `didFail`, fehlendes Recht öffnet den Assistenten.
    private static func music(_ source: String, _ args: [String]) -> ActionOutcome {
        launch("/usr/bin/osascript", MusicScript.arguments(source, args), app: musicApp)
        return .close(restoreFocus: true)
    }

    private static let musicApp = "Music"

    // MARK: SSH

    /// SSH im Standardterminal: iTerm2 per AppleScript (neues Fenster mit `ssh [-p port] [user@]host`), sonst
    /// `open -b <id> ssh://…`. gibby gibt nie ein Passwort ein: Anmeldung per SSH-Key oder Eingabe im Terminal.
    private static func ssh(_ h: SSHHost) -> ActionOutcome {
        guard let target = h.sshTarget, let cmd = h.sshCommandLine else { return .failed(L10n.t("app.ssh.invalid")) }
        let (host, login) = (target.host, target.login)
        let saved = ConfigStore.shared.config.terminal
        let id = saved.isEmpty ? "com.apple.Terminal" : saved
        guard NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) != nil else {
            return .failed(L10n.t("app.ssh.noTerminal", ["id": id]))
        }
        if id == "com.googlecode.iterm2" {
            let line = cmd.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
            script("tell application id \"\(id)\"\nactivate\ncreate window with default profile command \"\(line)\"\nend tell", app: terminalName(id))
            return .close(restoreFocus: false)
        }
        var c = URLComponents()
        c.scheme = "ssh"
        c.user = login
        c.host = host.contains(":") ? "[\(host)]" : host
        c.port = target.port
        guard let url = c.url?.absoluteString else { return .failed(L10n.t("app.ssh.invalid")) }
        // `open` abseits des Hauptthreads; Exit-Code != 0 heißt: Terminal kann ssh:// nicht öffnen (Meldung über `didFail`).
        let message = L10n.t("app.ssh.openFailed", ["id": id])
        DispatchQueue.global(qos: .userInitiated).async {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            p.arguments = ["-b", id, url]
            p.standardError = FileHandle.nullDevice
            var ok = (try? p.run()) != nil
            if ok { p.waitUntilExit(); ok = p.terminationStatus == 0 }
            if !ok { DispatchQueue.main.async { MainActor.assumeIsolated { fail(message) } } }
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
            NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Library/CoreServices/ScreenSaverEngine.app"))
        case .showTrash:
            script("tell application \"Finder\"\nactivate\nopen trash\nend tell", app: "Finder")
        case .emptyTrash:
            script("tell application \"Finder\" to empty trash", app: "Finder")
        case .logout:
            script("tell application \"System Events\" to log out", app: "System Events")
        case .sleep:
            // pmset sleepnow scheitert ohne root (kIOReturnNotPermitted); pmset nur als Rückfall
            launch("/usr/bin/osascript", ["-e", "tell application \"System Events\" to sleep"], app: "System Events",
                   fallback: ("/usr/bin/pmset", ["sleepnow"]))
        case .restart:
            script("tell application \"System Events\" to restart", app: "System Events")
        case .shutdown:
            script("tell application \"System Events\" to shut down", app: "System Events")
        case .lock:
            // Tastenkombination Ctrl+Cmd+Q über System Events; braucht das Bedienungshilfen-Recht.
            guard AXIsProcessTrusted() else {
                // Ohne Recht: Einrichtungsassistent statt Hinweiszeile oder Systemabfrage.
                NotificationCenter.default.post(name: SetupAssistant.openRequest, object: nil)
                return .close(restoreFocus: false)
            }
            script("tell application \"System Events\" to keystroke \"q\" using {control down, command down}", app: "System Events")
        case .sleepDisplays:
            launch("/usr/bin/pmset", ["displaysleepnow"], app: nil)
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
            script("set volume output volume ((output volume of (get volume settings)) + 6)", app: nil)
        case .volumeDown:
            script("set volume output volume ((output volume of (get volume settings)) - 6)", app: nil)
        case .mute:
            script("set volume output muted (not (output muted of (get volume settings)))", app: nil)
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
                let message = L10n.t("app.action.failed", ["error": error.localizedDescription])
                DispatchQueue.main.async { MainActor.assumeIsolated { fail(message) } }
            }
        }
    }

    /// AppleScript über osascript. `app`: gesteuerte App, für die Meldung bei fehlendem Automation-Recht.
    private static func script(_ source: String, app: String?) {
        launch("/usr/bin/osascript", ["-e", source], app: app)
    }

    /// Startet ein Programm abseits des Hauptthreads (Papierkorb leeren kann dauern, die Rechteabfrage wartet
    /// auf den Nutzer). Scheitert es, kommt `didFail` mit Text; Abbruch durch den Nutzer (-128) bleibt still.
    /// `fallback`: läuft stattdessen, wenn `SystemCommand.sleepNeedsPmset` zutrifft (nur Ruhezustand).
    private static func launch(_ path: String, _ arguments: [String], app: String?,
                               fallback: (path: String, arguments: [String])? = nil) {
        DispatchQueue.global(qos: .userInitiated).async {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: path)
            p.arguments = arguments
            let err = Pipe()
            p.standardError = err
            p.standardOutput = FileHandle.nullDevice
            var output = ""
            var status: Int32 = -1
            do {
                try p.run()
                output = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                p.waitUntilExit()
                status = p.terminationStatus
                guard status != 0, !output.contains("(-128)") else { return }
            } catch {
                output = error.localizedDescription
            }
            let denied = output.contains("(-1743)") || output.contains("(-10004)")
            let retry = fallback.flatMap { SystemCommand.sleepNeedsPmset(exitCode: status, stderr: output) ? $0 : nil }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    if let retry { launch(retry.path, retry.arguments, app: nil); return }
                    // Fehlendes Automation-Recht: Einrichtungsassistent öffnen.
                    if denied, app == "System Events" || app == "Finder" || app == musicApp {
                        NotificationCenter.default.post(name: SetupAssistant.openRequest, object: nil)
                    } else {
                        fail(failureMessage(output, denied: denied, app: app))
                        // Andere App ohne Automation-Recht: gleich den Weg zeigen (Systemeinstellungen, Automation)
                        if denied { NSWorkspace.shared.open(Permission.automation.settingsURL) }
                    }
                }
            }
        }
    }

    /// Text für einen gescheiterten Aufruf: fehlendes Automation-Recht oder die Fehlermeldung selbst.
    nonisolated static func failureMessage(_ stderr: String, denied: Bool, app: String?) -> String {
        if denied, let app { return L10n.t("app.action.automationDenied", ["app": app]) }
        // osascript: "0:42: execution error: <Text> (-1743)" -> "<Text> (-1743)"
        var text = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        if let r = text.range(of: "execution error: ") { text = String(text[r.upperBound...]) }
        return L10n.t("app.action.failed", ["error": text.isEmpty ? "?" : text])
    }

    private static func fail(_ message: String) {
        NotificationCenter.default.post(name: didFail, object: nil, userInfo: ["message": message])
    }
}
