import AppKit
import GibbyCore

@MainActor private func badge(_ symbol: String, _ color: NSColor) -> NSImage { SettingsStyle.badge(symbol, color, size: 22) }

/// Übersetzung: je Dienst ein Abschnitt mit Schalter, Keyword, Einstellungen und Beispielen. Wörterbuch (Standard an,
/// lokal), DeepL (Standard aus, der Text geht an DeepL). Ein weiterer Dienst ist ein weiterer Eintrag in `services`.
final class TranslationPage: FormPage {
    override var signature: String { [ConfigStore.shared.config.dictionary.keyword, ConfigStore.shared.config.deepl.keyword].joined(separator: " ") }
    /// Schlüssel konnte nicht gespeichert werden (ungültig oder Schlüsselbund lehnt ab); nur bis zur nächsten Eingabe.
    private var keyRejected = false

    /// Abschnitte in Reihenfolge der Seite.
    private var services: [() -> Void] { [dictionary, deepl] }

    override func build() {
        header(SettingsPane.translation, S("translate.subtitle") + " " + S("dict.subtitle"))
        services.forEach { $0() }
    }

    /// Wörterbuch (`define`): Funktion, Keyword, Texte und Suchbegriffe wie bisher.
    private func dictionary() {
        let kw = ConfigStore.shared.config.dictionary.keyword
        section(L10n.t("page.dictionary"))
        row(S("dict.enabled"), binder.toggle(\.dictionary.enabled), icon: badge("character.book.closed.fill", .systemOrange),
            hint: S("dict.enabled.hint"), terms: "Dictionary Wörterbuch define Definition")
        row(S("dict.keyword"), binder.text(width: 110, mono: true, \.dictionary.keyword),
            icon: badge("character.cursor.ibeam", .systemGray), hint: S("dict.keyword.hint"), terms: "Keyword " + kw)
        examples([
            (kw + " " + S("dict.ex.q"), S("dict.ex.define")),
            ("↩", S("dict.ex.enter")),
            ("⌘C", S("dict.ex.copy")),
            ("⌘L", S("dict.ex.large")),
        ])
    }

    /// DeepL: Schalter (Tooltip mit Datenschutzhinweis), Keyword, API-Schlüssel (nur Schlüsselbund), Zielsprache.
    private func deepl() {
        let kw = ConfigStore.shared.config.deepl.keyword
        section(DeepL.title)
        row(S("deepl.enabled"), binder.toggle(\.deepl.enabled), icon: badge("translate", .systemBlue),
            hint: S("deepl.enabled.hint"), terms: "DeepL Übersetzung übersetzen Translation translate Datenschutz Privacy")
        row(S("deepl.keyword"), binder.text(width: 110, mono: true, \.deepl.keyword),
            icon: badge("character.cursor.ibeam", .systemGray), hint: S("deepl.keyword.hint"), terms: "Keyword " + kw)
        row(S("deepl.key"), keyControl(), icon: badge("key.fill", .systemGray), hint: S("deepl.key.hint"),
            terms: "API Key Schlüssel Schlüsselbund Keychain")
        let lang = L10n.language
        let languages = DeepL.targets.map { (id: $0, title: DeepL.languageName($0, language: lang) + " (\($0))", image: NSImage?.none) }
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        row(S("deepl.target"), binder.popup(languages, width: 260, { $0.deepl.targetLanguage }, { $0.deepl.targetLanguage = $1 }),
            icon: badge("globe", .systemGray), hint: S("deepl.target.hint"), terms: "Zielsprache Sprache Target language Language")
        examples([
            (kw + " " + S("deepl.ex.q"), S("deepl.ex.translate")),
            (kw + " " + S("deepl.ex.prefix.q"), S("deepl.ex.prefix")),
            ("↩", S("deepl.ex.enter")),
            ("⌘→", S("deepl.ex.actions")),
        ])
    }

    /// Sicheres Feld und „Schlüssel entfernen“. Das Feld zeigt nie den gespeicherten Schlüssel, nur ob einer da ist.
    /// Am Ende der Eingabe: bereinigt in den Schlüsselbund, Feld leeren.
    private func keyControl() -> NSView {
        let store = KeychainSecretStore.deepl
        let field = GSecureField()
        field.widthAnchor.constraint(equalToConstant: 260).isActive = true
        let remove = binder.button(S("deepl.key.remove"), symbol: "trash") { [weak self] in
            store.remove()
            self?.keyRejected = false
            self?.binder.refresh()
        }
        let t = ClosureTarget { [weak self, weak field] in
            guard let self, let field, !field.stringValue.isEmpty else { return }
            let saved = DeepL.cleanKey(field.stringValue).map { store.write($0) } ?? false
            field.stringValue = ""
            self.keyRejected = !saved
            self.binder.refresh()
        }
        binder.retain(t)
        field.delegate = t
        binder.bind { [weak self, weak field, weak remove] in
            let stored = store.exists
            field?.placeholder = self?.keyRejected == true ? S("deepl.key.invalid") : S(stored ? "deepl.key.stored" : "deepl.key.placeholder")
            remove?.isHidden = !stored
        }
        let line = NSStackView(views: [field, remove])
        line.spacing = 8
        return line
    }
}
