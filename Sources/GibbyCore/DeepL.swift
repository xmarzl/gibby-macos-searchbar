import Foundation
import Security

/// DeepL über die offizielle REST-API (`POST /v2/translate`). Der eingegebene Text und die Zielsprache gehen an DeepL,
/// darum ist die Funktion aus, bis der Nutzer sie einschaltet. Der API-Schlüssel liegt nur im Schlüsselbund
/// (`SecretStore`), nie in `config.json`, Logs, Argumenten oder der Umgebung. Eingaben werden nie protokolliert.
public enum DeepL {
    public static let id = "deepl"
    public static let title = "DeepL"
    public static let freeHost = "https://api-free.deepl.com"
    public static let proHost = "https://api.deepl.com"
    /// Keychain-Dienst des Schlüssels (generisches Passwort).
    public static let keychainService = "gibby.deepl"
    public static let defaultTarget = "DE"
    /// Längere Texte gehen nicht an DeepL.
    public static let maxLength = 5000
    /// Zeitbudget je Anfrage.
    public static let timeout: TimeInterval = 8

    /// Zielsprachen der API (`target_lang`).
    public static let targets = [
        "AR", "BG", "CS", "DA", "DE", "EL", "EN-GB", "EN-US", "ES", "ET", "FI", "FR", "HU", "ID", "IT", "JA", "KO", "LT", "LV",
        "NB", "NL", "PL", "PT-BR", "PT-PT", "RO", "RU", "SK", "SL", "SV", "TR", "UK", "ZH-HANS", "ZH-HANT",
    ]
    /// Kurzcodes ohne Variante: die Variante, die DeepL ohne Angabe nimmt.
    static let aliases = ["en": "EN-US", "pt": "PT-PT", "zh": "ZH-HANS"]

    /// Zielsprache zu einem Code (`en`, `de`, `en-gb`, `pt-br`, `zh-hant`), nil wenn DeepL ihn nicht kennt.
    public static func target(for code: String) -> String? {
        let c = code.lowercased()
        if let a = aliases[c] { return a }
        return targets.first { $0.lowercased() == c }
    }

    /// `en: guten Tag` -> („guten Tag“, EN-US). Nur bekannte Codes mit Doppelpunkt am Anfang schalten um, sonst bleibt
    /// der ganze Text und die Standard-Zielsprache.
    public static func parse(_ rest: String, defaultTarget: String) -> (text: String, target: String) {
        let fallback = target(for: defaultTarget) ?? Self.defaultTarget
        let t = rest.trimmingCharacters(in: .whitespaces)
        guard let colon = t.firstIndex(of: ":") else { return (t, fallback) }
        let code = String(t[..<colon])
        let shape = code.count <= 7 && code.split(separator: "-", omittingEmptySubsequences: false).allSatisfy {
            !$0.isEmpty && $0.allSatisfy { $0.isASCII && $0.isLetter }
        }
        guard shape, let target = target(for: code) else { return (t, fallback) }
        return (t[t.index(after: colon)...].trimmingCharacters(in: .whitespaces), target)
    }

    /// Name der Zielsprache in der Sprache `language` (Systemnamen, z. B. „Englisch (Vereinigtes Königreich)“).
    public static func languageName(_ code: String, language: String) -> String {
        let parts = code.split(separator: "-").map(String.init)
        let tag = ([parts[0].lowercased()] + parts.dropFirst().map { $0.count == 4 ? $0.capitalized : $0.uppercased() })
            .joined(separator: "-")
        return Locale(identifier: language).localizedString(forIdentifier: tag) ?? code
    }

    /// Server je Schlüssel: Endung `:fx` = Free-API, sonst Pro.
    public static func host(forKey key: String) -> String { key.hasSuffix(":fx") ? freeHost : proHost }

    /// Anfrage mit Header `Authorization: DeepL-Auth-Key <key>` und JSON-Body (`text`, `target_lang`, optional
    /// `source_lang`). Ohne `source` erkennt DeepL die Quellsprache selbst.
    public static func request(text: String, target: String, source: String? = nil, key: String) -> URLRequest {
        var r = URLRequest(url: URL(string: host(forKey: key) + "/v2/translate")!, cachePolicy: .reloadIgnoringLocalCacheData,
                           timeoutInterval: timeout)
        r.httpMethod = "POST"
        r.setValue("DeepL-Auth-Key " + key, forHTTPHeaderField: "Authorization")
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var body: [String: Any] = ["text": [text], "target_lang": target]
        if let source { body["source_lang"] = source }
        r.httpBody = try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        r.httpShouldHandleCookies = false
        return r
    }

    /// HTTP-Status und Antwort -> Ergebnis. 403 Schlüssel ungültig, 456 Kontingent erschöpft, 429 zu viele Anfragen.
    public static func answer(status: Int, body: Data, target: String) -> Result<TranslationAnswer, TranslationError> {
        switch status {
        case 200:
            guard let root = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any],
                  let first = (root["translations"] as? [[String: Any]])?.first, let text = first["text"] as? String
            else { return .failure(.invalidResponse) }
            let source = (first["detected_source_language"] as? String)?.uppercased() ?? "?"
            return .success(.text(text, source: source, target: target))
        case 401, 403: return .failure(.invalidKey)
        case 456: return .failure(.quota)
        case 429: return .failure(.rateLimited)
        default: return .failure(.server(status))
        }
    }

    /// Untertitel der Ergebniszeile: „DeepL, DE→EN-US“.
    public static func subtitle(source: String, target: String) -> String { "\(title), \(source)→\(target)" }

    /// Schlüssel bereinigt: ohne Rand-Leerraum, nicht leer, ohne Leer- und Steuerzeichen, höchstens 200 Zeichen.
    public static func cleanKey(_ raw: String) -> String? {
        let k = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !k.isEmpty, k.count <= 200,
              !k.unicodeScalars.contains(where: { CharacterSet.whitespacesAndNewlines.contains($0) || CharacterSet.controlCharacters.contains($0) })
        else { return nil }
        return k
    }
}

