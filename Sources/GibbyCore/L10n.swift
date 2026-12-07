import Foundation

/// Texte in Deutsch und Englisch. Eingebaute Tabellen hier, App und Einstellungen ergänzen per `register`.
/// Die Override-Datei `<directory>/<code>.json` (flach: Key -> Text) überschreibt einzelne Keys.
public enum L10n {
    public static let didChange = Notification.Name("GibbyLanguageDidChange")

    /// Text zum Key in der aktuellen Sprache. Fehlt er, Englisch, dann Deutsch, sonst der Key selbst.
    public static func t(_ key: String) -> String { store.text(key) }

    /// Wie `t(_:)`, Platzhalter `{name}` werden durch `args[name]` ersetzt.
    public static func t(_ key: String, _ args: [String: String]) -> String {
        args.reduce(t(key)) { $0.replacingOccurrences(of: "{" + $1.key + "}", with: $1.value) }
    }

    /// Setzt die Sprache ("system" | "de" | "en"), lädt die Override-Datei neu und postet `GibbyLanguageDidChange`.
    /// Danach wird `<directory>/<code>.json` beobachtet: Änderungen laden neu und posten ebenfalls.
    public static func set(language: String) {
        store.set(language: language)
        NotificationCenter.default.post(name: didChange, object: nil)
    }

    /// Aufgelöster Sprachcode ("de" oder "en").
    public static var language: String { store.snapshot.code }

    /// Auswahl für die Einstellungen.
    public static var available: [(code: String, name: String)] {
        [("system", t("language.system")), ("de", "Deutsch"), ("en", "English")]
    }

    /// Ordner der Override-Dateien, Standard `~/Library/Application Support/gibby/lang`. Änderbar für Tests.
    public static var directory: URL {
        get { store.snapshot.directory }
        set { store.update { $0.directory = newValue } }
    }

    /// Ergänzt Tabellen (code -> key -> text). Vorhandene Keys werden überschrieben.
    public static func register(_ table: [String: [String: String]]) {
        store.update { s in
            for (code, entries) in table { s.tables[code, default: [:]].merge(entries) { $1 } }
        }
    }

    /// Schreibt die volle Tabelle der Sprache als Override-Datei, falls sie fehlt, und gibt ihre URL zurück.
    public static func exportFile(code: String) throws -> URL {
        let s = store.snapshot
        let c = resolve(code)
        let url = s.directory.appendingPathComponent(c + ".json")
        guard !FileManager.default.fileExists(atPath: url.path) else { return url }
        var full = s.tables["en"] ?? [:]
        full.merge(s.tables[c] ?? [:]) { $1 }
        try FileManager.default.createDirectory(at: s.directory, withIntermediateDirectories: true)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try enc.encode(full).write(to: url, options: .atomic)
        return url
    }

    /// "system" -> "de" bei deutscher Systemsprache, sonst "en". Unbekannte Codes -> "en".
    static func resolve(_ language: String) -> String {
        switch language {
        case "de", "en": return language
        case "system":
            let first = Locale.preferredLanguages.first ?? "en"
            return first.hasPrefix("de") ? "de" : "en"
        default: return "en"
        }
    }

    // MARK: Zustand

    struct State: Sendable {
        var setting = "system"
        var code = L10n.resolve("system")
        var directory = EngineConfig.default.dataDirectory.appendingPathComponent("lang", isDirectory: true)
        var tables = L10n.builtin
        var overrides: [String: String] = [:]
    }

    final class Store: @unchecked Sendable {
        private let lock = NSLock()
        private var state = State()
        private var watcher: FileWatcher?

        init() { state.overrides = Self.load(state.directory, state.code) }

        var snapshot: State { lock.lock(); defer { lock.unlock() }; return state }

        func update(_ change: (inout State) -> Void) { lock.lock(); change(&state); lock.unlock() }

