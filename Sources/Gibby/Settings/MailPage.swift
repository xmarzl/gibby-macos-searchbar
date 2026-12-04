import AppKit
import GibbyCore
import os

@MainActor private func badge(_ symbol: String, _ color: NSColor) -> NSImage { SettingsStyle.badge(symbol, color, size: 22) }

/// Mails: An/Aus (Standard aus), Keyword, Zugriff (Festplattenvollzugriff oder Einrichtungsassistent),
/// Diagnose (Mail-Dateien gegen Spotlight-Index, nur Zahlen), Reparatur (mdimport, Systemeinstellungen), Beispiele.
final class MailPage: FormPage {
    override var signature: String { ConfigStore.shared.config.mail.keyword }
    /// Letzte Diagnose; nil = noch nicht geprüft.
    private var diag: (health: MailIndexHealth, folder: String?)?
    private var checking = false
    /// Abbruch-Merker von „Mail neu indexieren“; nil = läuft nicht.
    private var reindexing: OSAllocatedUnfairLock<Bool>?
    /// Ergebnis des letzten Neu-Indexierens (Fehler, Zeitlimit, Abbruch), vor der Diagnose angezeigt.
    private var note: String?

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
        row(S("mail.reindex"), reindexButton(), icon: badge("arrow.clockwise", .systemGray),
            hint: S("mail.reindex.hint"), terms: "mdimport Reindex Neu indexieren Reparatur Repair")
        let settings = binder.button(S("mail.spotlight.button"), symbol: "arrow.up.right") {
            if let url = URL(string: MailIndex.settingsURL) { NSWorkspace.shared.open(url) }
        }
        row(S("mail.spotlight"), settings, icon: badge("gearshape.fill", .systemGray),
            hint: S("mail.spotlight.hint"), terms: "Spotlight Privatsphäre Privacy Datenschutz der Suchfunktion Search Privacy Suchergebnisse Search Results")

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

    /// Zustand des Mail-Index mit nächstem Schritt. Prüft einmal je Seite im Hintergrund, nur bei eingeschalteter Funktion.
    private func diagnosis() -> NSView {
        let label = SettingsStyle.label("", color: GStyle.secondary)
        label.lineBreakMode = .byWordWrapping
        label.maximumNumberOfLines = 0
        label.preferredMaxLayoutWidth = 420
        binder.bind { [weak self, weak label] in
            guard let self, let label else { return }
            guard ConfigStore.shared.config.mail.enabled else { label.stringValue = S("mail.off"); return }
            if self.reindexing != nil { label.stringValue = L10n.t("mail.reindex.running"); return }
            if let diag = self.diag {
                label.stringValue = [self.note, MailIndex.text(diag.health)].compactMap { $0 }.joined(separator: " – ")
                return
            }
            label.stringValue = L10n.t("mail.diag.counting")
            self.check()
        }
        return label
    }

    private func check() {
        guard !checking else { return }
        checking = true
        DispatchQueue.global(qos: .utility).async {
            let result = MailIndex.diagnose(authorized: Permission.fullDisk.isGranted)
            DispatchQueue.main.async {
                MainActor.assumeIsolated { [weak self] in
                    guard let self else { return }
                    self.checking = false
                    self.diag = result
                    self.binder.refresh()
                }
            }
        }
    }

    /// Startet `mdimport` für den Mail-Ordner; während es läuft, bricht derselbe Knopf ab.
    private func reindexButton() -> NSView {
        let button = binder.button(S("mail.reindex.button"), symbol: "arrow.clockwise") { [weak self] in self?.toggleReindex() }
        binder.bind { [weak self, weak button] in
            guard let self, let button else { return }
            let running = self.reindexing != nil
            button.title = running ? S("mail.reindex.cancel") : S("mail.reindex.button")
            button.setAccessibilityLabel(button.title)
            button.isEnabled = running || (ConfigStore.shared.config.mail.enabled && self.diag?.folder != nil && !self.checking)
        }
        return button
    }

    private func toggleReindex() {
        if let stop = reindexing { stop.withLock { $0 = true }; return }
        guard let folder = diag?.folder else { return }
        let stop = OSAllocatedUnfairLock(initialState: false)
        reindexing = stop
        note = nil
        binder.refresh()
        DispatchQueue.global(qos: .utility).async {
            let result = MailIndex.reindex(folder: folder, isCancelled: { stop.withLock { $0 } })
            DispatchQueue.main.async {
                MainActor.assumeIsolated { [weak self] in
                    guard let self else { return }
                    self.reindexing = nil
                    self.note = MailIndex.text(result)
                    self.diag = nil   // Diagnose erneut
                    self.binder.refresh()
                }
            }
        }
    }
}