/// HTTP-Aufruf: Anfrage, Abbruch -> Status und Body. Für Tests austauschbar (kein Netz).
public typealias HTTPTransport = @Sendable (URLRequest, @escaping @Sendable () -> Bool) -> Result<(status: Int, body: Data), TranslationError>

/// DeepL als `TranslationProvider`. Schlüssel je Aufruf aus `keys` (nie zwischengespeichert), Netz über `transport`.
public struct DeepLProvider: TranslationProvider {
    public let id = DeepL.id
    public let title = DeepL.title
    let keys: SecretStore
    let transport: HTTPTransport

    public init(keys: SecretStore, transport: @escaping HTTPTransport = URLSessionTransport.send) {
        self.keys = keys
        self.transport = transport
    }

    public func translate(_ text: String, target: String, isCancelled: @escaping @Sendable () -> Bool) -> Result<TranslationAnswer, TranslationError> {
        guard let key = keys.read().flatMap(DeepL.cleanKey) else { return .failure(.noKey) }
        guard text.count <= DeepL.maxLength else { return .failure(.tooLong) }
        let request = DeepL.request(text: text, target: target, key: key)
        return transport(request, isCancelled).flatMap { DeepL.answer(status: $0.status, body: $0.body, target: target) }
    }
}

/// Echter HTTP-Aufruf: flüchtige Sitzung (kein Cache, keine Cookies, kein Speicher auf Platte), Zeitbudget aus der
/// Anfrage, bricht ab, sobald `isCancelled` true liefert. Höchstens 1 MB Antwort.
public enum URLSessionTransport {
    static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.urlCache = nil
        c.httpCookieStorage = nil
        c.httpShouldSetCookies = false
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        c.timeoutIntervalForRequest = DeepL.timeout
        c.timeoutIntervalForResource = DeepL.timeout
        return URLSession(configuration: c)
    }()

    public static func send(_ request: URLRequest, _ isCancelled: @escaping @Sendable () -> Bool) -> Result<(status: Int, body: Data), TranslationError> {
        let done = DispatchSemaphore(value: 0)
        final class Box: @unchecked Sendable { var result: Result<(status: Int, body: Data), TranslationError> = .failure(.network) }
        let box = Box()
        let task = session.dataTask(with: request) { data, response, error in
            if error == nil, let http = response as? HTTPURLResponse, let data, data.count <= 1 << 20 {
                box.result = .success((http.statusCode, data))
            }
            done.signal()
        }
        task.resume()
        let deadline = Date().addingTimeInterval(request.timeoutInterval + 1)
        while done.wait(timeout: .now() + 0.05) == .timedOut {
            if isCancelled() || Date() >= deadline {
                task.cancel()
                done.wait()
                return .failure(.network)
            }
        }
        return box.result
    }
}

// MARK: Geheimnisse

/// Speicher für ein einzelnes Geheimnis (API-Schlüssel). Für Tests austauschbar.
public protocol SecretStore: Sendable {
    func read() -> String?
    @discardableResult func write(_ secret: String) -> Bool
    @discardableResult func remove() -> Bool
    /// Eintrag vorhanden, ohne das Geheimnis zu lesen.
    var exists: Bool { get }
}

/// Generisches Passwort im Schlüsselbund. Nur von gibby angelegt (Standard-Zugriffsliste: nur die anlegende App),
/// erkennbar an Kennung und Beschriftung; Einträge ohne diese Merkmale werden beim Lesen verworfen. Lesen fragt nie
/// nach (keine Systemdialoge). `service` nur für Tests ändern, nie den echten Dienst im Test.
public struct KeychainSecretStore: SecretStore {
    public static let deepl = KeychainSecretStore(service: DeepL.keychainService)
    static let account = "api-key"
    static let label = "gibby API key"
    /// Kennung 'gbby' als FourCC.
    static let creator: UInt32 = 0x6762_6279

    public let service: String

    public init(service: String) { self.service = service }

    private var base: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: Self.account]
    }

    public func read() -> String? {
        var q = base
        q[kSecReturnData as String] = true
        q[kSecReturnAttributes as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        q[kSecUseAuthenticationUI as String] = kSecUseAuthenticationUISkip
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? [String: Any],
              Self.isOwn(d), let data = d[kSecValueData as String] as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Von gibby angelegt: Kennung und Beschriftung stimmen.
    static func isOwn(_ attributes: [String: Any]) -> Bool {
        (attributes[kSecAttrCreator as String] as? NSNumber)?.uint32Value == creator && attributes[kSecAttrLabel as String] as? String == label
    }

    @discardableResult
    public func write(_ secret: String) -> Bool {
        remove()
        var q = base
        q[kSecValueData as String] = Data(secret.utf8)
        q[kSecAttrLabel as String] = Self.label
        q[kSecAttrCreator as String] = NSNumber(value: Self.creator)
        q[kSecAttrSynchronizable as String] = false
        return SecItemAdd(q as CFDictionary, nil) == errSecSuccess
    }

    @discardableResult
    public func remove() -> Bool {
        let s = SecItemDelete(base as CFDictionary)
        return s == errSecSuccess || s == errSecItemNotFound
    }

    public var exists: Bool {
        var q = base
        q[kSecReturnAttributes as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        q[kSecUseAuthenticationUI as String] = kSecUseAuthenticationUISkip
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? [String: Any] else { return false }
        return Self.isOwn(d)
    }
}
