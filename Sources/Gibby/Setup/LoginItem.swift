import AppKit
import os
import ServiceManagement
import GibbyCore

/// „Beim Anmelden starten“ über `SMAppService.mainApp`. Wunsch in `config.launchAtLogin`, Zustand von macOS.
/// Protokoll: `/usr/bin/log show --predicate 'subsystem == "local.gibby" && category == "login"'`.
@MainActor
enum LoginItem {
    /// Nach jedem Anwenden (Info-Seite frischt die Statuszeile auf).
    static let didChange = Notification.Name("GibbyLoginItemDidChange")
    /// Systemeinstellungen > Allgemein > Anmeldeobjekte
    /// (CFBundleIdentifier aus /System/Library/ExtensionKit/Extensions/LoginItems.appex/Contents/Info.plist).
    static let settingsURL = URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension")!
    private static let log = Logger(subsystem: "local.gibby", category: "login")
    /// Fehler des letzten Registrierens oder Abmeldens, nil nach Erfolg.
    private(set) static var lastError: String?
    /// Zustand laut macOS (nur lesen); im Render-Harness ersetzbar.
    static var status: () -> LoginStatus = { LaunchAtLogin.status(SMAppService.mainApp.status) }

    /// Wunsch anwenden. Rückgabe: Meldungen für die Statuszeile der Suchleiste.
    static func apply(_ on: Bool, silent: Bool) -> [String] {
        let service = SMAppService.mainApp
        var problems: [String] = []
        lastError = nil
        do {
            if on {
                if service.status != .enabled { try service.register() }
                if service.status == .requiresApproval {
                    log.notice("Anmeldeobjekt wartet auf Freigabe")
                    problems = [L10n.t("app.login.approval")]
                }
            } else if service.status == .enabled || service.status == .requiresApproval {
                try service.unregister()
            }
            log.info("Beim Anmelden starten \(on ? "an" : "aus", privacy: .public), Status \(service.status.rawValue)")
        } catch {
            let text = error.localizedDescription
            log.error("\(on ? "register" : "unregister", privacy: .public) fehlgeschlagen: \(text, privacy: .public)")
            lastError = text
            if !silent || on { problems = [L10n.t("app.login.failed", ["error": text])] }
        }
        NotificationCenter.default.post(name: didChange, object: nil)
        return problems
    }
}
