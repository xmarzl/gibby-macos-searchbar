import Foundation
import GibbyCore

// Selbsttests Phase 32 (P52): „Beim Anmelden starten“ im Einrichtungsassistenten und unter Info.
// Reine Logik (SetupLaunch, LaunchAtLogin) und Quellprüfung der App-Texte; nie SMAppService, nie Systemeinstellungen.

/// Fake mit den Rohwerten von `SMAppService.Status` (der Selbsttest hängt nicht an ServiceManagement).
private enum FakeStatus: Int { case notRegistered, enabled, requiresApproval, notFound, future = 9 }

@MainActor func runCorePhase32() {
    print("== core (Phase 32)")
    runSetupDecision()
    runLoginLines()
    runLoginSwitches()
    runLoginTexts()
}

/// Assistent zeigen? Erststart, Update-Bestandsnutzer, fehlendes Recht, unterdrückt, schon gefragt.
@MainActor private func runSetupDecision() {
    let r = SetupLaunch.reason
    check(SetupLaunch.firstRunKey == "setupFirstRunDone", "p32: Merker heißt setupFirstRunDone")
    check(r(false, false, false, false) == .firstInstall, "p32: allererster Start nach der Installation -> zeigen")
    check(r(false, false, false, true) == .firstInstall && r(false, false, true, true) == .firstInstall,
          "p32: Erststart unabhängig von „nicht mehr anzeigen“")
    check(r(false, true, false, false) == .update && r(false, true, false, true) == .update,
          "p32: Bestandsnutzer ohne Frage -> einmal zeigen (auch unterdrückt, ohne fehlendes Recht)")
    check(r(true, true, true, false) == .missingPermission && r(true, false, true, false) == .missingPermission,
          "p32: schon gefragt, Recht fehlt -> zeigen (bisherige Regel)")
    check(r(true, true, true, true) == nil, "p32: schon gefragt, Recht fehlt, unterdrückt -> nicht zeigen")
    check(r(true, true, false, false) == nil && r(true, false, false, true) == nil,
          "p32: schon gefragt, alle Rechte da -> nicht zeigen")
    check(SetupLaunch.loginDefault(.firstInstall, current: false), "p32: Erstinstallation -> Schalter an")
    check(!SetupLaunch.loginDefault(.update, current: false) && SetupLaunch.loginDefault(.update, current: true),
          "p32: Update -> Schalter auf dem aktuellen Wert")
    check(!SetupLaunch.loginDefault(.missingPermission, current: false) && !SetupLaunch.loginDefault(nil, current: false),
          "p32: sonst kein Umschalten")
    check(GibbyConfig().launchAtLogin == false, "p32: Standard in der Config bleibt aus (nur der Assistent schlägt an vor)")
}

/// Statuszeile aus `SMAppService.Status` (über Fake gleicher Rohwerte).
@MainActor private func runLoginLines() {
    check(LaunchAtLogin.status(FakeStatus.notRegistered) == .notRegistered && LaunchAtLogin.status(FakeStatus.enabled) == .enabled
          && LaunchAtLogin.status(FakeStatus.requiresApproval) == .requiresApproval
          && LaunchAtLogin.status(FakeStatus.notFound) == .notFound,
          "p32: Rohwerte 0…3 wie SMAppService.Status")
    check(LaunchAtLogin.status(FakeStatus.future) == .notFound, "p32: unbekannter Rohwert -> Nicht gefunden")
    let l = LaunchAtLogin.line
    check(l(.enabled, nil) == .init(key: "info.login.on", approval: false, ok: true), "p32: enabled -> Aktiv (Haken)")
    check(l(.notRegistered, nil) == .init(key: "info.login.off", approval: false, ok: false), "p32: notRegistered -> Aus")
    check(l(.requiresApproval, nil) == .init(key: "info.login.approval", approval: true, ok: false),
          "p32: requiresApproval -> Freigabe nötig, Knopf „Anmeldeobjekte öffnen“")
    check(l(.notFound, nil) == .init(key: "info.login.notFound", approval: false, ok: false), "p32: notFound -> Nicht gefunden")
    check(l(.notRegistered, "x").key == "info.login.failed" && !l(.enabled, "x").ok && l(.requiresApproval, "x").approval,
          "p32: Fehler hat Vorrang, Knopf bleibt bei nötiger Freigabe")
}

