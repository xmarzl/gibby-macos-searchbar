import Foundation

/// Zustand „Beim Anmelden starten“ aus Sicht von macOS. Gleiche Rohwerte wie `SMAppService.Status`.
public enum LoginStatus: Int, Sendable, CaseIterable {
    case notRegistered = 0, enabled = 1, requiresApproval = 2, notFound = 3
}

/// Reine Logik zu „Beim Anmelden starten“. Der Wunsch steht in `config.launchAtLogin`; alle Schalter
/// (Allgemein, Info, Einrichtungsassistent) lesen und schreiben nur darüber, die App wendet ihn an.
public enum LaunchAtLogin {
    /// `SMAppService.Status` (oder ein Typ mit denselben Rohwerten); unbekannter Wert = nicht gefunden.
    public static func status<S: RawRepresentable>(_ s: S) -> LoginStatus where S.RawValue == Int {
        LoginStatus(rawValue: s.rawValue) ?? .notFound
    }

    /// Statuszeile unter Info: Textschlüssel, Knopf „Anmeldeobjekte öffnen“, gut (Haken) oder nicht.
    public struct Line: Equatable, Sendable {
        public let key: String
        public let approval: Bool
        public let ok: Bool

        public init(key: String, approval: Bool, ok: Bool) {
            self.key = key
            self.approval = approval
            self.ok = ok
        }
    }

    /// Ein Fehler beim Registrieren oder Abmelden hat Vorrang vor dem Systemzustand.
    public static func line(_ s: LoginStatus, error: String?) -> Line {
        if error != nil { return Line(key: "info.login.failed", approval: s == .requiresApproval, ok: false) }
        return switch s {
        case .enabled: Line(key: "info.login.on", approval: false, ok: true)
        case .notRegistered: Line(key: "info.login.off", approval: false, ok: false)
        case .requiresApproval: Line(key: "info.login.approval", approval: true, ok: false)
        case .notFound: Line(key: "info.login.notFound", approval: false, ok: false)
        }
    }

    /// Wert, den jeder Schalter zeigt.
    public static func isOn(_ c: GibbyConfig) -> Bool { c.launchAtLogin }

    /// Einziger Schreibweg aller Schalter.
    public static func set(_ on: Bool, in c: inout GibbyConfig) { c.launchAtLogin = on }
}

/// Wann der Einrichtungsassistent beim Start erscheint.
public enum SetupLaunch {
    /// UserDefaults: Assistent wurde nach der Installation (oder nach dem Update mit der Frage zum Autostart) einmal gezeigt.
    public static let firstRunKey = "setupFirstRunDone"

    public enum Reason: Equatable, Sendable {
        /// Allererster Start nach der Installation (keine `config.json` vor diesem Start).
        case firstInstall
        /// Bestandsnutzer, erster Start nach dem Update mit der Frage zum Autostart.
        case update
        /// Ein nötiges Recht fehlt (bisherige Regel).
        case missingPermission
    }

    /// nil = nicht zeigen. Der erste Start gilt unabhängig von „Dieses Fenster nicht mehr anzeigen“.
    public static func reason(firstRunDone: Bool, configExisted: Bool, missingRequired: Bool, suppressed: Bool) -> Reason? {
        if !firstRunDone { return configExisted ? .update : .firstInstall }
        return missingRequired && !suppressed ? .missingPermission : nil
    }

    /// Schalter im Assistenten: nach der Installation an, sonst der gespeicherte Wert.
    public static func loginDefault(_ reason: Reason?, current: Bool) -> Bool {
        reason == .firstInstall ? true : current
    }
}
