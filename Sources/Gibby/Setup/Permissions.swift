import AppKit
import ApplicationServices
import Carbon
import Contacts
import GibbyCore

/// Systemrechte, die gibby braucht. `isGranted` fragt nie nach; wegen Automation nicht auf dem Hauptthread aufrufen.
/// Ohne festes Zertifikat (ad-hoc) hängen Rechte am cdhash und fehlen nach jedem Update.
enum Permission: String, CaseIterable, Sendable {
    case fullDisk, accessibility, automation, contacts, music

    var name: String { L10n.t("app.setup.\(rawValue).name") }
    var purpose: String { L10n.t("app.setup.\(rawValue).purpose") }

    /// Zeilen des Assistenten: Kontakte und Musik nur bei eingeschalteter Funktion.
    static var active: [Permission] {
        let c = ConfigStore.shared.config
        return allCases.filter { $0 == .contacts ? c.contacts.enabled : $0 == .music ? c.music.enabled : true }
    }

    /// Optional: zählt weder für „Assistent beim Start zeigen“ noch für „Fertig“ (Musik ist standardmäßig an).
    var isOptional: Bool { self == .music }

    var symbol: String {
        switch self {
        case .fullDisk: "internaldrive.fill"
        case .accessibility: "accessibility"
        case .automation: "gearshape.2.fill"
        case .contacts: "person.fill"
        case .music: "music.note"
        }
    }

    var color: NSColor {
        switch self {
        case .fullDisk: .systemGray
        case .accessibility: .systemBlue
        case .automation: .systemIndigo
        case .contacts: .systemBrown
        case .music: .systemPink
        }
    }

    /// Bereich „Datenschutz & Sicherheit“ in den Systemeinstellungen.
    var settingsURL: URL {
        let anchor = switch self {
        case .fullDisk: "AllFiles"
        case .accessibility: "Accessibility"
        case .automation, .music: "Automation"
        case .contacts: "Contacts"
        }
        return URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_" + anchor)!
    }

    /// Ziele der AppleScripts aus Actions (Papierkorb, Abmelden, Neustart). Musik hat eine eigene Zeile.
    static let automationTargets = ["com.apple.systemevents", "com.apple.finder"]

    var isGranted: Bool {
        switch self {
        case .fullDisk: Self.canReadProtectedFile()
        case .accessibility: AXIsProcessTrusted()
        case .automation: Self.automationTargets.allSatisfy(Self.automationGranted)
        case .contacts: CNContactStore.authorizationStatus(for: .contacts) == .authorized
        case .music: Self.automationGranted(AppleMusic.bundleID)
        }
    }

    /// Ziel läuft nicht (procNotFound): letzter bekannter Stand, sonst flackert die Anzeige,
    /// sobald System Events sich im Leerlauf beendet.
    static func automationGranted(_ bundleID: String) -> Bool {
        let key = "gibby.automationGranted." + bundleID
        let status = automation(bundleID, ask: false)
        if status == OSStatus(procNotFound) { return UserDefaults.standard.bool(forKey: key) }
        let granted = status == noErr
        UserDefaults.standard.set(granted, forKey: key)
        return granted
    }

    /// Alle nötigen Rechte auf einmal (Hintergrund-Thread).
    static func snapshot() -> [Permission: Bool] {
        Dictionary(uniqueKeysWithValues: active.map { ($0, $0.isGranted) })
    }

    /// Festplattenvollzugriff: geschützte Dateien lassen sich nur damit öffnen. Kein Systemdialog.
    private static func canReadProtectedFile() -> Bool {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        for rel in ["Library/Application Support/com.apple.TCC/TCC.db", "Library/Safari/Bookmarks.plist"] {
            let fd = open(home + "/" + rel, O_RDONLY)
            if fd >= 0 { close(fd); return true }
        }
        return false
    }

    /// noErr = erlaubt, errAEEventNotPermitted = verweigert, errAEEventWouldRequireUserConsent = noch nicht gefragt,
    /// procNotFound = Ziel läuft nicht. Mit `ask` blockiert der Aufruf bis zur Antwort des Nutzers.
    static func automation(_ bundleID: String, ask: Bool) -> OSStatus {
        var target = AEAddressDesc()
        let made = bundleID.withCString { AECreateDesc(DescType(typeApplicationBundleID), $0, strlen($0), &target) }
        guard made == noErr else { return OSStatus(made) }
        defer { AEDisposeDesc(&target) }
        return AEDeterminePermissionToAutomateTarget(&target, AEEventClass(typeWildCard), AEEventID(typeWildCard), ask)
    }
}