/// Allgemein, Info und Assistent zeigen immer denselben Wert (eine Quelle, ein Schreibweg).
@MainActor private func runLoginSwitches() {
    var c = GibbyConfig()
    var ok = true
    for (source, on) in [("Assistent", true), ("Info", false), ("Allgemein", true), ("Assistent", false), ("Info", true)] {
        LaunchAtLogin.set(on, in: &c)
        let general = c.launchAtLogin, info = c.launchAtLogin, setup = LaunchAtLogin.isOn(c)
        if !(general == on && info == on && setup == on) { ok = false; print("     \(source) -> \(on) nicht synchron") }
    }
    check(ok, "p32: Umschalten an einem Ort -> alle drei Schalter gleich")

    let src = appSources()
    let pages = src["Settings/SettingsPages.swift"] ?? "", setup = src["Setup/SetupAssistant.swift"] ?? ""
    check(pages.components(separatedBy: "binder.toggle(\\.launchAtLogin)").count == 3,
          "p32: Allgemein und Info binden denselben Config-Wert (binder.toggle(\\.launchAtLogin))")
    check(setup.contains("LaunchAtLogin.set(on, in: &$0)") && setup.contains("LaunchAtLogin.isOn(ConfigStore.shared.config)")
          && setup.contains("self?.view?.syncLogin()"),
          "p32: Assistent schreibt über die Config und folgt Änderungen von außen")
    check(setup.contains("SetupLaunch.reason(firstRunDone: false") && setup.contains("SetupLaunch.firstRunKey"),
          "p32: Assistent nutzt die Entscheidung und den Merker")
    let login = src["Setup/LoginItem.swift"] ?? ""
    check(login.contains("Logger(subsystem: \"local.gibby\", category: \"login\")") && login.contains("log.error("),
          "p32: Fehler beim Anmeldeobjekt im Systemprotokoll (local.gibby, login)")
    check(src["main.swift"]?.contains("LoginItem.apply(") == true && !(src["main.swift"] ?? "").contains("service.register()"),
          "p32: applyLogin geht über LoginItem (Fehler sichtbar)")
    // Kennung der Anmeldeobjekte nur lesen (Info.plist der Systemerweiterung), nie öffnen
    let id = "com.apple.LoginItems-Settings.extension"
    check(login.contains("x-apple.systempreferences:" + id), "p32: Knopf öffnet Systemeinstellungen > Anmeldeobjekte")
    let plist = URL(fileURLWithPath: "/System/Library/ExtensionKit/Extensions/LoginItems.appex/Contents/Info.plist")
    if let d = NSDictionary(contentsOf: plist), let bundle = d["CFBundleIdentifier"] as? String {
        check(bundle == id, "p32: Kennung \(id) laut LoginItems.appex")
    } else {
        print("     LoginItems.appex nicht lesbar, Kennung nicht verglichen")
    }
}

