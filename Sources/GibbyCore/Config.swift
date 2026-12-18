import Foundation

/// Einstellungen aus `config.json`. Fehlende Felder bekommen Defaults, kaputte Dateien landen in `.bak`.
public struct GibbyConfig: Codable, Sendable, Hashable {
    public var hotkey = "option+space"
    public var launchAtLogin = false
    public var checkUpdates = true
    /// Geladene Updates ohne Nachfrage installieren. Aus (Standard): erst nach Zustimmung des Nutzers.
    public var autoInstallUpdates = false
    public var fileSearch = FileSearchConfig()
    public var webSearches = WebSearch.defaults
    public var system = SystemCommandSetting.defaults
    public var calculator = CalculatorConfig()
    /// Abgeschaltete Funktionen ohne eigenen Schalter (IDs aus `FeatureInfo`).
    public var disabledFeatures: [String] = []
    /// `WebSearch.id` der Standardsuchmaschine, einziger Fallback bei 0 Treffern.
    public var defaultSearch = "ddg"
    /// Bundle-ID des Standardterminals für SSH.
    public var terminal = "com.apple.Terminal"
    public var sshHosts: [SSHHost] = []
    public var sshKeyword = "ssh"
    public var exclusions = Exclusions()
    /// "system" | "de" | "en"
    public var language = "system"
    /// Theme-ID oder "custom"
    public var theme = "system"
    /// Gelerntes (Frecency und Latching): an/aus, Speicherdauer, Maximalgröße.
    public var learning = LearningConfig()
    /// Zwischenablage-Verlauf: an/aus, Keyword, Hotkey, Aufbewahrung, Typen, App-Ausschlüsse.
    public var clipboard = ClipboardConfig()
    /// Snippets: an/aus, Keyword und die Liste selbst (Begründung siehe `SnippetsConfig`).
    public var snippets = SnippetsConfig()
    /// Kontakte: aus bis zum Einschalten (Datenschutz). Keyword sucht auch in E-Mail und Telefon.
    public var contacts = KeywordSetting(keyword: "contact", enabled: false)
    /// Mails aus Apple Mail (Dateien nur gelesen, ohne Spotlight): aus bis zum Einschalten (Datenschutz), nur nach dem Keyword.
    public var mail = MailConfig()
    /// Musik-App steuern: Keyword zeigt aktuellen Titel und Befehle, mit Text die Mediathek.
    public var music = KeywordSetting(keyword: "music")
    /// Passwort-Manager (1Password, Bitwarden): aus bis zum Einschalten, Keyword `pass`.
    public var passwords = PasswordsConfig()
    /// Wörterbuch: `define <wort>` zeigt die Definition aus den lokalen macOS-Wörterbüchern.
    public var dictionary = KeywordSetting(keyword: "define")
    /// DeepL (`deepl <text>`): aus bis zum Einschalten (der Text geht an DeepL). Der API-Schlüssel steht nie hier,
    /// nur im Schlüsselbund (`KeychainSecretStore.deepl`).
    public var deepl = DeepLConfig()
    /// Erledigte einmalige Umstellungen. Neue Configs haben alle, siehe `GibbyConfig.migrate`.
    public var migrations = GibbyConfig.allMigrations

    /// `gibbyExcluded`: Configs aus 0.3.0 mit leerer App-Ausschlussliste bekommen einmalig `local.gibby`.
    /// `quitKill`: Keyword „App beenden“ steht noch auf `quit` -> einmalig `kill`.
    /// `bwLock5`: Bitwarden-Sperre steht noch auf dem alten Standard 15 min -> einmalig 5 min.
    public static let allMigrations = ["gibbyExcluded", "quitKill", "forceQuitKill", "bwLock5"]
    /// Schlüsselbund-Einträge des alten SSH-Passwortspeichers gelöscht (`SSHKeychain.removeAll`). Läuft in der App
    /// (Nebenwirkung), daher nicht in `allMigrations`: auch neue Configs räumen einmal auf.
    public static let sshKeychainPurged = "sshKeychainPurged"

    public init() {}

