import AppKit
import GibbyCore

@MainActor private func badge(_ symbol: String, _ color: NSColor) -> NSImage { SettingsStyle.badge(symbol, color, size: 22) }

/// Mails: An/Aus (Standard aus), Keyword, Zugriff (Festplattenvollzugriff oder Einrichtungsassistent),
/// Diagnose (Mails im Spotlight-Index, nur gezählt), Beispiele.
final class MailPage: FormPage {
    override var signature: String { ConfigStore.shared.config.mail.keyword }
    /// Letzte Zählung; nil = noch nicht gezählt.
    private var indexState: MailIndexState?
    private var counting = false

    override func build() {
        let kw = ConfigStore.shared.config.mail.keyword
        header(SettingsPane.mail, S("mail.subtitle"))
        section(L10n.t("page.mail"))
        row(S("mail.enabled"), binder.toggle(\.mail.enabled), icon: badge("envelope.fill", .systemBlue),
            hint: S("mail.enabled.hint"), terms: "Mail Mails E-Mail Email Apple Mail Spotlight")
        row(S("mail.keyword"), binder.text(width: 110, mono: true, \.mail.keyword),
            icon: badge("character.cursor.ibeam", .systemGray), hint: S("mail.keyword.hint"), terms: "Keyword " + kw)
        row(S("mail.access"), access(), icon: badge("lock.shield.fill", .systemGray),
            terms: "Zugriff Access Festplattenvollzugriff Full Disk Access", tooltip: false)
        row(S("mail.diag"), diagnosis(), icon: badge("magnifyingglass", .systemGray),
            hint: S("mail.diag.hint"), terms: "Spotlight Index Diagnose Diagnosis")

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

    /// Anzahl indexierter Mails oder Grund für 0. Zählt einmal je Seite im Hintergrund, nur bei eingeschalteter Funktion.
    private func diagnosis() -> NSView {
        let label = SettingsStyle.label("", color: GStyle.secondary)
        binder.bind { [weak self, weak label] in
            guard let self, let label else { return }
            guard ConfigStore.shared.config.mail.enabled else { label.stringValue = S("mail.off"); return }
            if let state = self.indexState { label.stringValue = MailSearch.diagnosis(state); return }
            label.stringValue = L10n.t("mail.diag.counting")
            self.count()
        }
        return label
    }

    private func count() {
        guard !counting else { return }
        counting = true
        DispatchQueue.global(qos: .utility).async {
            let state = MailSearch.indexState(authorized: Permission.fullDisk.isGranted)
            DispatchQueue.main.async {
                MainActor.assumeIsolated { [weak self] in
                    guard let self else { return }
                    self.counting = false
                    self.indexState = state
                    self.binder.refresh()
                }
            }
        }
    }
}
