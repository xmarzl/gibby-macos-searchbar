import Foundation

/// Gescheiterte Aktion aus der Leiste (Skript, pmset, IOKit). Die App zeigt `message` in der Statuszeile
/// und, falls vorhanden, `hint` als Treffer darunter.
public enum ActionFailure: Equatable, Sendable {
    case automationDenied(app: String)   // AppleScript -1743/-10004 bzw. Recht verweigert
    case accessibilityMissing            // Sperren ohne Bedienungshilfen
    case sleepBlocked                    // kIOReturnNotPermitted: macOS lässt keinen Ruhezustand zu
    case text(String)                    // fertiger Text

    public var message: String {
        switch self {
        case .automationDenied(let app): L10n.t("action.automationDenied", ["app": app])
        case .accessibilityMissing: L10n.t("action.accessibilityMissing")
        case .sleepBlocked: L10n.t("action.sleep.blocked")
        case .text(let t): t
        }
    }

    public var hint: FailureHint? {
        switch self {
        case .automationDenied: .automation
        case .accessibilityMissing: .accessibility
        case .sleepBlocked, .text: nil
        }
    }

    /// Ergebnis eines osascript-Aufrufs (stderr und stdout zusammen). nil = Erfolg oder Abbruch durch den Nutzer (-128).
    /// `app`: gesteuerte App, für die Meldung bei fehlendem Automation-Recht.
    public static func script(exitCode: Int32, output: String, app: String?) -> ActionFailure? {
        guard exitCode != 0, !output.contains("(-128)") else { return nil }
        if let app, output.contains("(-1743)") || output.contains("(-10004)") { return .automationDenied(app: app) }
        // osascript: "0:42: execution error: <Text> (-1708)" -> "<Text> (-1708)"
        var text = output.trimmingCharacters(in: .whitespacesAndNewlines)
        if let r = text.range(of: "execution error: ") { text = String(text[r.upperBound...]) }
        if text.isEmpty { text = "exit \(exitCode)" }
        return .text(L10n.t("action.failed", ["error": String(text.prefix(160))]))
    }

    /// Anzeige einer Meldung. Eine direkte Nutzeraktion meldet immer sofort; sonst nur bei offener Leiste oder
    /// bis 5 s nach der letzten Aktion (eine späte Meldung soll anderen Apps nicht den Fokus nehmen), dann beim
    /// nächsten Öffnen. „Dieses Fenster nicht mehr anzeigen“ (`assistantSuppressed`) ändert daran nichts:
    /// Text und Hinweis-Treffer kommen immer, ein Klick darauf öffnet den Assistenten trotzdem.
    public func notice(direct: Bool, panelVisible: Bool, sinceAction: TimeInterval,
                       assistantSuppressed: Bool) -> FailureNotice {
        FailureNotice(message: message, hint: hint?.item, showNow: direct || panelVisible || sinceAction < 5)
    }
}

public struct FailureNotice: Equatable, Sendable {
    public let message: String
    public let hint: SearchItem?
    public let showNow: Bool
}

/// Hinweis-Treffer nach einer Meldung: Enter oder Klick öffnet den Einrichtungsassistenten.
public enum FailureHint: String, Sendable {
    case automation, accessibility

    public var item: SearchItem {
        let symbol = self == .automation ? "gearshape.2.fill" : "accessibility"
        return SearchItem(id: "hint:" + rawValue, kind: .settings, title: L10n.t("action.hint." + rawValue),
                          subtitle: L10n.t("action.hint.subtitle"), path: nil, argument: "",
                          action: .setupAssistant, icon: .symbol(symbol))
    }
}

// MARK: Ruhezustand

public enum SleepStep: String, Sendable { case iokit, script, pmset }

/// Ergebnis eines Schritts der Kette.
public enum SleepStepResult: Equatable, Sendable {
    case ok
    case noEffect                              // ohne Fehler zurück, aber der Mac schlief nicht ein
    case failed(code: Int32, output: String)   // IOReturn bzw. Exit-Code, dazu stderr/stdout
}

public enum SleepOutcome: Equatable, Sendable {
    case done(SleepStep)
    case cancelled
    case failed(ActionFailure, tried: [SleepStep])
}

/// Ruhezustand ohne Root: IOKit (`IOPMSleepSystem`), sonst AppleScript an System Events (nur ohne verweigertes
/// Automation-Recht), sonst `pmset sleepnow`. Die Schritte kommen von außen (App: echte Aufrufe, Selbsttest: Fakes).
public enum SleepChain {
    /// kIOReturnNotPermitted (0xE00002E2): Ruhezustand gesperrt, z. B. per `pmset disablesleep 1`.
    public static let notPermitted = Int32(bitPattern: 0xE000_02E2)
    private static let systemEvents = "System Events"

    public static func run(iokit: () -> SleepStepResult, automationDenied: Bool,
                           script: () -> SleepStepResult, pmset: () -> SleepStepResult) -> SleepOutcome {
        let first = iokit()
        if first == .ok { return .done(.iokit) }
        if automationDenied { return .failed(.automationDenied(app: systemEvents), tried: [.iokit]) }
        let second = script()
        if second == .ok { return .done(.script) }
        // Fehlendes Recht oder Abbruch: pmset hilft nicht weiter (wie bisher `sleepNeedsPmset`)
        if case .failed(let code, let out) = second, code != 0, !SystemCommand.sleepNeedsPmset(exitCode: code, stderr: out) {
            return out.contains("(-128)") ? .cancelled : .failed(.automationDenied(app: systemEvents), tried: [.iokit, .script])
        }
        let third = pmset()
        if third == .ok { return .done(.pmset) }
        let tried: [SleepStep] = [.iokit, .script, .pmset]
        let all = [first, second, third]
        if all.contains(where: isNotPermitted) { return .failed(.sleepBlocked, tried: tried) }
        return .failed(.text(L10n.t("action.sleep.failed", ["error": detail(third)])), tried: tried)
    }

    static func isNotPermitted(_ r: SleepStepResult) -> Bool {
        guard case .failed(let code, let out) = r else { return false }
        return code == notPermitted || out.lowercased().contains("e00002e2")
    }

    private static func detail(_ r: SleepStepResult) -> String {
        guard case .failed(let code, let out) = r else { return L10n.t("action.sleep.noEffect") }
        let line = out.split(whereSeparator: \.isNewline).first.map(String.init)?.trimmingCharacters(in: .whitespaces) ?? ""
        return line.isEmpty ? "exit \(code)" : String(line.prefix(160))
    }
}

// MARK: Protokoll

/// Hilfen für das Protokoll der Aktionen (os_log, Subsystem `local.gibby`, Kategorie `actions`).
public enum ActionLog {
    /// Ausgabe für das Protokoll: Home-Ordner als `~`, eine Zeile, höchstens 200 Zeichen.
    public static func clip(_ text: String, home: String = NSHomeDirectory()) -> String {
        var s = text
        if !home.isEmpty { s = s.replacingOccurrences(of: home, with: "~") }
        s = s.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        return String(s.prefix(200))
    }

    /// Letzte AppleScript-Fehlernummer in der Ausgabe, z. B. "… (-1743)" -> -1743. Sonst 0.
    public static func errorNumber(_ text: String) -> Int {
        var result = 0
        var rest = Substring(text)
        while let open = rest.range(of: "(-") {
            let tail = rest[open.upperBound...]
            if let close = tail.firstIndex(of: ")"), let n = Int(tail[..<close]) { result = -n }
            rest = tail
        }
        return result
    }
}
