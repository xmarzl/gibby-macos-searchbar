import AppKit
import GibbyCore

@MainActor private func badge(_ symbol: String, _ color: NSColor) -> NSImage { SettingsStyle.badge(symbol, color, size: 22) }

/// Mails: An/Aus (Standard aus), Keyword, Zugriff (Festplattenvollzugriff oder Einrichtungsassistent), Beispiele.
final class MailPage: FormPage {
    override var signature: String { ConfigStore.shared.config.mail.keyword }

    override func build() {
        let kw = ConfigStore.shared.config.mail.keyword
        header(SettingsPane.mail, S("mail.subtitle"))
        section(L10n.t("page.mail"))
        row(S("mail.enabled"), binder.toggle(\.mail.enabled), icon: badge("envelope.fill", .systemBlue),
            hint: S("mail.enabled.hint"), terms: "Mail Mails E-Mail Email Apple Mail Spotlight")
        row(S("mail.keyword"), binder.text(width: 110, mono: true, \.mail.keyword),
            icon: badge("character.cursor.ibeam", .systemGray), terms: "Keyword " + kw)
        row(S("mail.access"), access(), icon: badge("lock.shield.fill", .systemGray),
            terms: "Zugriff Access Festplattenvollzugriff Full Disk Access", tooltip: false)

        examples([
            (kw + " " + S("mail.ex.search.q"), S("mail.ex.search")),
            ("↩", S("mail.ex.enter")),
            ("⌘↩", S("mail.ex.reveal")),
            ("⌘→", S("mail.ex.actions")),
        ])
    }

    /// Festplattenvollzugriff erteilt oder nicht; ohne Recht der Weg in den Einrichtungsassistenten.
    private func access() -> NSView {
        let label = SettingsStyle.label("", color: GStyle.secondary)
        let open = binder.button(S("general.setup.open")) {
            NotificationCenter.default.post(name: SetupAssistant.openRequest, object: nil)
        }
        binder.bind { [weak label, weak open] in
            let on = ConfigStore.shared.config.mail.enabled
            let granted = on && Permission.fullDisk.isGranted
            label?.stringValue = !on ? S("mail.off") : granted ? S("mail.granted") : S("mail.denied")
            open?.isHidden = !on || granted
        }
        let line = NSStackView(views: [label, open])
        line.spacing = 12
        return line
    }
}
