import Foundation
import GibbyCore

// Selbsttests Phase 33 (P53): „Updates ohne Nachfrage installieren“ (Standard aus). Reine Entscheidungslogik
// (UpdatePolicy), Config-Standard und alte config.json, Texte de == en, Quellprüfung der App. Nur Fakes: kein Netz,
// kein Download, keine Installation.

@MainActor func runCorePhase33() {
    print("== core (Phase 33)")
    runUpdateDecision()
    runUpdateConfig()
    runUpdateTexts()
    runUpdateSources()
}

/// Schalter aus -> nachfragen, nie installieren; Schalter an oder Zustimmung -> installieren; 24 h -> verwerfen.
@MainActor private func runUpdateDecision() {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    let fresh = UpdatePolicy.Pending(version: "0.15.0", loadedAt: t0)
    let step = UpdatePolicy.step
    check(step(fresh, false, t0) == .ask && step(fresh, false, t0.addingTimeInterval(3600)) == .ask,
          "p33: Update bereit + Schalter aus -> Nachfrage")
    let laterAll = stride(from: 0.0, through: 30 * 3600, by: 600).map { step(fresh, false, t0.addingTimeInterval($0)) }
    check(!laterAll.contains(.install), "p33: Schalter aus ohne Zustimmung -> nie installieren (0 bis 30 h)")
    check(step(fresh, true, t0) == .install && step(fresh, true, t0.addingTimeInterval(48 * 3600)) == .install,
          "p33: Schalter an -> installieren (wie bisher)")
    var ok = fresh
    ok.approved = true
    check(step(ok, false, t0) == .install && step(ok, false, t0.addingTimeInterval(48 * 3600)) == .install,
          "p33: Zustimmung -> installieren")
    check(UpdatePolicy.pendingLifetime == 24 * 3600, "p33: unbestätigtes Bundle lebt 24 h")
    check(step(fresh, false, t0.addingTimeInterval(24 * 3600 - 1)) == .ask
          && step(fresh, false, t0.addingTimeInterval(24 * 3600)) == .discard,
          "p33: „Später“ -> nach 24 h verwerfen")
    check(UpdatePolicy.Pending(version: "1", loadedAt: t0).approved == false, "p33: neues Bundle ist nie vorab bestätigt")

    let load = UpdatePolicy.shouldLoad
    check(load("0.15.0", nil), "p33: nichts wartet -> laden")
    check(load("0.15.1", fresh) && load("0.16.0", fresh) && load("1.0", fresh),
          "p33: neuere Version ersetzt wartendes Update")
    check(!load("0.15.0", fresh) && !load("0.14.9", fresh), "p33: gleiche oder ältere Version -> wartendes bleibt")
    check(!load("0.16.0", ok), "p33: bestätigtes Update wird nicht mehr ersetzt")
    check(UpdatePolicy.isNewer("0.15.0", than: "0.14.2") && UpdatePolicy.isNewer("0.14.10", than: "0.14.9")
          && !UpdatePolicy.isNewer("0.14.2", than: "0.14.2") && !UpdatePolicy.isNewer("0.14", than: "0.14.0"),
          "p33: Versionsvergleich numerisch")

    let ret = UpdatePolicy.returnInstalls
    check(ret(true, true, false), "p33: Return bei leerer Leiste installiert das bereite Update")
    check(!ret(false, true, false) && !ret(true, false, false) && !ret(true, true, true),
          "p33: ohne bereites Update, mit Eingabe oder Auswahl wirkt Return wie bisher")
    // Bestehende Regeln bleiben
    check(UpdatePolicy.installDelay == 3 && UpdatePolicy.mayInstall(panelOpen: false, busy: false)
          && !UpdatePolicy.mayInstall(panelOpen: true, busy: false) && !UpdatePolicy.mayInstall(panelOpen: false, busy: true),
          "p33: Einspielen weiter 3 s nach dem Schließen und nur ohne laufende Aktion")
}

