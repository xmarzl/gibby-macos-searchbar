import Foundation

public enum ItemKind: Sendable { case application, calculator, fallbackWebSearch, systemSetting, file, webSearch, url, system, settings, keyword, ssh,
                                  clipboard, snippet, workflow, contact, music, password, mail, dictionary, translation }

/// Was Enter mit einem Treffer macht. Die App führt die Aktion aus, der Kern bleibt AppKit-frei.
public enum ItemAction: Sendable, Hashable {
    case openApp(path: String)
    case openFile(path: String)              // Datei oder Ordner öffnen
    case revealFile(path: String)            // im Finder zeigen
    case openURL(String)
    case copyText(String)                    // Rechner
    case system(SystemCommand, target: String?)  // target = Bundle-ID für hide/quit/forcequit
    case openSettings(page: String?)         // "gibby"
    case autocomplete(String)                // Feld auf diesen Text setzen, Panel bleibt offen
    case ssh(SSHHost)                        // im Standardterminal (`GibbyConfig.terminal`) verbinden
    case clipboard(id: String)               // Verlaufseintrag (`ClipboardEntry.id`) einfügen
    case snippet(id: String)                 // Snippet (`Snippet.id`) mit Platzhaltern einfügen
    case workflow(id: String, argument: String?)  // Workflow-Skript ausführen, Ausgabe laut Workflow
    case workflowItem(id: String, arg: String)    // Eintrag einer Ergebnisliste: `arg` an das Listenziel des Workflows
    case contact(id: String)                 // Kontakt (`Contact.id`) in der Kontakte-App öffnen
    case music(MusicCommand)                 // Musik-App steuern
    case musicPlay(kind: MusicHit.Kind, id: String)  // Titel, Album oder Playlist abspielen
    case musicAccess                         // Automation-Recht für Musik anfragen (sonst Einrichtungsassistent)
    case setupAssistant                      // Einrichtungsassistent öffnen (Hinweis nach Fehler, auch bei „nicht mehr anzeigen“)
    case password(PasswordProviderID, id: String)  // Enter: Passwort kopieren, Cmd+Enter: Benutzername
    case passwordUnlock(PasswordProviderID)  // sicheres Eingabefeld für das Master-Passwort
    /// Enter: in Apple Mail öffnen, Cmd+Enter: emlx-Datei im Finder zeigen.
    /// `indirect`: die große Nutzlast bliebe sonst in jedem `SearchItem` und verlangsamt die App-Suche um ein Vielfaches.
    indirect case mail(MailMessage)
    /// Wortart-Gruppe eines Übersetzungsdienstes: Enter kopiert `text`, die Aktionsliste kennt die Einträge einzeln.
    indirect case translation(TranslationRow)
}

public enum ItemIcon: Sendable, Hashable {
    case file(path: String), symbol(String), app(bundleID: String)
    case web(host: String)   // Favicon der Seite, die App lädt es
    case terminal            // Icon des Standardterminals (SSH-Treffer)
    case thumbnail(path: String)  // Vorschau einer Bilddatei (Verlaufseintrag)
    case password(PasswordProviderID)  // Icon der Anbieter-App, sonst Schlüssel

    /// Favicon des URL-Hosts, ohne Host das Symbol.
    static func web(url: String, else symbol: String) -> ItemIcon {
        WebSearch.host(of: url).map { .web(host: $0) } ?? .symbol(symbol)
    }
}

public enum SystemCommand: String, Sendable, CaseIterable, Codable {
    case screensaver, showTrash, emptyTrash, logout, sleep, sleepDisplays, lock, restart, shutdown,
         hide, quit, forceQuit, quitAll, volumeUp, volumeDown, mute, eject, ejectAll

    /// Befehle, die eine laufende App als Ziel brauchen.
    public var needsTarget: Bool { self == .hide || self == .quit || self == .forceQuit }
}

/// `isRegular`: App mit Dock-Symbol (regular activation policy).
public struct RunningApp: Sendable {
    public let name, bundleID, path: String
    public let isRegular, isHidden: Bool

    public init(name: String, bundleID: String, path: String, isRegular: Bool = true, isHidden: Bool = false) {
        self.name = name
        self.bundleID = bundleID
        self.path = path
        self.isRegular = isRegular
        self.isHidden = isHidden
    }
}

extension SystemCommand {
    /// Ziele: `hide` nur sichtbare Apps, `kill` und `kill-with-force` alle laufenden; nur Apps mit Dock-Symbol, nie gibby.
    public func targets(_ apps: [RunningApp]) -> [RunningApp] {
        apps.filter { $0.isRegular && !AppScanner.ownBundleIDs.contains($0.bundleID) && (self != .hide || !$0.isHidden) }
    }

    /// Ruhezustand: `pmset sleepnow` nur, wenn das System-Events-Skript scheiterte und es nicht am fehlenden
    /// Automation-Recht (-1743, -10004) oder einem Abbruch (-128) lag.
    public static func sleepNeedsPmset(exitCode: Int32, stderr: String) -> Bool {
        exitCode != 0 && !["(-1743)", "(-10004)", "(-128)"].contains { stderr.contains($0) }
    }
}