    enum CodingKeys: String, CodingKey {
        case hotkey, launchAtLogin, checkUpdates, autoInstallUpdates, fileSearch, webSearches, system, calculator, disabledFeatures,
             defaultSearch, terminal, sshHosts, sshKeyword, exclusions, language, theme, learning, clipboard, snippets,
             contacts, mail, music, passwords, dictionary, deepl, migrations
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = GibbyConfig()
        hotkey = try c.value(.hotkey, d.hotkey)
        launchAtLogin = try c.value(.launchAtLogin, d.launchAtLogin)
        checkUpdates = try c.value(.checkUpdates, d.checkUpdates)
        autoInstallUpdates = try c.value(.autoInstallUpdates, d.autoInstallUpdates)
        fileSearch = try c.value(.fileSearch, d.fileSearch)
        webSearches = try c.value(.webSearches, d.webSearches)
        calculator = try c.value(.calculator, d.calculator)
        disabledFeatures = try c.value(.disabledFeatures, d.disabledFeatures)
        defaultSearch = try c.value(.defaultSearch, d.defaultSearch)
        terminal = try c.value(.terminal, d.terminal)
        sshHosts = try c.value(.sshHosts, d.sshHosts)
        sshKeyword = try c.value(.sshKeyword, d.sshKeyword)
        exclusions = try c.value(.exclusions, d.exclusions)
        language = try c.value(.language, d.language)
        theme = try c.value(.theme, d.theme)
        learning = try c.value(.learning, d.learning)
        clipboard = try c.value(.clipboard, d.clipboard)
        snippets = try c.value(.snippets, d.snippets)
        contacts = try c.value(.contacts, d.contacts)
        mail = try c.value(.mail, d.mail)
        music = try c.value(.music, d.music)
        passwords = try c.value(.passwords, d.passwords)
        dictionary = try c.value(.dictionary, d.dictionary)
        deepl = try c.value(.deepl, d.deepl)
        migrations = try c.value(.migrations, [])
        // Unbekannte Befehle ignorieren, neue Befehle mit Default ergänzen
        let raw = try c.value(.system, [String: SystemCommandSetting]())
        system = d.system
        for (k, v) in raw { if let cmd = SystemCommand(rawValue: k) { system[cmd] = v } }
        migrate()
    }

    /// Einmalige Umstellungen. Danach steht die ID in `migrations`, eine spätere Änderung bleibt erhalten.
    mutating func migrate() {
        if !migrations.contains("gibbyExcluded") {
            if exclusions.apps.isEmpty { exclusions.apps = Exclusions.defaultApps }
            migrations.append("gibbyExcluded")
        }
        if !migrations.contains("quitKill") {
            if system[.quit]?.keyword == "quit" { system[.quit]?.keyword = "kill" }
            migrations.append("quitKill")
        }
        if !migrations.contains("forceQuitKill") {
            if system[.forceQuit]?.keyword == "forcequit" { system[.forceQuit]?.keyword = "kill-with-force" }
            migrations.append("forceQuitKill")
        }
        if !migrations.contains("bwLock5") {
            if passwords.lockMinutes == 15 { passwords.lockMinutes = 5 }
            migrations.append("bwLock5")
        }
    }

    /// Standardsuchmaschine, die wirklich greift: `defaultSearch`, wenn vorhanden, aktiv und mit `{query}`,
    /// sonst die erste aktive Suche mit `{query}`.
    public var effectiveDefaultSearch: WebSearch? {
        webSearches.first { $0.id == defaultSearch && $0.enabled && $0.takesQuery }
            ?? webSearches.first { $0.enabled && $0.takesQuery }
    }

    /// Nicht abschaltbar: ohne `gibby` und `?` gäbe es keinen Weg zurück in die Einstellungen.
    public static let alwaysOnFeatures: Set<String> = ["settings"]

    /// Schalter der Übersicht. IDs siehe `FeatureInfo.features`.
    public func isEnabled(feature id: String) -> Bool {
        switch id {
        case _ where Self.alwaysOnFeatures.contains(id): true
        case "calculator": calculator.enabled
        case "open": fileSearch.open.enabled
        case "find": fileSearch.find.enabled
        case "in": fileSearch.content.enabled
        case "tags": fileSearch.tags.enabled
        case "clipboard": clipboard.enabled
        case "snippets": snippets.enabled
        case "contacts": contacts.enabled
        case "mail": mail.enabled
        case "music": music.enabled
        case "passwords": passwords.enabled
        case "dictionary": dictionary.enabled
        case "deepl": deepl.enabled
        case "history": learning.searchHistory
        default: !disabledFeatures.contains(id)
        }
    }

    public mutating func setEnabled(feature id: String, _ on: Bool) {
        switch id {
        case _ where Self.alwaysOnFeatures.contains(id): break
        case "calculator": calculator.enabled = on
        case "open": fileSearch.open.enabled = on
        case "find": fileSearch.find.enabled = on
        case "in": fileSearch.content.enabled = on
        case "tags": fileSearch.tags.enabled = on
        case "clipboard": clipboard.enabled = on
        case "snippets": snippets.enabled = on
        case "contacts": contacts.enabled = on
        case "mail": mail.enabled = on
        case "music": music.enabled = on
        case "passwords": passwords.enabled = on
        case "dictionary": dictionary.enabled = on
        case "deepl": deepl.enabled = on
        case "history": learning.searchHistory = on
        default:
            disabledFeatures.removeAll { $0 == id }
            if !on { disabledFeatures.append(id) }
        }
    }
}