/// Standard aus; alte config.json ohne Feld -> aus; falscher Typ -> aus, Problem gemeldet.
@MainActor private func runUpdateConfig() {
    check(GibbyConfig().autoInstallUpdates == false && GibbyConfig().checkUpdates == true,
          "p33: Standard autoInstallUpdates aus, checkUpdates unverändert an")
    let dec = JSONDecoder()
    let old = try? dec.decode(GibbyConfig.self, from: Data(#"{"hotkey":"ctrl+k","checkUpdates":true}"#.utf8))
    check(old?.autoInstallUpdates == false && old?.hotkey == "ctrl+k", "p33: alte config.json ohne Feld -> aus")
    let on = try? dec.decode(GibbyConfig.self, from: Data(#"{"autoInstallUpdates":true}"#.utf8))
    check(on?.autoInstallUpdates == true, "p33: autoInstallUpdates true wird gelesen")
    let enc = (try? JSONEncoder().encode(GibbyConfig())).map { String(decoding: $0, as: UTF8.self) } ?? ""
    check(enc.contains("\"autoInstallUpdates\":false"), "p33: Feld wird gespeichert")

    let dir = tempDir()
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let url = dir.appendingPathComponent("config.json")
    try? Data(#"{"hotkey":"ctrl+k","autoInstallUpdates":"ja"}"#.utf8).write(to: url)
    let store = ConfigStore(directory: dir)
    check(store.config.autoInstallUpdates == false && store.config.hotkey == "ctrl+k"
          && store.problems.joined().contains("autoInstallUpdates"),
          "p33: falscher Typ -> aus, Rest bleibt, Problem gemeldet")
    try? FileManager.default.removeItem(at: dir)
}

/// Neue Texte in de und en vorhanden, Name wie festgelegt.
@MainActor private func runUpdateTexts() {
    let src = p33Sources()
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
    let appKeys = ["app.launcher.update", "app.launcher.updateReady", "app.menu.installUpdate"]
    let setKeys = ["info.autoInstall", "info.autoInstall.hint", "info.status.ready", "info.install", "info.installMode",
                   "info.installMode.ask", "info.installMode.auto", "info.installMode.hint", "general.updates.hint"]
    let missing = appKeys.filter { (value(appDe, $0) ?? "").isEmpty || (value(appEn, $0) ?? "").isEmpty }
        + setKeys.filter { (value(setDe, $0) ?? "").isEmpty || (value(setEn, $0) ?? "").isEmpty }
    check(missing.isEmpty, "p33: Texte de == en (fehlt: \(missing))")
    check(value(setDe, "info.autoInstall") == "Updates ohne Nachfrage installieren"
          && value(setEn, "info.autoInstall") == "Install updates without asking", "p33: Name wie festgelegt (de, en)")
    check(value(appDe, "app.launcher.updateReady") == "Update {version} ist bereit – Return installiert, Esc später"
          && value(appEn, "app.launcher.updateReady") == "Update {version} is ready – Return installs, Esc later",
          "p33: Hinweis in der Suchleiste (de, en)")
    check(value(setDe, "info.install") == "Jetzt installieren" && value(setDe, "info.status.ready") == "Update {version} bereit"
          && value(appDe, "app.menu.installUpdate") == "Update {version} installieren",
          "p33: Knopf, Statuszeile und Menüeintrag (de)")
    check(!(value(setDe, "general.updates.hint") ?? "").contains("installiert sie, wenn die Suchleiste zu ist"),
          "p33: Hinweis unter Allgemein beschreibt kein stilles Installieren mehr")
}

/// Ein Schalter (Berechtigungen) mit Tooltip, Updates-Abschnitt nur lesend; Prüfung vor dem Anbieten und vor dem Ersetzen.
@MainActor private func runUpdateSources() {
    let src = p33Sources()
    let pages = src["Settings/SettingsPages.swift"] ?? "", updater = src["Updater.swift"] ?? ""
    let launcher = src["Launcher.swift"] ?? "", main = src["main.swift"] ?? ""
    check(pages.components(separatedBy: "binder.toggle(\\.autoInstallUpdates)").count == 2,
          "p33: genau ein Schalter für autoInstallUpdates")
    let perm = pages.range(of: "section(S(\"info.permissions\"))"), toggle = pages.range(of: "binder.toggle(\\.autoInstallUpdates)")
    check(perm != nil && toggle != nil && perm!.lowerBound < toggle!.lowerBound,
          "p33: Schalter im Abschnitt Berechtigungen")
    check(pages.contains("row(S(\"info.autoInstall\"), binder.toggle(\\.autoInstallUpdates),")
          && pages.contains("hint: S(\"info.autoInstall.hint\")") && pages.contains("hint: S(\"info.installMode.hint\")"),
          "p33: Schalterzeile und Statuszeile mit Tooltip")
    check(pages.contains("Updater.shared.approve()") && pages.contains("install?.isHidden = Updater.shared.readyVersion == nil"),
          "p33: „Jetzt installieren“ nur bei bereitem Update")
    check(launcher.contains("app.launcher.updateReady") && launcher.contains("Updater.shared.approve()")
          && launcher.contains("UpdatePolicy.returnInstalls("), "p33: Suchleiste: Hinweiszeile, Return stimmt zu")
    check(main.contains("app.menu.installUpdate") && main.contains("Updater.shared.approve()"), "p33: Menüeintrag stimmt zu")
    // Angeboten wird erst nach bestandener Prüfung: `download` wirft bei Prüfsumme, Zip oder Signatur
    let dl = updater.range(of: "let app = try await Self.download("), stage = updater.range(of: "staged = (UpdatePolicy.Pending(")
    check(dl != nil && stage != nil && dl!.upperBound < stage!.lowerBound && updater.contains("UpdatePolicy.zipIsSafe(zip)")
          && updater.contains("guard expected == actual"), "p33: Prüfung scheitert -> nie anbieten (erst prüfen, dann warten)")
    // Vor dem Ersetzen erneut prüfen (Bundle lag im Arbeitsordner)
    if let body = updater.range(of: "private func install(") {
        let rest = updater[body.upperBound...]
        let recheck = rest.range(of: "try Self.check(new, version: version, requirement: requirement)")
        let replace = rest.range(of: "replaceItemAt(dest")
        check(recheck != nil && replace != nil && recheck!.lowerBound < replace!.lowerBound,
              "p33: Bundle wird unmittelbar vor dem Ersetzen erneut geprüft")
    } else {
        check(false, "p33: install(…) gefunden")
    }
    check(updater.contains("UpdatePolicy.step(s.pending, autoInstall: autoInstall") && updater.contains("switchOn: ConfigStore.shared.config.autoInstallUpdates")
          && !updater.contains("approved = ConfigStore"), "p33: Zustimmung nie aus der Config, nur der Schalter selbst")
    check(updater.contains("withTimeInterval: UpdatePolicy.pendingLifetime") && updater.contains("removeItem(at: s.app"),
          "p33: unbestätigtes Bundle wird nach 24 h gelöscht")
}

/// Quellen der App relativ zu Sources/Gibby (nur lesen).
private func p33Sources() -> [String: String] {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Gibby")
    var out: [String: String] = [:]
    for rel in ["main.swift", "AppText.swift", "Updater.swift", "Launcher.swift", "Settings/SettingsPages.swift",
                "Settings/SettingsStrings.swift"] {
        out[rel] = try? String(contentsOf: root.appendingPathComponent(rel), encoding: .utf8)
    }
    return out
}