        func text(_ key: String) -> String {
            lock.lock(); defer { lock.unlock() }
            return state.overrides[key] ?? state.tables[state.code]?[key] ?? state.tables["en"]?[key]
                ?? state.tables["de"]?[key] ?? key
        }

        func set(language: String) {
            let code = L10n.resolve(language)
            let dir = snapshot.directory
            let overrides = Self.load(dir, code)
            let w = FileWatcher(file: dir.appendingPathComponent(code + ".json")) { [weak self] in
                self?.reload(dir: dir, code: code)
            }
            update { $0.setting = language; $0.code = code; $0.overrides = overrides }
            lock.lock(); watcher = w; lock.unlock()
        }

        /// Override-Datei geändert: neu laden, wenn Sprache und Ordner noch gelten, und `didChange` posten.
        private func reload(dir: URL, code: String) {
            let overrides = Self.load(dir, code)
            lock.lock()
            let current = state.code == code && state.directory == dir && state.overrides != overrides
            if current { state.overrides = overrides }
            lock.unlock()
            if current { DispatchQueue.main.async { NotificationCenter.default.post(name: L10n.didChange, object: nil) } }
        }

        /// Flaches JSON-Objekt Key -> Text. Fehlende oder kaputte Datei ergibt keine Overrides.
        static func load(_ dir: URL, _ code: String) -> [String: String] {
            guard let data = try? Data(contentsOf: dir.appendingPathComponent(code + ".json")),
                  let dict = try? JSONDecoder().decode([String: String].self, from: data) else { return [:] }
            return dict
        }
    }

    static let store = Store()

    // MARK: Eingebaute Texte des Kerns

    static let builtin: [String: [String: String]] = ["de": de, "en": en]

    /// Schlüssel der eingebauten Tabellen (Test: beide Sprachen vollständig).
    public static var builtinKeys: (de: Set<String>, en: Set<String>) { (Set(de.keys), Set(en.keys)) }