/// DeepL: An/Aus (Standard aus), Keyword, Standard-Zielsprache (`DeepL.targets`, sonst Deutsch).
public struct DeepLConfig: Codable, Sendable, Hashable {
    public var keyword = "deepl"
    public var enabled = false
    public var targetLanguage = DeepL.defaultTarget

    public init() {}

    enum CodingKeys: String, CodingKey { case keyword, enabled, targetLanguage }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = DeepLConfig()
        keyword = try c.value(.keyword, d.keyword)
        enabled = try c.value(.enabled, d.enabled)
        let t = try c.value(.targetLanguage, d.targetLanguage)
        targetLanguage = DeepL.targets.contains(t) ? t : d.targetLanguage
    }
}

public struct KeywordSetting: Codable, Sendable, Hashable {
    public var keyword: String
    public var enabled: Bool

    public init(keyword: String, enabled: Bool = true) {
        self.keyword = keyword
        self.enabled = enabled
    }
}

/// Mail-Suche: An/Aus (Standard aus), Keyword, Zeitbudget je Suchlauf (ganze Sekunden, das Zahlfeld kennt keine
/// Nachkommastellen) und Trefferlimit. Fehlende Felder bekommen Defaults, Werte außerhalb der Grenzen werden eingeklemmt.
public struct MailConfig: Codable, Sendable, Hashable {
    public static let secondsRange = 1...60
    public static let resultsRange = 5...200
    public static let defaultSeconds = Int(MailSearch.budget)
    public static let defaultResults = MailSearch.limit

    public var keyword = "mail"
    public var enabled = false
    /// Maximale Suchdauer in Sekunden; 0 oder leer = Standard.
    public var searchSeconds = MailConfig.defaultSeconds
    /// Maximale Treffer je Suchlauf.
    public var maxResults = MailConfig.defaultResults

    public init() {}

    enum CodingKeys: String, CodingKey { case keyword, enabled, searchSeconds, maxResults }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = MailConfig()
        keyword = try c.value(.keyword, d.keyword)
        enabled = try c.value(.enabled, d.enabled)
        // Auch Dezimalzahlen (z. B. 2.5) aus Hand-Configs: aufgerundet auf ganze Sekunden
        searchSeconds = Self.seconds(Int((try c.value(.searchSeconds, Double(d.searchSeconds))).rounded(.up)))
        maxResults = Self.results(try c.value(.maxResults, d.maxResults))
    }

    /// Sekunden im Bereich 1–60, 0 oder weniger = Standard.
    public static func seconds(_ v: Int) -> Int {
        v <= 0 ? defaultSeconds : min(secondsRange.upperBound, max(secondsRange.lowerBound, v))
    }

    /// Treffer im Bereich 5–200.
    public static func results(_ v: Int) -> Int { min(resultsRange.upperBound, max(resultsRange.lowerBound, v)) }

    /// Zeitbudget und Limit, wie die Suche sie nutzt (eingeklemmt, auch nach Änderung im Speicher).
    public var budget: TimeInterval { TimeInterval(Self.seconds(searchSeconds)) }
    public var limit: Int { Self.results(maxResults) }
}

/// Passwort-Manager. Ein Anbieter: an/aus und eigener Pfad zur CLI (leer = Standardorte).
public struct PasswordProviderConfig: Codable, Sendable, Hashable {
    public var enabled = true
    public var path = ""

    public init() {}

    enum CodingKeys: String, CodingKey { case enabled, path }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.value(.enabled, true)
        path = try c.value(.path, "")
    }
}

/// `clearSeconds`: Zwischenablage nach so vielen Sekunden leeren. `lockMinutes`: Bitwarden nach Leerlauf sperren.
public struct PasswordsConfig: Codable, Sendable, Hashable {
    public var enabled = false
    public var keyword = "pass"
    public var onePassword = PasswordProviderConfig()
    public var bitwarden = PasswordProviderConfig()
    public var clearSeconds = 30
    public var lockMinutes = 5

    public init() {}

    enum CodingKeys: String, CodingKey { case enabled, keyword, onePassword, bitwarden, clearSeconds, lockMinutes }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = PasswordsConfig()
        enabled = try c.value(.enabled, d.enabled)
        keyword = try c.value(.keyword, d.keyword)
        onePassword = try c.value(.onePassword, d.onePassword)
        bitwarden = try c.value(.bitwarden, d.bitwarden)
        clearSeconds = try c.value(.clearSeconds, d.clearSeconds)
        lockMinutes = try c.value(.lockMinutes, d.lockMinutes)
    }

    /// Muss beim Übergang `old` -> `self` gesperrt werden? Funktion aus, Anbieter aus oder eigener Pfad geändert.
    public func needsLock(from old: PasswordsConfig) -> Bool {
        if old.enabled && !enabled { return true }
        return PasswordProviderID.allCases.contains { p in (old[p].enabled && !self[p].enabled) || old[p].path != self[p].path }
    }

    public subscript(_ p: PasswordProviderID) -> PasswordProviderConfig {
        get { p == .onePassword ? onePassword : bitwarden }
        set { if p == .onePassword { onePassword = newValue } else { bitwarden = newValue } }
    }
}

