import AppKit
import GibbyCore

@MainActor private func badge(_ symbol: String, _ color: NSColor) -> NSImage { SettingsStyle.badge(symbol, color, size: 22) }

/// Passwörter: An/Aus (Standard aus), Keyword, Zeit bis zum Leeren der Zwischenablage; je Anbieter An/Aus,
/// gefundene CLI, eigener Pfad, Status, „Jetzt sperren“ (nur dieser Anbieter); Bitwarden zusätzlich Sperre nach Leerlauf. Beispiele.
final class PasswordsPage: FormPage {
    override var signature: String { ConfigStore.shared.config.passwords.keyword }

    override func build() {
        let kw = ConfigStore.shared.config.passwords.keyword
        header(SettingsPane.passwords, S("pass.subtitle"))
        section(L10n.t("page.passwords"))
        row(S("pass.enabled"), binder.toggle(\.passwords.enabled), icon: badge("key.fill", .systemYellow),
            hint: S("pass.enabled.hint"), terms: "1Password Bitwarden Vaultwarden op bw Passwort Password")
        row(S("pass.keyword"), binder.text(width: 110, mono: true, \.passwords.keyword),
            icon: badge("character.cursor.ibeam", .systemGray), hint: S("pass.keyword.hint"), terms: "Keyword " + kw)
        row(S("pass.clear"), binder.number(5...600, { $0.passwords.clearSeconds }, { $0.passwords.clearSeconds = $1 }),
            icon: badge("doc.on.clipboard", .systemBrown), hint: S("pass.clear.hint"), terms: "Zwischenablage Clipboard Sekunden Seconds")
        for p in PasswordProviderID.allCases { provider(p) }

        examples([
            (kw, S("pass.ex.list")),
            (kw + " " + S("pass.ex.search.q"), S("pass.ex.search")),
            ("↩", S("pass.ex.enter")),
            ("⌘↩", S("pass.ex.cmdEnter")),
            ("⌘→", S("pass.ex.actions")),
        ])

        NotificationCenter.default.removeObserver(self, name: SearchEngine.passwordsDidChange, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(passwordsChanged), name: SearchEngine.passwordsDidChange,
                                               object: nil)
    }

    /// Kommt auch aus Hintergrund-Threads (Ladeläufe).
    @objc nonisolated private func passwordsChanged() {
        DispatchQueue.main.async { MainActor.assumeIsolated { self.binder.refresh() } }
    }

    private func provider(_ p: PasswordProviderID) {
        section(p.title)
        let icon = SettingsStyle.appIcon(p.bundleID).map { img -> NSImage in img.size = NSSize(width: 22, height: 22); return img }
            ?? badge("key.fill", .systemGray)
        row(S("pass.provider.enabled", ["name": p.title]),
            binder.toggle({ $0.passwords[p].enabled }, { $0.passwords[p].enabled = $1 }), icon: icon,
            hint: S("pass.provider.enabled.hint", ["name": p.title]), terms: p.command)
        row(S("pass.path"), path(p), icon: badge("terminal.fill", .systemGray), terms: p.command + " CLI", tooltip: false)
        row(S("pass.customPath"), binder.text(width: 260, mono: true, { $0.passwords[p].path }, { $0.passwords[p].path = $1 }),
            icon: badge("folder.fill", .systemGray), hint: S("pass.customPath.hint"), terms: "Pfad Path " + p.command)
        row(S("pass.status"), status(p), icon: badge("checkmark.shield.fill", .systemGray), hint: S("pass.status.hint"),
            terms: "Status")
        if p == .bitwarden {
            row(S("pass.lockMinutes"), binder.number(1...240, { $0.passwords.lockMinutes }, { $0.passwords.lockMinutes = $1 }),
                icon: badge("timer", .systemGray), hint: S("pass.lockMinutes.hint"), terms: "Sperre Lock Minuten Minutes")
        }
        row(S("pass.lockNow"), binder.button(S("pass.lockNow.button"), symbol: "lock.fill") {
            SettingsWindowController.engine?.lockPasswords(provider: p)
        }, icon: badge("lock.fill", .systemRed), hint: S("pass.lockNow.hint"), terms: "Sperren Lock " + p.title)
    }

    /// Gefundene CLI (eigener Pfad oder Standardort), sonst „Nicht installiert“ bzw. „Nicht gefunden“.
    private func path(_ p: PasswordProviderID) -> NSView {
        let label = SettingsStyle.label("", color: GStyle.secondary)
        label.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        binder.bind { [weak label] in
            let custom = ConfigStore.shared.config.passwords[p].path
            let found = CommandRunner.locate(custom: custom, candidates: CommandRunner.candidates(p))
            label?.stringValue = found ?? (custom.trimmingCharacters(in: .whitespaces).isEmpty ? S("pass.notInstalled") : S("pass.notFound"))
        }
        return label
    }

    /// Letzter bekannter Zustand; „Prüfen“ fragt die CLI (1Password kann dabei nach Touch ID fragen).
    private func status(_ p: PasswordProviderID) -> NSView {
        let label = SettingsStyle.label("", color: GStyle.secondary)
        let check = binder.button(S("pass.check")) { SettingsWindowController.engine?.checkPasswords(p) }
        binder.bind { [weak label, weak check] in
            let c = ConfigStore.shared.config.passwords
            let s = SettingsWindowController.engine?.passwordStatus(p)
            let text: String = switch (s?.loading, s?.status) {
            case (true?, _): S("pass.status.checking")
            case (_, .unlocked?): s?.count.map { S("pass.status.count", ["n": String($0)]) } ?? S("pass.status.ready")
            case (_, .locked?): S("pass.status.locked")
            case (_, .notInstalled?): S("pass.notInstalled")
            case (_, .error(let t)?): t
            default: S("pass.status.unknown")
            }
            label?.stringValue = [text, s?.notice ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
            check?.isHidden = !(c.enabled && c[p].enabled) || s?.loading == true
        }
        let line = NSStackView(views: [label, check])
        line.spacing = 12
        return line
    }
}
