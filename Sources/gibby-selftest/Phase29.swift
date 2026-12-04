import Foundation
import GibbyCore

// Phase 29: Ruhezustand ohne stilles Scheitern. Nur Fakes: kein echter Ruhezustand, kein IOKit, kein Skript.
@MainActor func runCorePhase29() {
    print("== core phase 29")
    let blocked = SleepStepResult.failed(code: SleepChain.notPermitted, output: "IOReturn 0xE00002E2")
    let deniedScript = SleepStepResult.failed(code: 1, output: "0:41: execution error: Not authorized to send Apple events to System Events. (-1743)")
    let otherScript = SleepStepResult.failed(code: 1, output: "0:41: execution error: System Events got an error. (-1708)")

    /// Kette mit Fakes; zählt, welche Schritte liefen.
    func chain(_ iokit: SleepStepResult, denied: Bool = false, script: SleepStepResult = .ok,
               pmset: SleepStepResult = .ok) -> (SleepOutcome, [String]) {
        var calls: [String] = []
        let out = SleepChain.run(iokit: { calls.append("iokit"); return iokit }, automationDenied: denied,
                                 script: { calls.append("script"); return script },
                                 pmset: { calls.append("pmset"); return pmset })
        return (out, calls)
    }

    var r = chain(.ok)
    check(r.0 == .done(.iokit) && r.1 == ["iokit"], "sleep: IOKit ok -> fertig, kein Skript, kein pmset")
    r = chain(blocked, script: .ok)
    check(r.0 == .done(.script) && r.1 == ["iokit", "script"], "sleep: IOKit Fehler + Skript ok -> fertig")
    r = chain(blocked, script: deniedScript)
    check(r.0 == .failed(.automationDenied(app: "System Events"), tried: [.iokit, .script]) && r.1 == ["iokit", "script"],
          "sleep: IOKit Fehler + Skript -1743 -> Automation verweigert, kein pmset")
    if case .failed(let f, _) = r.0 {
        check(f.hint == .automation && f.hint?.item.action == .setupAssistant && f.hint?.item.title == "Automation erlauben",
              "sleep: verweigert -> Hinweis-Treffer „Automation erlauben“ öffnet den Assistenten")
    } else { check(false, "sleep: verweigert -> Fehlerzustand") }
    r = chain(blocked, denied: true)
    check(r.0 == .failed(.automationDenied(app: "System Events"), tried: [.iokit]) && r.1 == ["iokit"],
          "sleep: Automation laut Vorprüfung verweigert -> kein Skript")
    r = chain(.failed(code: -1, output: "IOPMFindPowerManagement"), script: otherScript, pmset: .ok)
    check(r.0 == .done(.pmset) && r.1 == ["iokit", "script", "pmset"], "sleep: Skript anderer Fehler -> pmset")
    r = chain(blocked, script: .noEffect, pmset: .ok)
    check(r.0 == .done(.pmset), "sleep: Skript ohne Wirkung (Exit 0, kein Ruhezustand) -> pmset")
    r = chain(blocked, script: .failed(code: 1, output: "User canceled. (-128)"))
    check(r.0 == .cancelled && r.1 == ["iokit", "script"], "sleep: Abbruch (-128) -> still, kein pmset")

    // Meldung des Nutzers (0.13.6): IOKit 0xE00002E2, Skript Exit 0 ohne Wirkung, pmset ebenso -> sichtbar
    r = chain(blocked, script: .noEffect, pmset: .failed(code: 1, output: "Unable to sleep system: error 0xe00002e2"))
    check(r.0 == .failed(.sleepBlocked, tried: [.iokit, .script, .pmset]), "sleep: alle scheitern, 0xE00002E2 -> „gesperrt“")
    r = chain(.failed(code: -1, output: "x"), script: .noEffect, pmset: .noEffect)
    if case .failed(.text(let t), let tried) = r.0 {
        check(tried == [.iokit, .script, .pmset] && t.hasPrefix("Ruhezustand fehlgeschlagen") && !t.contains("{"),
              "sleep: alle scheitern -> Fehlerzustand mit Text (\(t))")
    } else { check(false, "sleep: alle scheitern -> Fehlerzustand (\(r.0))") }
    check(SleepChain.notPermitted == -536870174, "kIOReturnNotPermitted = -536870174 (wie im Log von loginwindow)")

    // Fehlerpfad zeigt immer eine Meldung, auch bei unterdrücktem Assistenten
    let denied = ActionFailure.automationDenied(app: "System Events")
    for suppressed in [false, true] {
        let n = denied.notice(direct: true, panelVisible: false, sinceAction: 60, assistantSuppressed: suppressed)
        check(n.showNow && n.message == "gibby darf System Events nicht steuern." && n.hint?.action == .setupAssistant,
              "Meldung sofort, mit Hinweis-Treffer (Assistent unterdrückt: \(suppressed))")
    }
    let late = ActionFailure.text("x").notice(direct: false, panelVisible: false, sinceAction: 6, assistantSuppressed: false)
    check(!late.showNow && late.message == "x", "nicht direkte späte Meldung: erst beim nächsten Öffnen (5-s-Regel)")
    check(ActionFailure.text("x").notice(direct: false, panelVisible: false, sinceAction: 2, assistantSuppressed: false).showNow,
          "nicht direkte Meldung bis 5 s: sofort")
    check(ActionFailure.sleepBlocked.notice(direct: true, panelVisible: false, sinceAction: 30, assistantSuppressed: true).showNow,
          "direkte Meldung nach 30 s (Kette mit Wartezeit): sofort")
    check(ActionFailure.accessibilityMissing.hint?.item.action == .setupAssistant, "Sperren ohne Bedienungshilfen: Hinweis-Treffer")

    // osascript-Ergebnis aller Skript-Aktionen
    check(ActionFailure.script(exitCode: 0, output: "", app: "Finder") == nil, "Skript ok -> keine Meldung")
    check(ActionFailure.script(exitCode: 1, output: "User canceled. (-128)", app: "System Events") == nil, "Skript -128 -> still")
    check(ActionFailure.script(exitCode: 1, output: "x (-1743)", app: "Finder") == .automationDenied(app: "Finder"), "Skript -1743 -> verweigert")
    check(ActionFailure.script(exitCode: 1, output: "x (-10004)", app: "Music") == .automationDenied(app: "Music"), "Skript -10004 -> verweigert")
    check(ActionFailure.script(exitCode: 1, output: "0:12: execution error: Finder got an error. (-1708)\n", app: "Finder")
          == .text("Aktion fehlgeschlagen: Finder got an error. (-1708)"), "Skript anderer Fehler -> Text ohne Position")
    check(ActionFailure.script(exitCode: 1, output: "", app: nil) == .text("Aktion fehlgeschlagen: exit 1"), "pmset ohne Ausgabe -> Exit-Code")

    // Protokoll: Fehlernummer öffentlich, Ausgabe gekürzt und ohne Home-Pfad
    check(ActionLog.errorNumber("0:41: execution error: Not authorized (-1743)") == -1743 && ActionLog.errorNumber("ok") == 0,
          "Protokoll: AppleScript-Fehlernummer")
    let clipped = ActionLog.clip("Fehler in /Users/someone/Library/x\nzweite Zeile " + String(repeating: "a", count: 300), home: "/Users/someone")
    check(clipped.count == 200 && clipped.hasPrefix("Fehler in ~/Library/x zweite Zeile") && !clipped.contains("/Users/"),
          "Protokoll: höchstens 200 Zeichen, eine Zeile, Home als ~")

    // Texte de und en vorhanden
    let keys = ["action.failed", "action.automationDenied", "action.accessibilityMissing", "action.sleep.blocked",
                "action.sleep.failed", "action.sleep.noEffect", "action.hint.automation", "action.hint.accessibility",
                "action.hint.subtitle"]
    let de = keys.map { L10n.t($0) }
    L10n.set(language: "en")
    let en = keys.map { L10n.t($0) }
    check(ActionFailure.sleepBlocked.message.hasPrefix("Sleep not possible") && FailureHint.automation.item.title == "Allow Automation",
          "englische Meldung und Hinweis")
    L10n.set(language: "de")
    check(zip(keys, zip(de, en)).allSatisfy { k, t in t.0 != k && t.1 != k && t.0 != t.1 }, "Texte de und en für alle Meldungen")
}