public struct FileSearchConfig: Codable, Sendable, Hashable {
    public var open = KeywordSetting(keyword: "open")
    public var find = KeywordSetting(keyword: "find")
    public var content = KeywordSetting(keyword: "in")
    public var tags = KeywordSetting(keyword: "tags")
    /// Leertaste oder `'` als erstes Zeichen = open
    public var quickSpace = true
    public var resultLimit = 40
    /// Versteckte Dateien (Punkt-Namen) in open/find zeigen. Spotlight kennt sie nicht, gibby scannt `~` im Hintergrund.
    public var showHidden = true
    /// Ausgeschlossene Inhaltstypen (UTI, z. B. "com.apple.mail.emlx")
    public var excludedKinds: [String] = []

    public init() {}

    enum CodingKeys: String, CodingKey {
        case open, find, content = "in", tags, quickSpace, resultLimit, showHidden, excludedKinds
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = FileSearchConfig()
        open = try c.value(.open, d.open)
        find = try c.value(.find, d.find)
        content = try c.value(.content, d.content)
        tags = try c.value(.tags, d.tags)
        quickSpace = try c.value(.quickSpace, d.quickSpace)
        resultLimit = try c.value(.resultLimit, d.resultLimit)
        showHidden = try c.value(.showHidden, d.showHidden)
        excludedKinds = try c.value(.excludedKinds, d.excludedKinds)
    }
}

public struct WebSearch: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var keyword: String
    public var title: String
    /// URL mit Platzhalter `{query}`. Ohne Platzhalter öffnet das Keyword die URL direkt.
    public var url: String
    public var enabled: Bool
    /// Ignoriert, wird nicht geschrieben. Fallback ist nur noch `GibbyConfig.defaultSearch`.
    @available(*, deprecated, message: "GibbyConfig.defaultSearch verwenden")
    public var fallback: Bool { get { false } set {} }

    public init(id: String, keyword: String, title: String, url: String, enabled: Bool = true) {
        self.id = id
        self.keyword = keyword
        self.title = title
        self.url = url
        self.enabled = enabled
    }

    @available(*, deprecated, message: "fallback wird ignoriert, GibbyConfig.defaultSearch verwenden")
    public init(id: String, keyword: String, title: String, url: String, enabled: Bool = true, fallback: Bool) {
        self.init(id: id, keyword: keyword, title: title, url: url, enabled: enabled)
    }

    enum CodingKeys: String, CodingKey { case id, keyword, title, url, enabled }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        keyword = try c.value(.keyword, "")
        id = try c.value(.id, keyword)
        title = try c.value(.title, keyword)
        url = try c.value(.url, "")
        enabled = try c.value(.enabled, true)
    }

    public var takesQuery: Bool { url.contains("{query}") }

    /// Lesezeichen: URL ohne `{query}`, eigene Funktion „bookmarks“. Websuche sind nur Einträge mit `{query}`.
    public var isBookmark: Bool { !url.contains("{query}") }

    /// URL mit eingesetzter, kodierter Anfrage.
    public func url(for query: String) -> String {
        url.replacingOccurrences(of: "{query}", with: Self.encode(query))
    }

    /// Kodiert für einen Query-Wert (auch `& + = ? #`).
    static func encode(_ s: String) -> String {
        s.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed.subtracting(CharacterSet(charactersIn: "&+=?#"))) ?? s
    }

    /// Host der URL-Vorlage, z. B. `duckduckgo.com` (für das Favicon).
    public var host: String? { WebSearch.host(of: url.replacingOccurrences(of: "{query}", with: "")) }

    static func host(of url: String) -> String? {
        guard let h = URL(string: url)?.host, !h.isEmpty else { return nil }
        return h.lowercased()
    }

    /// DuckDuckGo (`duck`) ist die Standardsuchmaschine, siehe `GibbyConfig.defaultSearch`.
    public static let defaults: [WebSearch] = [
        WebSearch(id: "ddg", keyword: "duck", title: "DuckDuckGo", url: "https://duckduckgo.com/?q={query}"),
        WebSearch(id: "google", keyword: "google", title: "Google", url: "https://www.google.com/search?q={query}"),
        WebSearch(id: "wiki", keyword: "wiki", title: "Wikipedia", url: "https://de.wikipedia.org/w/index.php?search={query}"),
        WebSearch(id: "amazon", keyword: "amazon", title: "Amazon", url: "https://www.amazon.de/s?k={query}"),
        WebSearch(id: "youtube", keyword: "youtube", title: "YouTube", url: "https://www.youtube.com/results?search_query={query}"),
        WebSearch(id: "maps", keyword: "maps", title: "Apple Maps", url: "https://maps.apple.com/?q={query}"),
    ]
}

