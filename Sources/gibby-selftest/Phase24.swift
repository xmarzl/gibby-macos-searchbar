import Foundation
import GibbyCore

// Selbsttests Phase 24 (P42): Spotlight-Einstellungen öffnen Spotlight statt Siri, Mail-Prädikat deckt alle
// Nachrichtentypen des Mail-Importers ab, Diagnose trennt „keine lokalen Mails“ von „Dateien da, nicht indexiert“.
// Nur URL-Bildung und Info.plists des Systems (lesen), nie öffnen, nie Mails lesen.

@MainActor func runCorePhase24() {
    print("== core (Phase 24)")

    // URL: Kennung der Spotlight-Erweiterung, nicht die alte Kennung (zeigt ab macOS 27 auf Siri)
    let id = "com.apple.Spotlight-Settings.extension"
    check(MailIndex.settingsURL == "x-apple.systempreferences:" + id && URL(string: MailIndex.settingsURL) != nil
          && !MailIndex.settingsURL.contains("com.apple.preference.spotlight") && !MailIndex.settingsURL.contains("?"),
          "URL Spotlight-Einstellungen: \(MailIndex.settingsURL)")
    func plist(_ path: String) -> [String: Any]? {
        (try? Data(contentsOf: URL(fileURLWithPath: path))).flatMap {
            try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any]
        }
    }
    let ext = "/System/Library/ExtensionKit/Extensions/"
    func settings(_ p: [String: Any]) -> [String: Any]? {
        (p["EXAppExtensionAttributes"] as? [String: Any])?["SettingsExtensionAttributes"] as? [String: Any]
    }
    if let spotlight = plist(ext + "SpotlightPreferenceExtension.appex/Contents/Info.plist") {
        let attrs = settings(spotlight)
        check(spotlight["CFBundleIdentifier"] as? String == id && attrs?["allowsXAppleSystemPreferencesURLScheme"] as? Bool == true,
              "System: Spotlight-Erweiterung heißt \(id) und nimmt x-apple.systempreferences an")
    }
    if let siri = plist(ext + "SiriPreferenceExtension.appex/Contents/Info.plist"),
       let legacy = settings(siri)?["legacyBundleIdentifier"] as? [String],
       legacy.contains("com.apple.preference.spotlight") {
        check(siri["CFBundleIdentifier"] as? String != id, "System: alte Kennung gehört auch zu Siri, daher neue Kennung")
    }

    // Prädikat: jeder Nachrichtentyp des Mail-Importers (ohne Anhangsteile .part) steckt in der Abfrage
    let all = MailSearch.query("*") ?? "", word = MailSearch.query("rechnung") ?? ""
    var types = [MailSearch.contentType]
    if let importer = plist("/System/Library/Spotlight/Mail.mdimporter/Contents/Info.plist"),
       let docs = importer["CFBundleDocumentTypes"] as? [[String: Any]] {
        types = docs.flatMap { ($0["LSItemContentTypes"] as? [String]) ?? [] }.filter { !$0.hasSuffix(".part") }
        check(!types.isEmpty, "Mail-Importer nennt Nachrichtentypen: \(types)")
    }
    check(types.allSatisfy { all.contains("kMDItemContentType == \"\($0)\"") && word.contains("kMDItemContentType == \"\($0)\"") },
          "Prädikat fragt alle Mail-Typen ab (\(types))")

    // Zustandsmaschine: 0 Dateien = keine lokalen Mails; Dateien da und 0 im Index = nicht indexiert
    func h(_ f: MailFolder, _ i: Int?) -> MailIndexHealth {
        MailIndex.health(folder: f, indexed: i, spotlight: .on, authorized: true)
    }
    let empty = MailFolder(path: "/x/Library/Mail/V10"), full = MailFolder(path: "/x/Library/Mail/V10", count: 12)
    check(h(MailFolder(), 0) == .notSetUp && h(empty, 0) == .notSetUp && h(empty, nil) == .notSetUp
          && h(full, 0) == .notIndexed(files: 12, more: false) && h(full, 12) == .complete(12)
          && h(full, 5) == .partial(indexed: 5, files: 12, more: false),
          "Zustand: keine lokalen Mails getrennt von „Dateien da, Spotlight kennt sie nicht“")

    // Texte de/en: 0 emlx-Dateien klar benannt, Schritte passend zur Systemseite, keine Mail-Kategorie zum Einschalten
    for (lang, privacy, results) in [("de", "Datenschutz der Suchfunktion", "Suchergebnissen einschalten"),
                                     ("en", "Search Privacy", "turn on Mail in the search results")] {
        L10n.set(language: lang)
        let none = MailIndex.text(.notSetUp), missing = MailIndex.text(.notIndexed(files: 12, more: false))
        let off = MailIndex.text(.spotlightOff(volume: "/V"))
        check(none.contains("0") && none.contains(".emlx") && none.contains("1") && missing.contains("12") && !missing.contains(".emlx")
              && missing.contains(privacy) && off.contains(privacy) && none != missing,
              "Diagnose \(lang): keine lokalen Mails vs. nicht indexiert, Schritt „\(privacy)“")
        let texts = [none, missing, off, L10n.t("mail.diag.none"), L10n.t("item.mail.noIndex.hint")]
        check(texts.allSatisfy { !$0.contains(results) && !$0.contains("Index für Mail aus") && !$0.contains("index for Mail turned off") },
              "Diagnose \(lang): verlangt keine Mail-Kategorie in Spotlight")
    }
    L10n.set(language: "de")

    // Knopf-Tooltip bleibt, Hinweis passt zur Systemseite (de + en)
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    func src(_ f: String) -> String { (try? String(contentsOf: root.appendingPathComponent(f), encoding: .utf8)) ?? "" }
    let page = src("Sources/Gibby/Settings/MailPage.swift"), strings = src("Sources/Gibby/Settings/SettingsStrings.swift")
    check(page.contains("hint: S(\"mail.spotlight.hint\")") && page.contains("URL(string: MailIndex.settingsURL)")
          && strings.contains("Für gibby zählt „Datenschutz der Suchfunktion …“") && strings.contains("What counts for gibby is “Search Privacy…”")
          && !strings.contains("Mail bei den Suchergebnissen einschalten") && !strings.contains("turn on Mail in the search results"),
          "Spotlight-Knopf: Tooltip und Hinweis zur Systemseite (de + en)")
}
