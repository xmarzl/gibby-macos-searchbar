import Foundation

/// Seite der Einstellungen. `gibby <seite>` öffnet sie, `FeatureInfo.settingsPage` verweist darauf.
public struct SettingsPage: Sendable, Hashable {
    public let id: String
    /// Titel in der aktuellen Sprache (Key `page.<id>`).
    public var title: String { L10n.t("page." + id) }

    public static let all: [SettingsPage] = [
        "overview", "general", "features", "standard", "files", "websearch", "bookmarks", "calculator", "system", "clipboard",
        "snippets", "terminal", "workflows", "actions", "contacts", "mail", "dictionary", "translation", "music", "passwords",
        "exclusions", "appearance", "advanced", "info",
    ].map { SettingsPage(id: $0) }
}

/// Kachel der Übersicht. `enabled` schaltet `GibbyConfig.setEnabled(feature:_:)`, nur wenn `canDisable`.
public struct FeatureInfo: Sendable, Hashable {
    public let id: String
    public let title: String
    public let summary: String
    public let keywords: [String]
    public let examples: [String]
    public let settingsPage: String
    public let enabled: Bool
    public let canDisable: Bool

    /// Kacheln bis Stufe 6: `features` plus Zwischenablage und Snippets. Die Übersicht nutzt `overview`.
    public static func all(_ config: GibbyConfig) -> [FeatureInfo] {
        let c = config.clipboard, s = config.snippets
        return features(config) + [
            info("clipboard", [c.keyword], [c.keyword, c.keyword + " rechnung"], "clipboard", config),
            info("snippets", [s.keyword] + s.items.map(\.keyword).filter { !$0.isEmpty }, [s.keyword + " gruß"], "snippets", config),
        ]
    }

    /// Alle Kacheln der Übersicht: `all` plus Workflows und Universal Actions (Stufe 8), große Schrift, Passwörter, Mails,
    /// Wörterbuch, DeepL, Suchverlauf, Kontakte und Musik (Stufe 9 und 13).
    /// `workflows`: alle Workflows, als Keywords zählen nur aktivierte.
    public static func overview(_ config: GibbyConfig, workflows: [Workflow]) -> [FeatureInfo] {
        let wf = workflows.filter { $0.enabled && !$0.keyword.isEmpty }.map(\.keyword)
        return all(config) + [
            info("workflows", wf, Array(wf.prefix(1)), "workflows", config),
            info("actions", ["⌘→"], ["⌘→"], "actions", config),
            info("largetype", ["⌘L"], ["⌘L"], "actions", config),
            info("passwords", [config.passwords.keyword], [config.passwords.keyword, config.passwords.keyword + " mail"], "passwords", config),
            info("mail", [config.mail.keyword], [config.mail.keyword + " rechnung"], "mail", config),
            info("dictionary", [config.dictionary.keyword], [config.dictionary.keyword + " haus"], "dictionary", config),
            info("deepl", [config.deepl.keyword], [config.deepl.keyword + " guten Tag"], "translation", config),
            info("history", ["↑"], ["↑"], "advanced", config),
            info("contacts", [config.contacts.keyword], ["anna", config.contacts.keyword + " anna@"], "contacts", config),
            info("music", [config.music.keyword], [config.music.keyword, config.music.keyword + " jazz"], "music", config),
        ]
    }

    /// Titel und Kurzsatz aus L10n (`feature.<id>.title`, `feature.<id>.summary`).
    static func info(_ id: String, _ keywords: [String], _ examples: [String], _ page: String, _ config: GibbyConfig) -> FeatureInfo {
        FeatureInfo(id: id, title: L10n.t("feature.\(id).title"), summary: L10n.t("feature.\(id).summary"),
                    keywords: keywords, examples: examples, settingsPage: page, enabled: config.isEnabled(feature: id),
                    canDisable: !GibbyConfig.alwaysOnFeatures.contains(id))
    }

    /// Kacheln bis Stufe 5 (ohne Zwischenablage und Snippets, siehe `all`).
    public static func features(_ config: GibbyConfig) -> [FeatureInfo] {
        let f = config.fileSearch
        let active = config.webSearches.filter(\.enabled)
        let web = active.filter { !$0.isBookmark }.map(\.keyword)
        let bookmarks = active.filter(\.isBookmark).map(\.keyword)
        let sys = SystemCommand.allCases.compactMap { config.system[$0] }.filter(\.enabled).map(\.keyword)
        let open = [f.open.keyword] + (f.quickSpace ? ["'"] : [])
        func info(_ id: String, _ keywords: [String], _ examples: [String], _ page: String) -> FeatureInfo {
            Self.info(id, keywords, examples, page, config)
        }
        return [
            info("apps", [], ["saf", "gc"], "exclusions"),
            info("calculator", [config.calculator.advancedKeyword], ["15*3", config.calculator.advancedKeyword + "sqrt(16)"], "calculator"),
            info("open", open, [f.open.keyword + " bericht"], "files"),
            info("find", [f.find.keyword], [f.find.keyword + " bericht"], "files"),
            info("in", [f.content.keyword], [f.content.keyword + " rechnung"], "files"),
            info("tags", [f.tags.keyword], [f.tags.keyword + " rot"], "files"),
            info("websearch", web, ["wiki berlin"], "websearch"),
            info("bookmarks", bookmarks, Array(bookmarks.prefix(1)), "bookmarks"),
            info("url", [], ["example.org"], "websearch"),
            info("system", sys, ["lock", "kill safari"], "system"),
            info("terminal", [config.sshKeyword], [config.sshKeyword + " server"], "terminal"),
            info("settings", ["gibby", "?"], ["gibby", "gibby websuche"], "overview"),
        ]
    }
}