public struct SearchItem: Sendable, Hashable {
    public let id: String          // stabil, z. B. Bundle-ID oder Pfad
    public let kind: ItemKind
    public let title: String
    public let subtitle: String
    public let path: String?       // Dateisystempfad
    public let argument: String    // Wert der Aktion als Text (Pfad, Ergebnis, URL)
    public let action: ItemAction
    public let icon: ItemIcon
    public let confirm: Bool       // erst nach Bestätigung ausführen
    /// Text für Tab: Feld darauf setzen, Panel bleibt offen. Bei `.autocomplete(s)` ist es `s`,
    /// Ordner in open/find (Pfad-Eingabe) haben hier `"<kw> <pfad>/"`, Enter öffnet bzw. zeigt den Ordner.
    public let autocomplete: String?

    public init(id: String, kind: ItemKind, title: String, subtitle: String, path: String?, argument: String,
                action: ItemAction, icon: ItemIcon, confirm: Bool = false, autocomplete: String? = nil) {
        self.id = id
        self.kind = kind
        self.title = title
        self.subtitle = subtitle
        self.path = path
        self.argument = argument
        self.action = action
        self.icon = icon
        self.confirm = confirm
        if let autocomplete { self.autocomplete = autocomplete }
        else if case .autocomplete(let s) = action { self.autocomplete = s }
        else { self.autocomplete = nil }
    }

    /// Aktion und Icon aus `kind` abgeleitet.
    public init(id: String, kind: ItemKind, title: String, subtitle: String, path: String?, argument: String) {
        let action: ItemAction
        let icon: ItemIcon
        switch kind {
        case .application: action = .openApp(path: argument); icon = .file(path: path ?? argument)
        case .file: action = .openFile(path: argument); icon = .file(path: path ?? argument)
        case .calculator: action = .copyText(argument); icon = .symbol("equal.circle")
        case .settings: action = .openSettings(page: argument.isEmpty ? nil : argument); icon = .symbol("gearshape")
        case .keyword: action = .autocomplete(argument); icon = .symbol("questionmark.circle")
        case .fallbackWebSearch, .webSearch: action = .openURL(argument); icon = .web(url: argument, else: "magnifyingglass")
        case .url: action = .openURL(argument); icon = .web(url: argument, else: "globe")
        case .systemSetting, .system: action = .openURL(argument); icon = .symbol("globe")
        case .ssh: action = .openURL(argument); icon = .terminal
        case .clipboard: action = .clipboard(id: argument); icon = .symbol("doc.on.clipboard")
        case .snippet: action = .snippet(id: argument); icon = .symbol("text.quote")
        case .workflow: action = .workflow(id: argument, argument: nil); icon = .symbol("bolt")
        case .contact: action = .contact(id: argument); icon = .symbol("person.crop.circle.fill")
        case .music: action = .music(MusicCommand(rawValue: argument) ?? .playPause); icon = .symbol("music.note")
        case .password: action = .autocomplete(argument); icon = .symbol("key.fill")
        case .mail: action = .autocomplete(argument); icon = .app(bundleID: MailSearch.appBundleID)
        case .dictionary: action = .openURL(Definitions.url(title)); icon = .app(bundleID: Definitions.appBundleID)
        case .translation: action = .copyText(argument); icon = .symbol("translate")
        }
        self.init(id: id, kind: kind, title: title, subtitle: subtitle, path: path, argument: argument,
                  action: action, icon: icon)
    }
}

/// Gelernter Treffer für die Tabelle in den Einstellungen.
public struct LearnedEntry: Sendable, Hashable, Identifiable {
    public let id: String          // itemID (Bundle-Pfad, Datei-Pfad)
    public let title: String       // aus dem Index, sonst Dateiname
    public let queries: [String]   // zuletzt getippte Eingaben, neueste zuerst
    public let count: Int          // Anzahl Auswahlen
    public let lastUsed: Date

    public init(id: String, title: String, queries: [String], count: Int, lastUsed: Date) {
        self.id = id
        self.title = title
        self.queries = queries
        self.count = count
        self.lastUsed = lastUsed
    }
}

public struct SearchResult: Sendable {
    public let item: SearchItem
    public let score: Double

    public init(item: SearchItem, score: Double) {
        self.item = item
        self.score = score
    }
}

public struct EngineConfig: Sendable {
    public var appScopes: [String]
    public var dataDirectory: URL

    public init(appScopes: [String], dataDirectory: URL) {
        self.appScopes = appScopes
        self.dataDirectory = dataDirectory
    }

    public static let `default`: EngineConfig = {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: home + "/Library/Application Support")
        return EngineConfig(
            appScopes: [
                "/Applications",
                "/Applications/Utilities",
                "/System/Applications",
                "/System/Applications/Utilities",
                home + "/Applications",
                "/System/Library/CoreServices/Applications",
                "/System/Library/CoreServices", // nur Finder.app, siehe AppScanner
            ],
            dataDirectory: support.appendingPathComponent("gibby", isDirectory: true)
        )
    }()
}

public struct CalcResult: Sendable {
    public let value: Double
    public let display: String
    public let copyValue: String
}