    static let de: [String: String] = [
        "language.system": "System",
        // config.json
        "config.reset": "config.json: ungültige Werte zurückgesetzt ({fields}). Sicherung: config.json.bak",
        "config.resetAll": "config.json ungültig, Standardwerte aktiv. Sicherung: config.json.bak",
        "config.saveFailed": "Einstellungen nicht gespeichert: {error}",
        // Systembefehle
        "system.screensaver": "Bildschirmschoner starten",
        "system.showTrash": "Papierkorb öffnen",
        "system.emptyTrash": "Papierkorb leeren",
        "system.logout": "Abmelden",
        "system.sleep": "Ruhezustand",
        "system.sleepDisplays": "Bildschirme ausschalten",
        "system.lock": "Bildschirm sperren",
        "system.restart": "Neustart",
        "system.shutdown": "Ausschalten",
        "system.hide": "Ausblenden",
        "system.quit": "Beenden",
        "system.forceQuit": "Sofort beenden",
        "system.quitAll": "Alle Apps beenden",
        "system.volumeUp": "Lauter",
        "system.volumeDown": "Leiser",
        "system.mute": "Ton aus",
        "system.eject": "Auswerfen",
        "system.ejectAll": "Alle Volumes auswerfen",
        // Fehlermeldungen der Aktionen (Statuszeile) und Hinweis-Treffer
        "action.failed": "Aktion fehlgeschlagen: {error}",
        "action.automationDenied": "gibby darf {app} nicht steuern.",
        "action.accessibilityMissing": "Zum Sperren braucht gibby das Recht Bedienungshilfen.",
        "action.sleep.blocked": "Ruhezustand nicht möglich: macOS lässt ihn auf diesem Mac gerade nicht zu (Fehler 0xE00002E2).",
        "action.sleep.failed": "Ruhezustand fehlgeschlagen: {error}",
        "action.sleep.noEffect": "macOS hat den Ruhezustand nicht ausgeführt",
        "action.hint.automation": "Automation erlauben",
        "action.hint.accessibility": "Bedienungshilfen erlauben",
        "action.hint.subtitle": "Öffnet den Einrichtungsassistenten",
        // Seiten der Einstellungen
        "page.overview": "Übersicht",
        "page.general": "Allgemein",
        "page.features": "Funktionen",
        "page.standard": "Standard",
        "page.files": "Dateisuche",
        "page.websearch": "Websuche",
        "page.bookmarks": "Lesezeichen",
        "page.calculator": "Rechner",
        "page.system": "System",
        "page.clipboard": "Zwischenablage",
        "page.snippets": "Snippets",
        "page.terminal": "Terminal",
        "page.exclusions": "Ausschlüsse",
        "page.appearance": "Aussehen",
        "page.advanced": "Erweitert",
        "page.info": "Info",
        // Funktionen
        "feature.apps.title": "Apps",
        "feature.apps.summary": "Programme starten",
        "feature.calculator.title": "Rechner",
        "feature.calculator.summary": "Ergebnis kopieren",
        "feature.open.title": "Dateien öffnen",
        "feature.open.summary": "Dateien und Ordner öffnen",
        "feature.find.title": "Im Finder zeigen",
        "feature.find.summary": "Datei im Finder zeigen",
        "feature.in.title": "Volltext",
        "feature.in.summary": "In Dateiinhalten suchen",
        "feature.tags.title": "Tags",
        "feature.tags.summary": "Dateien nach Finder-Tags",
        "feature.websearch.title": "Websuche",
        "feature.websearch.summary": "Im Web suchen",
        "feature.bookmarks.title": "Lesezeichen",
        "feature.bookmarks.summary": "Webseiten per Keyword öffnen",
        "feature.url.title": "URLs",
        "feature.url.summary": "Adressen direkt öffnen",
        "feature.system.title": "System",
        "feature.system.summary": "Systembefehle",
        "feature.terminal.title": "Terminal",
        "feature.terminal.summary": "SSH-Zugänge im Terminal öffnen",
        "feature.clipboard.title": "Zwischenablage",
        "feature.clipboard.summary": "Kopiertes wieder einfügen",
        "feature.snippets.title": "Snippets",
        "feature.snippets.summary": "Textbausteine einfügen",
        "feature.settings.title": "Einstellungen",
        "feature.settings.summary": "gibby einstellen",
        // Treffer
        "item.calc.subtitle": "Enter kopiert",
        "item.web.searchFor": "{title}-Suche nach {query}",
        "item.settings.title": "gibby-Einstellungen",
        "item.settings.subtitle": "Einstellungen öffnen",
        "item.url.subtitle": "URL öffnen",
        "item.ssh.subtitle": "SSH {address}",
        "item.ssh.adhoc": "Verbinden mit {address}",
        "item.clip.image": "Bild {size}",
        "item.clip.now": "gerade eben",
        "page.workflows": "Workflows",
        "page.actions": "Universal Actions",
        "feature.workflows.title": "Workflows",
        "feature.workflows.summary": "Skripte per Keyword ausführen",
        "feature.actions.title": "Universal Actions",
        "feature.actions.summary": "Aktionen auf einem Treffer",
        "workflow.example.uuid": "UUID erzeugen",
        "workflow.example.ip": "Lokale IP-Adresse",
        "workflow.example.lower": "Kleinschreiben",
        "item.workflow.notification": "Enter zeigt das Ergebnis als Mitteilung",
        "item.workflow.clipboard": "Enter kopiert das Ergebnis",
        "item.workflow.paste": "Enter fügt das Ergebnis ein",
        "item.workflow.list": "Enter zeigt die Ergebnisliste",
        "item.workflow.none": "Enter führt aus",
        "item.workflow.needsArg": "Argument eingeben",
        "item.workflow.loading": "lädt …",
        "item.workflow.empty": "Keine Einträge",
        "item.workflow.timeout": "{name}: Zeitlimit von {seconds} s überschritten",
        "item.workflow.tooLarge": "{name}: Ausgabe über 1 MB",
        "item.workflow.exit": "Exit-Code {code}",
        "item.workflow.replace": "Enter ersetzt die Markierung durch das Ergebnis",
        "item.workflow.input.emptyClipboard": "Die Zwischenablage enthält keinen Text",
        "item.workflow.input.noSelection": "Kein markierter Text in der vorigen App",
        "item.workflow.input.noAccess": "Markierten Text lesen braucht das Recht Bedienungshilfen",
        "item.snippet.workflowOff": "Workflow „{keyword}“ ist aus oder fehlt, nichts eingefügt",
        "item.snippet.workflowTooLarge": "{name}: Ausgabe über {kb} KB, nichts eingefügt",
        "action.open": "Öffnen",
        "action.openWith": "Öffnen mit …",
        "action.reveal": "Im Finder zeigen",
        "action.copyPath": "Pfad kopieren",
        "action.quickLook": "Quick Look",
        "action.trash": "In den Papierkorb",
        "action.copy": "Kopieren",
        "action.paste": "Einfügen",
        "action.search": "Mit {title} suchen",
        "action.uppercase": "In Großbuchstaben kopieren",
        "action.lowercase": "In Kleinbuchstaben kopieren",
        "action.saveSnippet": "Als Snippet speichern",
        // Kontakte und Musik
        "page.contacts": "Kontakte",
        "page.music": "Musik",
        "feature.contacts.title": "Kontakte",
        "feature.contacts.summary": "Kontakte per Name finden",
        "feature.music.title": "Musik",
        "feature.music.summary": "Musik-App steuern",
        "action.contact.open": "In Kontakte öffnen",
        "action.contact.mail": "E-Mail an {value}",
        "action.contact.call": "{value} anrufen",
        "action.contact.message": "Nachricht an {value}",
        "action.contact.map": "{value} in Karten zeigen",
        "action.contact.copy": "{value} kopieren",
        "music.playPause": "Wiedergabe/Pause",
        "music.next": "Nächster Titel",
        "music.previous": "Vorheriger Titel",
        "music.volumeUp": "Lauter",
        "music.volumeDown": "Leiser",
        "music.love": "Aktuellen Titel lieben",
        "item.music.playing": "Läuft · {detail}",
        "item.music.paused": "Pausiert · {detail}",
        "item.music.open": "Musik öffnen",
        "item.music.closed": "Musik ist nicht geöffnet",
        "item.music.searching": "Suche in der Mediathek …",
        "item.music.none": "Keine Treffer in der Mediathek",
        "item.music.track": "Titel",
        "item.music.album": "Album",
        "item.music.playlist": "Playlist",
        "item.music.access": "Musik freigeben",
        "item.music.denied": "gibby darf Musik noch nicht steuern",
        "item.music.timeout": "Musik antwortet nicht",
        "item.music.retry": "Enter versucht es erneut",
        "item.music.failed": "Musik-Fehler",
        // Passwörter
        "page.passwords": "Passwörter",
        "feature.passwords.title": "Passwörter",
        "feature.passwords.summary": "1Password und Bitwarden durchsuchen",
        "item.pass.loading": "{name}: Lade …",
        "item.pass.unlock": "{name} entsperren",
        "item.pass.unlock.subtitle": "Master-Passwort eingeben",
        "item.pass.error": "{name} nicht bereit",
        "item.pass.none": "Kein Passwort-Manager gefunden",
        "item.pass.none.subtitle": "1Password-CLI (op) oder Bitwarden-CLI (bw) installieren",
        "item.pass.notInstalled": "CLI nicht installiert",
        "item.pass.untrusted": "{name}-CLI abgelehnt: Besitzer, Schreibrechte oder Signatur passen nicht",
        "item.pass.locked": "Tresor gesperrt",
        "item.pass.timeout": "Passwort-Manager antwortet nicht",
        "item.pass.unknown": "Eintrag nicht mehr in der Liste",
        "item.pass.noValue": "Feld ist leer",
        "item.pass.failed": "{name}: Fehler",
        "item.pass.parse": "{name}: Liste nicht lesbar",
        "item.pass.op.integration": "1Password: in der 1Password-App unter Einstellungen > Entwickler die CLI-Integration einschalten",
        "item.pass.bw.login": "Bitwarden: nicht angemeldet, im Terminal „bw login“ ausführen",
        "item.pass.bw.unknown": "Bitwarden: Status unbekannt",
        "item.pass.bw.wrong": "Master-Passwort falsch",
        "item.pass.syncFailed": "{name}: Abgleich fehlgeschlagen",
        "action.pass.username": "Benutzername kopieren",
        "action.pass.password": "Passwort kopieren",
        "action.pass.totp": "Einmalcode kopieren",
        "action.pass.website": "Website öffnen",
        // Mails
        "page.mail": "Mail",
        "feature.mail.title": "Mail",
        "feature.mail.summary": "Mail in Apple Mail durchsuchen",
        "item.mail.searching": "Suche in Mail …",
        "item.mail.none": "Keine Mail gefunden",
        "item.mail.noSubject": "Kein Betreff",
        "item.mail.denied": "Mail-Suche braucht Festplattenvollzugriff",
        "item.mail.denied.hint": "Enter: Einstellungen > Mail, dort den Einrichtungsassistenten öffnen",
        "item.mail.noFolder": "Mail-Ordner nicht gefunden",
        "item.mail.noFolder.hint": "Enter: Einstellungen > Mail",
        "item.mail.scanned": "{count} Mails durchsucht",
        "item.mail.stopped": "Durchsucht bis {date} – Suche eingrenzen",
        "item.mail.stopped.none": "Zeitlimit erreicht – Suche eingrenzen",
        "action.mail.subject": "Betreff kopieren",
        "action.mail.sender": "Absender kopieren",
        // Große Schrift, Wörterbuch, Suchverlauf
        "feature.largetype.title": "Große Schrift",
        "feature.largetype.summary": "Treffer bildschirmfüllend anzeigen",
        "action.largeType": "Groß anzeigen",
        "page.dictionary": "Wörterbuch",
        "feature.dictionary.title": "Wörterbuch",
        "feature.dictionary.summary": "Wörter im macOS-Wörterbuch nachschlagen",
        "item.define.searching": "Suche im Wörterbuch …",
        "item.define.none": "Kein Eintrag im Wörterbuch",
        "page.translation": "Übersetzung",
        "feature.deepl.title": "DeepL",
        "feature.deepl.summary": "Text mit DeepL übersetzen (der Text geht an DeepL)",
        "item.workflow.sections": "Enter zeigt die Abschnitte",
        "item.translate.loading": "Übersetze mit {name} …",
        "item.translate.none": "Keine Übersetzung gefunden",
        "item.translate.settings": "Enter öffnet Einstellungen > Übersetzung",
        "item.translate.noKey": "{name}: kein API-Schlüssel hinterlegt",
        "item.translate.invalidKey": "{name}: API-Schlüssel ungültig",
        "item.translate.quota": "{name}: Kontingent erschöpft",
        "item.translate.rateLimited": "{name}: zu viele Anfragen, bitte kurz warten",
        "item.translate.network": "{name}: keine Verbindung",
        "item.translate.tooLong": "{name}: Text zu lang",
        "item.translate.invalidResponse": "{name}: unerwartete Antwort",
        "item.translate.server": "{name}: Fehler (HTTP {code})",
        "item.sections.invalid": "Ausgabe ist kein gültiges Abschnitts-JSON",
        "item.sections.tooLarge": "Ausgabe über {kb} KB",
        "item.sections.tooMany": "mehr als {count} Abschnitte",
        "item.sections.tooManyItems": "mehr als {count} Einträge in einem Abschnitt",
        "action.translate.copyAll": "Alle kopieren",
        "action.translate.copy": "„{value}“ kopieren",
        "action.translate.browser": "Im Browser öffnen",
        "feature.history.title": "Suchverlauf",
        "feature.history.summary": "Letzte Eingaben mit Pfeil hoch",
    ]

