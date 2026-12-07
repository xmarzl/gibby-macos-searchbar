import AppKit
import GibbyCore

/// Übersicht: kompakte Liste aller Funktionen wie in den macOS-Systemeinstellungen: Schalter, Icon, Titel,
/// Keyword-Chips, Pfeil-Button. Klick auf die Zeile oder den Pfeil öffnet die Seite, Hover zeigt den Kurzsatz.
final class OverviewPage: FormPage {
    /// Öffnet die Einstellungsseite einer Funktion.
    var openPage: (String) -> Void = { _ in }

    override var signature: String {
        let c = ConfigStore.shared.config
        return c.hotkey + "\u{2}" + FeatureInfo.overview(c, workflows: Self.workflows)
            .map { ([$0.id, $0.title, $0.summary] + $0.keywords).joined(separator: "\u{1}") }
            .joined(separator: "\u{2}")
    }

    override func build() {
        section(S("overview.features"))
        for f in FeatureInfo.overview(ConfigStore.shared.config, workflows: Self.workflows) {
            let terms = ([f.title, f.summary] + f.keywords + f.examples).joined(separator: " ")
            add(row(f)) { settingsMatches(terms, $0) }
        }
    }

    private static var workflows: [Workflow] { SettingsWindowController.engine?.workflows.items ?? [] }

    private func row(_ f: FeatureInfo) -> FormRow {
        let style = Self.style(f.id)
        let icon = SettingsStyle.imageView(SettingsStyle.badge(style.symbol, style.color, size: 26), size: 26)
        let title = SettingsStyle.label(f.title, size: 13)
        title.setContentHuggingPriority(.required, for: .horizontal)
        title.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        let chips = ChipsView(f.keywords, hints: f.keywords.map { Self.chipHint(f, $0) })
        chips.setContentHuggingPriority(.init(1), for: .horizontal)
        // Schalter links wie auf allen Seiten; ohne Schalter gleich breiter Platzhalter für bündige Icons.
        let lead: NSView
        if f.canDisable {
            let id = f.id
            let toggle = binder.toggle({ $0.isEnabled(feature: id) }, { $0.setEnabled(feature: id, $1) })
            toggle.setAccessibilityLabel(f.title)
            lead = toggle
        } else {
            lead = NSView()
            lead.translatesAutoresizingMaskIntoConstraints = false
            lead.widthAnchor.constraint(equalToConstant: GSwitch().intrinsicContentSize.width).isActive = true
        }
        // Pfeil als Button: per Tab erreichbar, VoiceOver „{Titel}, Taste“; die Zeile bleibt kein Button-Blatt,
        // damit der Schalter einzeln bedienbar bleibt.
        let page = f.settingsPage
        let chevron = GButton("", symbol: "chevron.right", style: .plain) { [weak self] in self?.openPage(page) }
        chevron.setAccessibilityLabel(f.title)
        chevron.setAccessibilityHelp(f.summary)

        let stack = NSStackView(views: [lead, icon, title, chips, chevron])
        stack.spacing = 10
        stack.alignment = .centerY
        stack.setCustomSpacing(14, after: title)
        stack.edgeInsets = NSEdgeInsets(top: 0, left: SettingsStyle.inset - GControl.pad, bottom: 0, right: SettingsStyle.inset)
        stack.heightAnchor.constraint(equalToConstant: 46).isActive = true

        let row = FormRow(block: stack, hint: f.summary)
        row.onClick = { [weak self] in self?.openPage(page) }
        row.highlightsOnHover = true
        return row
    }

    /// Tooltip eines Keyword-Chips: was genau dieses Keyword tut (Hinweis der Einstellung, bei Listen der Eintrag).
    static func chipHint(_ f: FeatureInfo, _ keyword: String) -> String {
        let c = ConfigStore.shared.config
        switch f.id {
        case "calculator": return S("calc.advanced.hint")
        case "open": return keyword == "'" ? S("files.space.hint") : S("files.open.hint")
        case "find": return S("files.find.hint")
        case "in": return S("files.content.hint")
        case "tags": return S("files.tags.hint")
        case "websearch", "bookmarks":
            return c.webSearches.first { $0.enabled && $0.keyword == keyword && $0.isBookmark == (f.id == "bookmarks") }?
                .title ?? f.title
        case "system":
            return SystemCommand.allCases.first { c.system[$0]?.keyword == keyword }
                .map { L10n.t("system." + $0.rawValue) } ?? f.title
        case "snippets":
            return c.snippets.items.first { $0.keyword == keyword }?.name ?? S("snip.keyword.hint")
        case "workflows":
            return workflows.first { $0.enabled && $0.keyword == keyword }?.name ?? f.title
        case "clipboard": return S("clip.keyword.hint")
        case "terminal": return S("ssh.keyword.hint")
        case "passwords": return S("pass.keyword.hint")
        case "mail": return S("mail.keyword.hint")
        case "dictionary": return S("dict.keyword.hint")
        case "deepl": return S("deepl.keyword.hint")
        case "contacts": return S("contacts.keyword.hint")
        case "music": return S("music.keyword.hint")
        case "actions": return S("ua.ex.open")
        case "largetype": return S("ua.ex.large")
        case "history": return S("learn.history.hint")
        default: return f.title
        }
    }

    static func style(_ id: String) -> (symbol: String, color: NSColor) {
        switch id {
        case "apps": ("square.grid.3x3.fill", .systemBlue)
        case "calculator": ("plus.forwardslash.minus", .systemOrange)
        case "open": ("doc.fill", .systemTeal)
        case "find": ("folder.fill", .systemCyan)
        case "in": ("doc.text.magnifyingglass", .systemPurple)
        case "tags": ("tag.fill", .systemRed)
        case "websearch": ("globe", .systemGreen)
        case "bookmarks": ("bookmark.fill", .systemYellow)
        case "url": ("link", .systemIndigo)
        case "system": ("power", .systemGray)
        case "terminal": ("terminal.fill", NSColor(white: 0.25, alpha: 1))
        case "clipboard": ("doc.on.clipboard.fill", .systemBrown)
        case "snippets": ("text.quote", .systemMint)
        case "workflows": (SettingsPane.workflows.symbol, SettingsPane.workflows.color)
        case "actions": ("filemenu.and.cursorarrow", .systemPink)
        case "largetype": ("textformat.size", .systemTeal)
        case "dictionary": ("character.book.closed.fill", .systemOrange)
        case "deepl": (SettingsPane.translation.symbol, SettingsPane.translation.color)
        case "history": ("clock.arrow.circlepath", .systemPink)
        case "contacts": (SettingsPane.contacts.symbol, SettingsPane.contacts.color)
        case "mail": (SettingsPane.mail.symbol, SettingsPane.mail.color)
        case "music": (SettingsPane.music.symbol, SettingsPane.music.color)
        case "passwords": (SettingsPane.passwords.symbol, SettingsPane.passwords.color)
        case "settings": ("gearshape.fill", .systemGray)
        default: ("circle.fill", .systemGray)
        }
    }
}