public struct SystemCommandSetting: Codable, Sendable, Hashable {
    public var keyword: String
    public var enabled: Bool
    public var confirm: Bool

    public init(keyword: String, enabled: Bool = true, confirm: Bool = false) {
        self.keyword = keyword
        self.enabled = enabled
        self.confirm = confirm
    }

    enum CodingKeys: String, CodingKey { case keyword, enabled, confirm }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        keyword = try c.value(.keyword, "")
        enabled = try c.value(.enabled, true)
        confirm = try c.value(.confirm, false)
    }

    public static let defaults: [SystemCommand: SystemCommandSetting] = [
        .screensaver: .init(keyword: "screensaver"),
        .showTrash: .init(keyword: "trash"),
        .emptyTrash: .init(keyword: "emptytrash", confirm: true),
        .logout: .init(keyword: "logout", confirm: true),
        .sleep: .init(keyword: "sleep"),
        .sleepDisplays: .init(keyword: "sleepdisplays"),
        .lock: .init(keyword: "lock"),
        .restart: .init(keyword: "restart", confirm: true),
        .shutdown: .init(keyword: "shutdown", confirm: true),
        .hide: .init(keyword: "hide"),
        .quit: .init(keyword: "kill"),
        .forceQuit: .init(keyword: "kill-with-force", confirm: true),
        .quitAll: .init(keyword: "quitall", confirm: true),
        .volumeUp: .init(keyword: "volup"),
        .volumeDown: .init(keyword: "voldown"),
        .mute: .init(keyword: "mute"),
        .eject: .init(keyword: "eject", enabled: false),
        .ejectAll: .init(keyword: "ejectall", enabled: false),
    ]
}

extension SystemCommand: CodingKeyRepresentable {}

/// Anmeldung eines SSH-Zugangs (nur noch gelesen und geschrieben, ohne Wirkung: gibby speichert keine SSH-Passwörter).
public enum SSHAuth: String, Codable, Sendable, Hashable, CaseIterable { case key, password }

