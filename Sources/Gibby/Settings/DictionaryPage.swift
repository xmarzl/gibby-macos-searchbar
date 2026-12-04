import AppKit
import GibbyCore

/// Wörterbuch: An/Aus (Standard an), Keyword, Beispiele.
final class DictionaryPage: FormPage {
    override var signature: String { ConfigStore.shared.config.dictionary.keyword }

    override func build() {
        let kw = ConfigStore.shared.config.dictionary.keyword
        header(SettingsPane.dictionary, S("dict.subtitle"))
        section(L10n.t("page.dictionary"))
        row(S("dict.enabled"), binder.toggle(\.dictionary.enabled),
            icon: SettingsStyle.badge("character.book.closed.fill", .systemOrange, size: 22),
            hint: S("dict.enabled.hint"), terms: "Dictionary Wörterbuch define Definition")
        row(S("dict.keyword"), binder.text(width: 110, mono: true, \.dictionary.keyword),
            icon: SettingsStyle.badge("character.cursor.ibeam", .systemGray, size: 22), hint: S("dict.keyword.hint"),
            terms: "Keyword " + kw)

        examples([
            (kw + " " + S("dict.ex.q"), S("dict.ex.define")),
            ("↩", S("dict.ex.enter")),
            ("⌘C", S("dict.ex.copy")),
            ("⌘L", S("dict.ex.large")),
        ])
    }
}