/// „Erlauben“: Systemabfrage auslösen, wo es eine gibt, sonst den passenden Bereich der Systemeinstellungen öffnen.
@MainActor
enum PermissionRequest {
    private static var askedAccessibility = false

    /// `tccutil reset <Dienst> <eigene Bundle-ID>`: betrifft nur gibby, braucht kein Admin-Recht.
    private static func resetOwnEntry(_ service: String) {
        guard let id = Bundle.main.bundleIdentifier else { return }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
        p.arguments = ["reset", service, id]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try? p.run()
        p.waitUntilExit()
    }

    static func start(_ p: Permission, done: @escaping @MainActor () -> Void) {
        switch p {
        case .fullDisk:
            NSWorkspace.shared.open(p.settingsURL)
            done()
        case .accessibility:
            // Ein alter Eintrag (andere Signatur) steht in den Einstellungen auf „an“, gilt aber nicht.
            // Eigenen Eintrag zurücksetzen, dann fragt macOS neu und legt ihn passend zur Signatur an.
            if !askedAccessibility, !AXIsProcessTrusted() { resetOwnEntry("Accessibility") }
            if askedAccessibility || AXIsProcessTrusted() {
                NSWorkspace.shared.open(p.settingsURL)
            } else {
                askedAccessibility = true
                _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
                NSWorkspace.shared.open(p.settingsURL)
            }
            done()
        case .contacts:
            // Nur beim ersten Mal fragt macOS selbst, danach bleibt nur der Bereich in den Systemeinstellungen.
            guard CNContactStore.authorizationStatus(for: .contacts) == .notDetermined else {
                NSWorkspace.shared.open(p.settingsURL)
                done()
                return
            }
            CNContactStore().requestAccess(for: .contacts) { _, _ in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        ContactsLoader.shared.reload()
                        done()
                    }
                }
            }
        case .music:
            // Klick auf „Erlauben“ in der Musik-Zeile: Musik bei Bedarf im Hintergrund starten, dann fragen.
            launchTargets([AppleMusic.bundleID]) {
                DispatchQueue.global(qos: .userInitiated).async {
                    let status = askAutomation(AppleMusic.bundleID)
                    _ = Permission.music.isGranted
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated {
                            if status != noErr { NSWorkspace.shared.open(p.settingsURL) }
                            done()
                        }
                    }
                }
            }
        case .automation:
            launchTargets(Permission.automationTargets) {
                DispatchQueue.global(qos: .userInitiated).async {
                    let results = Permission.automationTargets.map { askAutomation($0) }
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated {
                            // Bereits verweigert: keine Abfrage mehr möglich, also Einstellungen öffnen.
                            if results.contains(where: { $0 != noErr }) { NSWorkspace.shared.open(p.settingsURL) }
                            done()
                        }
                    }
                }
            }
        }
    }

    /// Musik aus der Leiste („Musik freigeben“): läuft Musik und wurde noch nicht gefragt, fragt macOS im Hintergrund;
    /// sonst (verweigert, Musik zu) öffnet der Einrichtungsassistent.
    static func requestMusic() {
        DispatchQueue.global(qos: .userInitiated).async {
            let status = Permission.automation(AppleMusic.bundleID, ask: false)
            if status == OSStatus(errAEEventWouldRequireUserConsent) {
                _ = Permission.automation(AppleMusic.bundleID, ask: true)
                _ = Permission.music.isGranted
                return
            }
            DispatchQueue.main.async { NotificationCenter.default.post(name: SetupAssistant.openRequest, object: nil) }
        }
    }

    /// Abfrage braucht ein laufendes Ziel. Ziele starten im Hintergrund; kurz auf die Anmeldung warten.
    private nonisolated static func askAutomation(_ id: String) -> OSStatus {
        var status = Permission.automation(id, ask: true)
        for _ in 0..<10 where status == OSStatus(procNotFound) {
            Thread.sleep(forTimeInterval: 0.3)
            status = Permission.automation(id, ask: true)
        }
        return status
    }

    /// Startet nicht laufende Ziele ohne Aktivierung, danach `next`. Nur nach Klick auf „Erlauben“.
    private static func launchTargets(_ ids: [String], then next: @escaping @Sendable () -> Void) {
        let missing = ids.filter {
            NSRunningApplication.runningApplications(withBundleIdentifier: $0).isEmpty
        }.compactMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }
        guard !missing.isEmpty else { next(); return }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = false
        config.addsToRecentItems = false
        let group = DispatchGroup()
        for url in missing {
            group.enter()
            NSWorkspace.shared.openApplication(at: url, configuration: config) { _, _ in group.leave() }
        }
        group.notify(queue: .global(), execute: next)
    }
}
