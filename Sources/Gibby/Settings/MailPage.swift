import AppKit
import GibbyCore

@MainActor private func badge(_ symbol: String, _ color: NSColor) -> NSImage { SettingsStyle.badge(symbol, color, size: 22) }

/// Mails: An/Aus (Standard aus), Keyword, maximale Suchdauer und Treffer, Zugriff (Festplattenvollzugriff oder Einrichtungsassistent),
/// Anzahl der Mail-Dateien (nur Dateinamen gezählt, im Hintergrund, begrenzt), Beispiele.
final class MailPage: FormPage {
    override var signature: String { ConfigStore.shared.config.mail.keyword }
    /// Letzte Zählung; nil = noch nicht gezählt.
    private var folder: MailFolder?
    private var counting = false

    override func build() {
        let kw = ConfigStore.shared.config.mail.keyword
        header(SettingsPane.mail, S("mail.subtitle"))
        section(L10n.t("page.mail"))
        row(S("mail.enabled"), binder.toggle(\.mail.enabled), icon: badge("envelope.fill", .systemBlue),
            hint: S("mail.enabled.hint"), terms: "Mail Mails E-Mail Email Apple Mail")
        row(S("mail.keyword"), binder.text(width: 110, mono: true, \.mail.keyword),
            icon: badge("character.cursor.ibeam", .systemGray), hint: S("mail.keyword.hint"), terms: "Keyword " + kw)
        // 0 = Standard (MailConfig.seconds); sonst 1–60 s bzw. 5–200 Treffer
        row(S("mail.seconds"), binder.number(0...MailConfig.secondsRange.upperBound, { $0.mail.searchSeconds },
                                             { $0.mail.searchSeconds = MailConfig.seconds($1) }),
            icon: badge("timer", .systemGray), hint: S("mail.seconds.hint"),
            terms: "Suchdauer Zeitlimit Sekunden Search time Time limit Seconds")
        row(S("mail.results"), binder.number(MailConfig.resultsRange, { $0.mail.maxResults }, { $0.mail.maxResults = $1 }),
            icon: badge("number", .systemGray), hint: S("mail.results.hint"), terms: "Treffer Anzahl Limit Results Count")
        row(S("mail.access"), access(), icon: badge("lock.shield.fill", .systemGray),
            terms: "Zugriff Access Festplattenvollzugriff Full Disk Access", tooltip: false)
        row(S("mail.files"), files(), icon: badge("tray.full.fill", .systemGray),
            hint: S("mail.files.hint"), terms: "Mail-Dateien Mail Files emlx Anzahl Count")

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

    /// Anzahl der `.emlx`-Dateien, „Mail-Ordner nicht gefunden“ oder „Kein Zugriff“. Zählt einmal je Seite im Hintergrund,
    /// nur bei eingeschalteter Funktion und mit Festplattenvollzugriff; liest nie Inhalte.
    private func files() -> NSView {
        let label = SettingsStyle.label("", color: GStyle.secondary)
        binder.bind { [weak self, weak label] in
            guard let self, let label else { return }
            guard ConfigStore.shared.config.mail.enabled else { label.stringValue = S("mail.off"); return }
            guard Permission.fullDisk.isGranted else { label.stringValue = S("mail.files.denied"); return }
            guard let f = self.folder else {
                label.stringValue = S("mail.files.counting")
                self.count()
                return
            }
            let n = f.count.formatted(.number.locale(Locale(identifier: L10n.language)))
            label.stringValue = f.denied ? S("mail.files.denied") : f.path == nil ? S("mail.files.none")
                : S(f.more ? "mail.files.more" : "mail.files.count", ["count": n])
        }
        return label
    }

    private func count() {
        guard !counting else { return }
        counting = true
        DispatchQueue.global(qos: .utility).async {
            let result = MailIndex.scan(home: NSHomeDirectory())
            DispatchQueue.main.async {
                MainActor.assumeIsolated { [weak self] in
                    guard let self else { return }
                    self.counting = false
                    self.folder = result
                    self.binder.refresh()
                }
            }
        }
    }
}