/// SSH-Zugang für die Kategorie Terminal.
public struct SSHHost: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var name: String
    public var host: String
    public var user: String?
    public var port: Int?
    public var enabled: Bool
    public var auth: SSHAuth = .key

    public init(id: String = UUID().uuidString, name: String, host: String, user: String? = nil, port: Int? = nil,
                enabled: Bool = true, auth: SSHAuth = .key) {
        self.id = id
        self.name = name
        self.host = host
        self.user = user
        self.port = port
        self.enabled = enabled
        self.auth = auth
    }

    enum CodingKeys: String, CodingKey { case id, name, host, user, port, enabled, auth }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        host = try c.value(.host, "")
        name = try c.value(.name, host)
        id = try c.value(.id, name)
        user = try c.decodeIfPresent(String.self, forKey: .user)
        port = try c.decodeIfPresent(Int.self, forKey: .port)
        enabled = try c.value(.enabled, true)
        auth = try c.value(.auth, .key)
    }

    /// `user@host:port`, leere Teile entfallen.
    public var address: String {
        let u = user.map { $0.isEmpty ? "" : $0 + "@" } ?? ""
        return u + host + (port.map { ":\($0)" } ?? "")
    }

    /// `ssh://user@host:port` für `open -b <terminal>`.
    public var url: String { "ssh://" + address }

    /// Geprüftes Ziel: Host (ohne IPv6-Klammern), Benutzer, Port. nil = ungültig (Zeichen, Option, Port).
    /// Kein `%`: prozentkodierte Optionen würden im ssh://-Pfad dekodiert.
    public var sshTarget: (host: String, login: String?, port: Int?)? {
        func only(_ s: String, _ chars: String) -> Bool {
            let set = CharacterSet(charactersIn: chars)
            return !s.isEmpty && !s.hasPrefix("-") && s.unicodeScalars.allSatisfy(set.contains)
        }
        let alnum = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789"
        var h = host.trimmingCharacters(in: .whitespaces)
        if h.hasPrefix("["), h.hasSuffix("]") { h = String(h.dropFirst().dropLast()) }   // IPv6
        let u = user?.trimmingCharacters(in: .whitespaces)
        let login = u?.isEmpty == false ? u : nil
        guard only(h, alnum + ".-:"), login.map({ only($0, alnum + "._-") }) ?? true,
              port.map({ (1...65535).contains($0) }) ?? true else { return nil }
        return (h, login, port)
    }

    /// Befehlszeile für das Terminal: `ssh [-p port] [user@]host`, jedes Argument shell-sicher. Keine weiteren Optionen
    /// (Host-Key-Prüfung bleibt wie in der ssh-Konfiguration). nil = ungültiger Host.
    public var sshCommandLine: String? {
        guard let t = sshTarget else { return nil }
        let args = ["ssh"] + (t.port.map { ["-p", String($0)] } ?? []) + [(t.login.map { $0 + "@" } ?? "") + t.host]
        return args.map(Self.shellQuoted).joined(separator: " ")
    }

    /// Unverändert, wenn nur unkritische Zeichen, sonst in Einfachquotes.
    public static func shellQuoted(_ s: String) -> String {
        let safe = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789@%+=:,./_-")
        if !s.isEmpty, s.unicodeScalars.allSatisfy(safe.contains) { return s }
        return "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Freie Eingabe `[user@]host[:port]` (z. B. `root@example.com`, `example.com:2222`) als Zugang ohne Eintrag.
    /// Nur sichere Zeichen; nil bei allem anderen.
    public static func adHoc(_ text: String) -> SSHHost? {
        let t = text.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty, t.count <= 253, !t.contains(" ") else { return nil }
        var rest = Substring(t)
        var user: String?
        if let at = rest.lastIndex(of: "@") {
            user = String(rest[..<at])
            rest = rest[rest.index(after: at)...]
        }
        var port: Int?
        if let colon = rest.lastIndex(of: ":") {
            guard let p = Int(rest[rest.index(after: colon)...]), (1...65535).contains(p) else { return nil }
            port = p
            rest = rest[..<colon]
        }
        let host = String(rest)
        let hostChars = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-")
        let userChars = hostChars.union(CharacterSet(charactersIn: "_"))
        guard !host.isEmpty, !host.hasPrefix("-"), !host.hasPrefix("."),
              host.unicodeScalars.allSatisfy(hostChars.contains),
              host.contains(".") || host == "localhost" || host.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" })
        else { return nil }
        if let u = user {
            guard !u.isEmpty, !u.hasPrefix("-"), u.unicodeScalars.allSatisfy(userChars.contains) else { return nil }
        }
        return SSHHost(id: "adhoc:" + t, name: t, host: host, user: user, port: port)
    }
}

/// Ausschlüsse: Apps (Bundle-IDs), Pfad-Präfixe (`~` erlaubt), zusätzliche App-Ordner.
/// gibby selbst (`local.gibby`) steht standardmäßig sichtbar in `apps` und ist entfernbar.
public struct Exclusions: Codable, Sendable, Hashable {
    public static let defaultApps = ["local.gibby"]

    public var apps: [String] = Exclusions.defaultApps
    public var paths: [String] = []
    public var extraAppFolders: [String] = []

    public init(apps: [String] = Exclusions.defaultApps, paths: [String] = [], extraAppFolders: [String] = []) {
        self.apps = apps
        self.paths = paths
        self.extraAppFolders = extraAppFolders
    }

    enum CodingKeys: String, CodingKey { case apps, paths, extraAppFolders }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        apps = try c.value(.apps, Exclusions.defaultApps)
        paths = try c.value(.paths, [])
        extraAppFolders = try c.value(.extraAppFolders, [])
    }

    /// Pfade mit aufgelöster Tilde, ohne abschließenden Schrägstrich.
    var expandedPaths: [String] {
        paths.map { ($0 as NSString).expandingTildeInPath }.map { ($0 as NSString).standardizingPath }.filter { !$0.isEmpty && $0 != "/" }
    }

    /// Liegt `path` in einem ausgeschlossenen Ordner (oder ist es selbst)?
    public func excludes(path: String) -> Bool {
        let p = (path as NSString).standardizingPath
        return expandedPaths.contains { p == $0 || p.hasPrefix($0 + "/") }
    }
}

/// Gelerntes: `retentionDays` und `maxSizeMB` wirken beim Laden und Speichern von `knowledge.json` (0 = ohne Grenze).
public struct LearningConfig: Codable, Sendable, Hashable {
    public var enabled = true
    public var retentionDays = 180
    public var maxSizeMB = 50
    /// Leeres Suchfeld zeigt die meistgenutzten Treffer (nur mit `enabled`).
    public var suggestWhenEmpty = false
    /// Anzahl dieser Vorschläge, wirksam 1...20.
    public var suggestionCount = 5
    /// Suchverlauf: ausgeführte Eingaben, Pfeil hoch blättert (nur mit `enabled`).
    public var searchHistory = true