/// Texte de == en (Assistent und Info), Tooltip an beiden Info-Zeilen.
@MainActor private func runLoginTexts() {
    let src = appSources()
    let app = src["AppText.swift"] ?? "", strings = src["Settings/SettingsStrings.swift"] ?? ""
    func halves(_ s: String, _ marker: String) -> (String, String) {
        guard let r = s.range(of: marker) else { return ("", "") }
        return (String(s[..<r.lowerBound]), String(s[r.upperBound...]))
    }
    func value(_ s: String, _ key: String) -> String? {
        guard let r = s.range(of: "\"\(key)\": \""), let end = s[r.upperBound...].firstIndex(of: "\n") else { return nil }
        let v = s[r.upperBound..<end].trimmingCharacters(in: .whitespaces)
        return v.hasSuffix("\",") ? String(v.dropLast(2)) : nil
    }
    let (appDe, appEn) = halves(app, "\"en\": [")
    let (setDe, setEn) = halves(strings, "static let en")
    let appKeys = ["app.setup.login.name", "app.setup.login.purpose"]
    let setKeys = ["info.login", "info.login.status", "info.login.status.hint", "info.login.on", "info.login.off",
                   "info.login.approval", "info.login.notFound", "info.login.failed", "info.login.open"]
    let missing = appKeys.filter { (value(appDe, $0) ?? "").isEmpty || (value(appEn, $0) ?? "").isEmpty }
        + setKeys.filter { (value(setDe, $0) ?? "").isEmpty || (value(setEn, $0) ?? "").isEmpty }
    check(missing.isEmpty, "p32: Texte de == en (fehlt: \(missing))")
    let lines = LoginStatus.allCases.map { LaunchAtLogin.line($0, error: nil).key } + [LaunchAtLogin.line(.enabled, error: "x").key]
    check(Set(lines).isSubset(of: Set(setKeys)), "p32: jede Statuszeile hat einen Text")
    check(value(appDe, "app.setup.login.purpose") == "Damit ich nach jedem Neustart sofort bereit bin."
          && value(appEn, "app.setup.login.purpose") == "So I am ready right after every restart.",
          "p32: Untertitel im Assistenten wie vorgegeben")
    check(value(setDe, "info.login.approval") == "Freigabe nötig in Systemeinstellungen > Allgemein > Anmeldeobjekte"
          && value(setDe, "info.login.open") == "Anmeldeobjekte öffnen" && value(setDe, "info.login") == "Beim Anmelden starten",
          "p32: Info-Texte wie vorgegeben")
    // Ein Begriff je Sprache: Allgemein, Info und Assistent gleich beschriftet
    let labels = [(setDe, setEn, "general.login"), (setDe, setEn, "info.login"), (appDe, appEn, "app.setup.login.name")]
    check(labels.allSatisfy { value($0.0, $0.2) == "Beim Anmelden starten" && value($0.1, $0.2) == "Start at login" },
          "p32: gleiche Beschriftung in allen drei Orten (de „Beim Anmelden starten“, en „Start at login“)")
    check(value(appDe, "app.login.failed")?.hasPrefix("Beim Anmelden starten:") == true
          && value(appEn, "app.login.failed")?.hasPrefix("Start at login:") == true, "p32: Fehlermeldung mit demselben Begriff")
    let readme = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("README.md"), encoding: .utf8)) ?? ""
    let other = ["open at login", "launch at login", "bei anmeldung starten"]
    check(readme.contains("Start at login") && !other.contains { readme.lowercased().contains($0) }
          && !other.contains { (setDe + setEn + appDe + appEn).lowercased().contains($0) },
          "p32: keine abweichenden Begriffe in Texten und README")
    let pages = src["Settings/SettingsPages.swift"] ?? ""
    let terms = "terms: \"Login Autostart Anmeldeobjekte Login Items\""
    check(pages.components(separatedBy: terms).count == 4, "p32: gleiche Suchbegriffe an den Schalter- und Statuszeilen")
    check(pages.contains("row(S(\"info.login\"), binder.toggle(\\.launchAtLogin),")
          && pages.contains("hint: S(\"info.login.status.hint\")"), "p32: Info-Zeilen mit Tooltip")
}

/// Quellen der App relativ zu Sources/Gibby (nur lesen).
private func appSources() -> [String: String] {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Gibby")
    var out: [String: String] = [:]
    for rel in ["main.swift", "AppText.swift", "Settings/SettingsPages.swift", "Settings/SettingsStrings.swift",
                "Setup/SetupAssistant.swift", "Setup/LoginItem.swift"] {
        out[rel] = try? String(contentsOf: root.appendingPathComponent(rel), encoding: .utf8)
    }
    return out
}
