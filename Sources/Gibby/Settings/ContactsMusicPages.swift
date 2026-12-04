import AppKit
import Contacts
import GibbyCore

@MainActor private func badge(_ symbol: String, _ color: NSColor) -> NSImage { SettingsStyle.badge(symbol, color, size: 22) }

// MARK: Kontakte

/// Kontakte: An/Aus (Standard aus), Keyword, Zugriff (Anzahl oder Einrichtungsassistent), Beispiele.
final class ContactsPage: FormPage {
    override var signature: String { ConfigStore.shared.config.contacts.keyword }

    override func build() {
        let kw = ConfigStore.shared.config.contacts.keyword
        header(SettingsPane.contacts, S("contacts.subtitle"))
        section(L10n.t("page.contacts"))
        row(S("contacts.enabled"), binder.toggle(\.contacts.enabled), icon: badge("person.crop.circle.fill", .systemBrown),
            hint: S("contacts.enabled.hint"), terms: "Contacts Adressbuch Address Book")
        row(S("contacts.keyword"), binder.text(width: 110, mono: true, \.contacts.keyword),
            icon: badge("character.cursor.ibeam", .systemGray), hint: S("contacts.keyword.hint"), terms: "Keyword " + kw)
        row(S("contacts.access"), access(), icon: badge("lock.shield.fill", .systemGray),
            terms: "Zugriff Access Berechtigung Permission", tooltip: false)

        examples([
            ("anna", S("contacts.ex.name")),
            (kw + " anna@", S("contacts.ex.mail")),
            ("↩", S("contacts.ex.enter")),
            ("⌘→", S("contacts.ex.actions")),
        ])

        NotificationCenter.default.removeObserver(self, name: ContactIndex.didChange, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(contactsChanged), name: ContactIndex.didChange, object: nil)
    }

    @objc private func contactsChanged() { binder.refresh() }

    /// Anzahl geladener Kontakte; ohne Recht „Kein Zugriff“ und der Weg in den Einrichtungsassistenten.
    private func access() -> NSView {
        let label = SettingsStyle.label("", color: GStyle.secondary)
        let open = binder.button(S("general.setup.open")) {
            NotificationCenter.default.post(name: SetupAssistant.openRequest, object: nil)
        }
        binder.bind { [weak label, weak open] in
            let granted = CNContactStore.authorizationStatus(for: .contacts) == .authorized
            let on = ConfigStore.shared.config.contacts.enabled
            let n = SettingsWindowController.engine?.contacts.count ?? 0
            label?.stringValue = !on ? S("contacts.off") : granted ? S("contacts.count", ["n": String(n)]) : S("contacts.denied")
            open?.isHidden = !on || granted
        }
        let line = NSStackView(views: [label, open])
        line.spacing = 12
        return line
    }
}

// MARK: Musik

/// Musik: An/Aus (Standard an), Keyword, Beispiele.
final class MusicPage: FormPage {
    override var signature: String { ConfigStore.shared.config.music.keyword }

    override func build() {
        let kw = ConfigStore.shared.config.music.keyword
        header(SettingsPane.music, S("music.subtitle"))
        section(L10n.t("page.music"))
        row(S("music.enabled"), binder.toggle(\.music.enabled), icon: badge("music.note", .systemPink),
            hint: S("music.enabled.hint"), terms: "Music Musik Apple Music AppleScript")
        row(S("music.keyword"), binder.text(width: 110, mono: true, \.music.keyword),
            icon: badge("character.cursor.ibeam", .systemGray), hint: S("music.keyword.hint"), terms: "Keyword " + kw)

        examples([
            (kw, S("music.ex.now")),
            (kw + " " + S("music.ex.pause.q"), MusicCommand.playPause.title),
            (kw + " " + S("music.ex.next.q"), MusicCommand.next.title),
            (kw + " " + S("music.ex.search.q"), S("music.ex.search")),
        ])
    }
}