    public init(enabled: Bool = true, retentionDays: Int = 180, maxSizeMB: Int = 50,
                suggestWhenEmpty: Bool = false, suggestionCount: Int = 5, searchHistory: Bool = true) {
        self.enabled = enabled
        self.retentionDays = retentionDays
        self.maxSizeMB = maxSizeMB
        self.suggestWhenEmpty = suggestWhenEmpty
        self.suggestionCount = suggestionCount
        self.searchHistory = searchHistory
    }

    enum CodingKeys: String, CodingKey { case enabled, retentionDays, maxSizeMB, suggestWhenEmpty, suggestionCount, searchHistory }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = LearningConfig()
        enabled = try c.value(.enabled, d.enabled)
        retentionDays = try c.value(.retentionDays, d.retentionDays)
        maxSizeMB = try c.value(.maxSizeMB, d.maxSizeMB)
        suggestWhenEmpty = try c.value(.suggestWhenEmpty, d.suggestWhenEmpty)
        suggestionCount = try c.value(.suggestionCount, d.suggestionCount)
        searchHistory = try c.value(.searchHistory, d.searchHistory)
    }
}

public struct CalculatorConfig: Codable, Sendable, Hashable {
    public var enabled = true
    public var advancedKeyword = "="

    public init() {}

    enum CodingKeys: String, CodingKey { case enabled, advancedKeyword }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.value(.enabled, true)
        advancedKeyword = try c.value(.advancedKeyword, "=")
    }
}

extension KeyedDecodingContainer {
    /// Fehlt der Schlüssel: `fallback`. Falscher Typ: Fehler, beim Lesen von `config.json` (`ConfigDecoding`) stattdessen
    /// `fallback` und der Pfad des Felds wird vermerkt.
    func value<T: Decodable>(_ key: Key, _ fallback: T) throws -> T {
        guard let issues = ConfigDecoding.issues else { return try decodeIfPresent(T.self, forKey: key) ?? fallback }
        do {
            return try decodeIfPresent(T.self, forKey: key) ?? fallback
        } catch {
            issues.add((codingPath + [key]).map(\.stringValue).joined(separator: "."))
            return fallback
        }
    }
}

/// Tolerantes Lesen von `config.json`: ein Feld mit falschem Typ setzt nur dieses Feld zurück, nicht die ganze Config.
enum ConfigDecoding {
    @TaskLocal static var issues: Issues?

    /// Zurückgesetzte Felder eines Dekodier-Laufs (ein Thread).
    final class Issues: @unchecked Sendable {
        private(set) var fields: [String] = []
        func add(_ field: String) { fields.append(field) }
    }

    /// nil: kein JSON-Objekt. `reset`: Pfade der Felder, die den Standard bekamen.
    static func decode(_ data: Data) -> (config: GibbyConfig, reset: [String])? {
        let issues = Issues()
        guard let c = try? $issues.withValue(issues, operation: { try JSONDecoder().decode(GibbyConfig.self, from: data) }) else {
            return nil
        }
        return (c, issues.fields)
    }
}

/// Hält die Config im Speicher und schreibt jede Änderung sofort atomar nach `config.json`.
public final class ConfigStore: @unchecked Sendable {
    public static let didChange = Notification.Name("GibbyConfigDidChange")
    public static let shared = ConfigStore(directory: EngineConfig.default.dataDirectory)

    public let url: URL
    private let lock = NSLock()
    private var current: GibbyConfig
    /// Zuletzt gelesener oder selbst geschriebener Inhalt von `config.json`; gleicher Inhalt = keine externe Änderung.
    private var known: Data?
    private var watcher: FileWatcher?
    /// Beim Lesen zurückgesetzte Felder ([] = ganze Datei), nil = nichts. Die Datei liegt dann als `config.json.bak` daneben.
    private var resetFields: [String]?
    /// Fehler beim letzten Speichern, nil nach Erfolg.
    private var saveError: String?
    /// Zählt eigene Speichervorgänge (Schutz gegen veraltete Reloads).
    private var saves = 0

    /// Lädt `config.json` und mischt `websearches.json` (lokale Liste) aus demselben Ordner dazu.
    /// Änderungen von außen (Editor, auch atomar ersetzt) werden neu geladen und posten `GibbyConfigDidChange`.
    public init(directory: URL) {
        PrivateFile.secureDataDirectory(directory)
        url = directory.appendingPathComponent("config.json")
        known = try? Data(contentsOf: url)
        (current, resetFields) = Self.load(from: url)
        Self.mergeLocal(directory, into: &current)
        watcher = FileWatcher(file: url) { [weak self] in self?.reloadIfChanged() }
    }