    static let en: [String: String] = [
        "language.system": "System",
        "config.reset": "config.json: invalid values reset ({fields}). Backup: config.json.bak",
        "config.resetAll": "config.json invalid, using defaults. Backup: config.json.bak",
        "config.saveFailed": "Settings not saved: {error}",
        "system.screensaver": "Start Screen Saver",
        "system.showTrash": "Open Trash",
        "system.emptyTrash": "Empty Trash",
        "system.logout": "Log Out",
        "system.sleep": "Sleep",
        "system.sleepDisplays": "Turn Off Displays",
        "system.lock": "Lock Screen",
        "system.restart": "Restart",
        "system.shutdown": "Shut Down",
        "system.hide": "Hide",
        "system.quit": "Quit",
        "system.forceQuit": "Force Quit",
        "system.quitAll": "Quit All Apps",
        "system.volumeUp": "Volume Up",
        "system.volumeDown": "Volume Down",
        "system.mute": "Mute",
        "system.eject": "Eject",
        "system.ejectAll": "Eject All Volumes",
        "action.failed": "Action failed: {error}",
        "action.automationDenied": "gibby is not allowed to control {app}.",
        "action.accessibilityMissing": "gibby needs the Accessibility permission to lock the screen.",
        "action.sleep.blocked": "Sleep not possible: macOS does not allow sleep on this Mac right now (error 0xE00002E2).",
        "action.sleep.failed": "Sleep failed: {error}",
        "action.sleep.noEffect": "macOS did not put the Mac to sleep",
        "action.hint.automation": "Allow Automation",
        "action.hint.accessibility": "Allow Accessibility",
        "action.hint.subtitle": "Opens the Setup Assistant",
        "page.overview": "Overview",
        "page.general": "General",
        "page.features": "Features",
        "page.standard": "Standard",
        "page.files": "File Search",
        "page.websearch": "Web Search",
        "page.bookmarks": "Bookmarks",
        "page.calculator": "Calculator",
        "page.system": "System",
        "page.clipboard": "Clipboard",
        "page.snippets": "Snippets",
        "page.terminal": "Terminal",
        "page.exclusions": "Exclusions",
        "page.appearance": "Appearance",
        "page.advanced": "Advanced",
        "page.info": "About",
        "feature.apps.title": "Apps",
        "feature.apps.summary": "Launch apps",
        "feature.calculator.title": "Calculator",
        "feature.calculator.summary": "Copy the result",
        "feature.open.title": "Open Files",
        "feature.open.summary": "Open files and folders",
        "feature.find.title": "Show in Finder",
        "feature.find.summary": "Show a file in Finder",
        "feature.in.title": "Full Text",
        "feature.in.summary": "Search file contents",
        "feature.tags.title": "Tags",
        "feature.tags.summary": "Files by Finder tags",
        "feature.websearch.title": "Web Search",
        "feature.websearch.summary": "Search the web",
        "feature.bookmarks.title": "Bookmarks",
        "feature.bookmarks.summary": "Open websites by keyword",
        "feature.url.title": "URLs",
        "feature.url.summary": "Open addresses directly",
        "feature.system.title": "System",
        "feature.system.summary": "System commands",
        "feature.terminal.title": "Terminal",
        "feature.terminal.summary": "Open SSH hosts in the terminal",
        "feature.clipboard.title": "Clipboard",
        "feature.clipboard.summary": "Paste what you copied",
        "feature.snippets.title": "Snippets",
        "feature.snippets.summary": "Insert text snippets",
        "feature.settings.title": "Settings",
        "feature.settings.summary": "Configure gibby",
        "item.calc.subtitle": "Return copies",
        "item.web.searchFor": "Search {title} for {query}",
        "item.settings.title": "gibby Settings",
        "item.settings.subtitle": "Open settings",
        "item.url.subtitle": "Open URL",
        "item.ssh.subtitle": "SSH {address}",
        "item.ssh.adhoc": "Connect to {address}",
        "item.clip.image": "Image {size}",
        "item.clip.now": "just now",
        "page.workflows": "Workflows",
        "page.actions": "Universal Actions",
        "feature.workflows.title": "Workflows",
        "feature.workflows.summary": "Run scripts by keyword",
        "feature.actions.title": "Universal Actions",
        "feature.actions.summary": "Actions on a result",
        "workflow.example.uuid": "Generate UUID",
        "workflow.example.ip": "Local IP address",
        "workflow.example.lower": "Lowercase",
        "item.workflow.notification": "Return shows the result as a notification",
        "item.workflow.clipboard": "Return copies the result",
        "item.workflow.paste": "Return pastes the result",
        "item.workflow.list": "Return shows the result list",
        "item.workflow.none": "Return runs the script",
        "item.workflow.needsArg": "Type an argument",
        "item.workflow.loading": "loading …",
        "item.workflow.empty": "No entries",
        "item.workflow.timeout": "{name}: time limit of {seconds} s exceeded",
        "item.workflow.tooLarge": "{name}: output over 1 MB",
        "item.workflow.exit": "exit code {code}",
        "item.workflow.replace": "Return replaces the selection with the result",
        "item.workflow.input.emptyClipboard": "The clipboard contains no text",
        "item.workflow.input.noSelection": "No selected text in the previous app",
        "item.workflow.input.noAccess": "Reading selected text needs the Accessibility permission",
        "item.snippet.workflowOff": "Workflow “{keyword}” is off or missing, nothing inserted",
        "item.snippet.workflowTooLarge": "{name}: output over {kb} KB, nothing inserted",
        "action.open": "Open",
        "action.openWith": "Open With …",
        "action.reveal": "Show in Finder",
        "action.copyPath": "Copy Path",
        "action.quickLook": "Quick Look",
        "action.trash": "Move to Trash",
        "action.copy": "Copy",
        "action.paste": "Paste",
        "action.search": "Search with {title}",
        "action.uppercase": "Copy as Uppercase",
        "action.lowercase": "Copy as Lowercase",
        "action.saveSnippet": "Save as Snippet",
        // Contacts and Music
        "page.contacts": "Contacts",
        "page.music": "Music",
        "feature.contacts.title": "Contacts",
        "feature.contacts.summary": "Find contacts by name",
        "feature.music.title": "Music",
        "feature.music.summary": "Control the Music app",
        "action.contact.open": "Open in Contacts",
        "action.contact.mail": "Email {value}",
        "action.contact.call": "Call {value}",
        "action.contact.message": "Message {value}",
        "action.contact.map": "Show {value} in Maps",
        "action.contact.copy": "Copy {value}",
        "music.playPause": "Play/Pause",
        "music.next": "Next Track",
        "music.previous": "Previous Track",
        "music.volumeUp": "Volume Up",
        "music.volumeDown": "Volume Down",
        "music.love": "Love Current Track",
        "item.music.playing": "Playing · {detail}",
        "item.music.paused": "Paused · {detail}",
        "item.music.open": "Open Music",
        "item.music.closed": "Music is not open",
        "item.music.searching": "Searching the library …",
        "item.music.none": "No matches in the library",
        "item.music.track": "Song",
        "item.music.album": "Album",
        "item.music.playlist": "Playlist",
        "item.music.access": "Allow Music",
        "item.music.denied": "gibby may not control Music yet",
        "item.music.timeout": "Music is not responding",
        "item.music.retry": "Return tries again",
        "item.music.failed": "Music error",
        // Passwords
        "page.passwords": "Passwords",
        "feature.passwords.title": "Passwords",
        "feature.passwords.summary": "Search 1Password and Bitwarden",
        "item.pass.loading": "{name}: Loading …",
        "item.pass.unlock": "Unlock {name}",
        "item.pass.unlock.subtitle": "Enter master password",
        "item.pass.error": "{name} not ready",
        "item.pass.none": "No password manager found",
        "item.pass.none.subtitle": "Install the 1Password CLI (op) or the Bitwarden CLI (bw)",
        "item.pass.notInstalled": "CLI not installed",
        "item.pass.untrusted": "{name} CLI rejected: owner, write permissions or signature do not match",
        "item.pass.locked": "Vault locked",
        "item.pass.timeout": "Password manager is not responding",
        "item.pass.unknown": "Item no longer in the list",
        "item.pass.noValue": "Field is empty",
        "item.pass.failed": "{name}: error",
        "item.pass.parse": "{name}: list not readable",
        "item.pass.op.integration": "1Password: turn on the CLI integration in the 1Password app under Settings > Developer",
        "item.pass.bw.login": "Bitwarden: not logged in, run “bw login” in Terminal",
        "item.pass.bw.unknown": "Bitwarden: status unknown",
        "item.pass.bw.wrong": "Wrong master password",
        "item.pass.syncFailed": "{name}: sync failed",
        "action.pass.username": "Copy Username",
        "action.pass.password": "Copy Password",
        "action.pass.totp": "Copy One-Time Code",
        "action.pass.website": "Open Website",
        // Mail
        "page.mail": "Mail",
        "feature.mail.title": "Mail",
        "feature.mail.summary": "Search messages in Apple Mail",
        "item.mail.searching": "Searching mail …",
        "item.mail.none": "No messages found",
        "item.mail.noSubject": "No Subject",
        "item.mail.denied": "Mail search needs Full Disk Access",
        "item.mail.denied.hint": "Enter: Settings > Mail, then open the setup assistant",
        "item.mail.noFolder": "Mail folder not found",
        "item.mail.noFolder.hint": "Enter: Settings > Mail",
        "item.mail.scanned": "{count} messages searched",
        "item.mail.stopped": "Searched back to {date} – refine your search",
        "item.mail.stopped.none": "Time limit reached – refine your search",
        "action.mail.subject": "Copy Subject",
        "action.mail.sender": "Copy Sender",
        // Large type, dictionary, search history
        "feature.largetype.title": "Large Type",
        "feature.largetype.summary": "Show a result full screen",
        "action.largeType": "Show Large",
        "page.dictionary": "Dictionary",
        "feature.dictionary.title": "Dictionary",
        "feature.dictionary.summary": "Look up words in the macOS dictionary",
        "item.define.searching": "Searching the dictionary …",
        "item.define.none": "No dictionary entry",
        "page.translation": "Translation",
        "feature.deepl.title": "DeepL",
        "feature.deepl.summary": "Translate text with DeepL (the text goes to DeepL)",
        "item.workflow.sections": "Return shows the sections",
        "item.translate.loading": "Translating with {name} …",
        "item.translate.none": "No translation found",
        "item.translate.settings": "Return opens Settings > Translation",
        "item.translate.noKey": "{name}: no API key set",
        "item.translate.invalidKey": "{name}: API key invalid",
        "item.translate.quota": "{name}: quota used up",
        "item.translate.rateLimited": "{name}: too many requests, please wait a moment",
        "item.translate.network": "{name}: no connection",
        "item.translate.tooLong": "{name}: text too long",
        "item.translate.invalidResponse": "{name}: unexpected response",
        "item.translate.server": "{name}: error (HTTP {code})",
        "item.sections.invalid": "output is not valid sections JSON",
        "item.sections.tooLarge": "output over {kb} KB",
        "item.sections.tooMany": "more than {count} sections",
        "item.sections.tooManyItems": "more than {count} entries in one section",
        "action.translate.copyAll": "Copy all",
        "action.translate.copy": "Copy “{value}”",
        "action.translate.browser": "Open in browser",
        "feature.history.title": "Search History",
        "feature.history.summary": "Recent input with arrow up",
    ]
}