    /// Externe Änderung übernehmen. Kaputtes JSON (z. B. halb gespeichert) lässt die aktuelle Config stehen.
    /// Speichert `update` zwischen Lesen und Übernehmen (`saves` geändert), sind die gelesenen Bytes veraltet: verwerfen,
    /// sonst überschriebe ein älterer Stand die eigene Änderung. Gelesen wird außerhalb des Locks (blockiert `config` nicht).
    private func reloadIfChanged() {
        lock.lock()
        let before = saves
        lock.unlock()
        guard let data = try? Data(contentsOf: url) else { return }
        lock.lock()
        guard saves == before, data != known, let decoded = ConfigDecoding.decode(data) else { lock.unlock(); return }
        var c = decoded.config
        Self.mergeLocal(url.deletingLastPathComponent(), into: &c)
        known = data
        if !decoded.reset.isEmpty {
            Self.backup(url)
            resetFields = decoded.reset
        }
        let changed = c != current || !decoded.reset.isEmpty
        current = c
        lock.unlock()
        // Externe Änderung: auf dem Main-Thread posten (Beobachter sind meist UI)
        if changed { DispatchQueue.main.async { NotificationCenter.default.post(name: Self.didChange, object: self) } }
    }

    static func mergeLocal(_ directory: URL, into config: inout GibbyConfig) {
        let local = directory.appendingPathComponent("websearches.json")
        if let data = try? Data(contentsOf: local), let extra = try? JSONDecoder().decode([WebSearch].self, from: data) {
            merge(extra, into: &config)
        }
    }

    /// Für den Kern: gemeinsamer Store, wenn der Ordner der Standardordner ist, sonst ein eigener.
    static func forDirectory(_ directory: URL) -> ConfigStore {
        directory.standardizedFileURL == EngineConfig.default.dataDirectory.standardizedFileURL
            ? shared : ConfigStore(directory: directory)
    }

    public var config: GibbyConfig {
        lock.lock(); defer { lock.unlock() }
        return current
    }

    /// Meldungen für die Statuszeile: zurückgesetzte Felder (mit Sicherung) und Schreibfehler.
    public var problems: [String] {
        lock.lock(); defer { lock.unlock() }
        var out: [String] = []
        if let r = resetFields {
            out.append(r.isEmpty ? L10n.t("config.resetAll") : L10n.t("config.reset", ["fields": r.joined(separator: ", ")]))
        }
        if let e = saveError { out.append(L10n.t("config.saveFailed", ["error": e])) }
        return out
    }

    /// Ändert, speichert sofort atomar und postet `GibbyConfigDidChange`.
    public func update(_ change: (inout GibbyConfig) -> Void) {
        lock.lock()
        change(&current)
        saves += 1
        do {
            known = try Self.save(current, to: url)
            saveError = nil
            resetFields = nil   // Datei ist wieder gültig, die Sicherung bleibt
        } catch {
            saveError = error.localizedDescription
        }
        lock.unlock()
        NotificationCenter.default.post(name: Self.didChange, object: self)
    }

    /// Kaputte Datei oder Felder mit falschem Typ: Sicherung nach `config.json.bak`, betroffene Felder im Standard.
    /// `reset`: nil = alles gelesen, [] = ganze Datei unlesbar, sonst die Pfade der zurückgesetzten Felder.
    static func load(from url: URL) -> (config: GibbyConfig, reset: [String]?) {
        guard let data = try? Data(contentsOf: url) else { return (GibbyConfig(), nil) }
        let decoded = ConfigDecoding.decode(data)
        if let decoded, decoded.reset.isEmpty { return (decoded.config, nil) }
        backup(url)
        return (decoded?.config ?? GibbyConfig(), decoded?.reset ?? [])
    }

    /// Kopiert `config.json` nach `config.json.bak` (ersetzt eine ältere Sicherung).
    static func backup(_ url: URL) {
        let bak = url.appendingPathExtension("bak")
        try? FileManager.default.removeItem(at: bak)
        if let data = try? Data(contentsOf: url) { try? PrivateFile.write(data, to: bak) }
    }

    /// Schreibt atomar, gibt die geschriebenen Bytes zurück.
    @discardableResult
    static func save(_ config: GibbyConfig, to url: URL) throws -> Data {
        try PrivateFile.ensureDirectory(url.deletingLastPathComponent())
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try enc.encode(config)
        try PrivateFile.write(data, to: url)
        return data
    }

    /// Fügt nur Einträge hinzu, deren ID und Keyword noch nicht vorkommen.
    static func merge(_ extra: [WebSearch], into config: inout GibbyConfig) {
        var ids = Set(config.webSearches.map(\.id))
        var keywords = Set(config.webSearches.map { $0.keyword.lowercased() })
        for w in extra where !w.keyword.isEmpty && !ids.contains(w.id) && !keywords.contains(w.keyword.lowercased()) {
            config.webSearches.append(w)
            ids.insert(w.id)
            keywords.insert(w.keyword.lowercased())
        }
    }
}
