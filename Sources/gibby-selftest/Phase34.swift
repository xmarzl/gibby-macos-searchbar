import Foundation
import GibbyCore
import os
import Security

// Selbsttests Phase 34 (P54): Übersetzung. Abschnitte nach Wortart als Trefferzeilen, Workflow-Ausgabe „Abschnitte
// (JSON)“, DeepL (Anfrage, Fehler, Sprachpräfix, Standard aus), Schlüsselablage über austauschbaren Speicher,
// Ausschluss von Passwort-Eingaben, Einstellungsseite. Nur Fakes: kein Netz, kein echter Schlüssel, nie `gibby.deepl`.

@MainActor func runCorePhase34() {
    print("== core (Phase 34)")
    runSectionRows()
    runSectionParser()
    runWorkflowSections()
    runDeepLRequest()
    runDeepLErrors()
    runDeepLConfig()
    runSecretStores()
    runTranslationEngine()
    runTranslationExclusions()
    runTranslationActions()
    runTranslationSources()
}

/// Geheimnis nur im Speicher (Test-Ersatz für den Schlüsselbund).
final class MemorySecretStore: SecretStore, @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock<String?>(initialState: nil)
    let reads = OSAllocatedUnfairLock(initialState: 0)
    init(_ secret: String? = nil) { lock.withLock { $0 = secret } }
    func read() -> String? { reads.withLock { $0 += 1 }; return lock.withLock { $0 } }
    func write(_ secret: String) -> Bool { lock.withLock { $0 = secret }; return true }
    func remove() -> Bool { lock.withLock { $0 = nil }; return true }
    var exists: Bool { lock.withLock { $0 != nil } }
}

/// Fake-Dienst: zählt Aufrufe, merkt Thread und Ziel, Antwort je Text; `block` wartet bis zum Abbruch.
final class FakeTranslator: TranslationProvider, @unchecked Sendable {
    let id: String
    let title: String
    let calls = OSAllocatedUnfairLock<[String]>(initialState: [])
    let targets = OSAllocatedUnfairLock<[String]>(initialState: [])
    let onMain = OSAllocatedUnfairLock(initialState: false)
    let cancelled = OSAllocatedUnfairLock(initialState: false)
    let answer: @Sendable (String, String) -> Result<TranslationAnswer, TranslationError>

    init(id: String = DeepL.id, title: String = DeepL.title,
         answer: @escaping @Sendable (String, String) -> Result<TranslationAnswer, TranslationError>) {
        self.id = id
        self.title = title
        self.answer = answer
    }

    func translate(_ text: String, target: String, isCancelled: @escaping @Sendable () -> Bool) -> Result<TranslationAnswer, TranslationError> {
        calls.withLock { $0.append(text) }
        targets.withLock { $0.append(target) }
        if Thread.isMainThread { onMain.withLock { $0 = true } }
        if text == "block" {
            let end = Date().addingTimeInterval(3)
            while !isCancelled(), Date() < end { usleep(10_000) }
            cancelled.withLock { $0 = isCancelled() }
            return .failure(.network)
        }
        return answer(text, target)
    }
}

private let leo: [TranslationSection] = [
    TranslationSection(title: "Verben", items: ["jump", "bounce", "leap", "skip"]),
    TranslationSection(title: "Substantive", items: ["jump", "leap"]),
    TranslationSection(title: "Adjektive", items: ["jumpy"]),
]

/// Zeilen: Titel = Einträge kommagetrennt, Untertitel = Gruppenname, Reihenfolge des Dienstes, Obergrenze.
@MainActor private func runSectionRows() {
    let rows = Translation.sectionRows(leo, url: "https://example.org/w", idPrefix: "t", limit: 9)
    check(rows.map(\.title) == ["jump, bounce, leap, skip", "jump, leap", "jumpy"] && rows.map(\.subtitle) == ["Verben", "Substantive", "Adjektive"],
          "p34: je Wortart eine Zeile, Titel kommagetrennt, Untertitel = Gruppe, Reihenfolge des Dienstes")
    check(rows.allSatisfy { $0.kind == .translation } && Set(rows.map(\.id)).count == 3
          && rows.first?.action == .translation(TranslationRow(items: ["jump", "bounce", "leap", "skip"], url: "https://example.org/w")),
          "p34: Zeile trägt alle Einträge und die Seite für die Aktionsliste")
    let many = (0..<15).map { TranslationSection(title: "G\($0)", items: ["w\($0)"]) }
    check(Translation.sectionRows(many, url: nil, idPrefix: "t", limit: 4).count == 4 && Translation.maxRows == 10,
          "p34: Obergrenze je Aufruf (Zeilen der Leiste, höchstens 10 je Dienst)")
    check(TranslationRow(items: ["a"], url: nil).text == "a" && TranslationRow(items: [], url: nil).text.isEmpty, "p34: Zeilentext ohne Rand-Komma")
}

/// JSON der Workflow-Ausgabe: gültig, ungültig, zu groß, zu viele, leer.
@MainActor private func runSectionParser() {
    let ok = TranslationSection.parse(#"{"sections":[{"title":"Verben","items":["jump"," bounce ","","jump"]},{"title":"Leer","items":[]}],"url":"https://example.org/x"}"#)
    if case .success(let r) = ok {
        check(r.sections == [TranslationSection(title: "Verben", items: ["jump", "bounce"])] && r.url == "https://example.org/x",
              "p34: gültig, Leerraum entfernt, Doppelte und leere Einträge und Abschnitte entfallen")
    } else { check(false, "p34: gültiges JSON gelesen") }
    func failure(_ s: String) -> TranslationSection.ParseError? {
        if case .failure(let e) = TranslationSection.parse(s) { return e }
        return nil
    }
    check(failure("kein json") == .invalid && failure("[]") == .invalid && failure(#"{"items":[]}"#) == .invalid
          && failure(#"{"sections":[{"title":"A","items":[1]}]}"#) == .invalid && failure(#"{"sections":[{"items":["a"]}]}"#) == .invalid
          && failure(#"{"sections":"x"}"#) == .invalid, "p34: ungültig (kein JSON, falscher Typ, Feld fehlt)")
    let big = #"{"sections":[{"title":"A","items":[""# + String(repeating: "x", count: 70_000) + #""]}]}"#
    check(failure(big) == .tooLarge, "p34: über 64 KB abgelehnt")
    let sections21 = "{\"sections\":[" + (0..<21).map { "{\"title\":\"S\($0)\",\"items\":[\"a\"]}" }.joined(separator: ",") + "]}"
    let sections20 = "{\"sections\":[" + (0..<20).map { "{\"title\":\"S\($0)\",\"items\":[\"a\"]}" }.joined(separator: ",") + "]}"
    check(failure(sections21) == .tooManySections && failure(sections20) == nil, "p34: mehr als 20 Abschnitte abgelehnt, 20 erlaubt")
    let items51 = "{\"sections\":[{\"title\":\"A\",\"items\":[" + (0..<51).map { "\"w\($0)\"" }.joined(separator: ",") + "]}]}"
    let items50 = "{\"sections\":[{\"title\":\"A\",\"items\":[" + (0..<50).map { "\"w\($0)\"" }.joined(separator: ",") + "]}]}"
    check(failure(items51) == .tooManyItems && failure(items50) == nil, "p34: mehr als 50 Einträge abgelehnt, 50 erlaubt")
    if case .success(let r) = TranslationSection.parse(#"{"sections":[],"url":"javascript:alert(1)"}"#) {
        check(r.sections.isEmpty && r.url == nil, "p34: leer erlaubt, URL nur http(s)")
    } else { check(false, "p34: leere Abschnitte gelesen") }
    let msgs = [TranslationSection.ParseError.invalid, .tooLarge, .tooManySections, .tooManyItems].map(\.message)
    check(Set(msgs).count == 4 && msgs[1].contains("64") && msgs[2].contains("20") && msgs[3].contains("50"),
          "p34: klare Meldung je Fehler (\(msgs))")
}

/// Ausgabe „Abschnitte (JSON)“: Zeilen nach dem Lauf, Fehler als Zeile, Datenstruktur abwärtskompatibel.
@MainActor private func runWorkflowSections() {
    let (e, dir) = engine { _ in }
    let w = Workflow(id: "leo", name: "Leo", keyword: "leo", argument: .required, output: .sections, script: "echo\n")
    e.workflows.save(w)
    let json = #"{"sections":[{"title":"Verben","items":["jump","bounce","leap","skip"]},{"title":"Substantive","items":["jump"]}]}"#
    e.cacheWorkflowList(w, query: "springen", run: WorkflowRun(status: .ok, output: json, error: "", exitCode: 0))
    let rows = e.search("leo springen", limit: 9).map(\.item)
    check(rows.map(\.title) == ["jump, bounce, leap, skip", "jump"] && rows.map(\.subtitle) == ["Verben", "Substantive"]
          && rows.first.map { if case .translation = $0.action { true } else { false } } == true,
          "p34: Workflow-Abschnitte als Trefferzeilen (\(rows.map(\.title)))")
    e.cacheWorkflowList(w, query: "kaputt", run: WorkflowRun(status: .ok, output: "kein json", error: "", exitCode: 0))
    let bad = e.search("leo kaputt", limit: 9).map(\.item)
    check(bad.count == 1 && bad[0].subtitle == "Leo: " + TranslationSection.ParseError.invalid.message, "p34: ungültige Ausgabe -> klare Meldung")
    e.cacheWorkflowList(w, query: "leer", run: WorkflowRun(status: .ok, output: #"{"sections":[]}"#, error: "", exitCode: 0))
    check(e.search("leo leer", limit: 9).map(\.item.title) == [L10n.t("item.workflow.empty")], "p34: leere Abschnitte -> „Keine Einträge“")
    check(WorkflowOutput.sections.showsRows && WorkflowOutput.list.showsRows && !WorkflowOutput.paste.showsRows
          && !w.snippetReady && !WorkflowOutput.itemTargets.contains(.sections), "p34: neue Ausgabeart, keine Folgeaktion, kein Snippet-Baustein")
    let enc = (try? JSONEncoder().encode(w)).map { String(decoding: $0, as: UTF8.self) } ?? ""
    let back = try? JSONDecoder().decode(Workflow.self, from: Data(enc.utf8))
    let old = try? JSONDecoder().decode(Workflow.self, from: Data(#"{"name":"A","language":"zsh","output":"list"}"#.utf8))
    check(enc.contains("\"output\":\"sections\"") && back?.output == .sections && old?.output == .list,
          "p34: Ausgabe sections gespeichert und gelesen, alte Workflows unverändert")
    try? FileManager.default.removeItem(at: dir)
}

/// URL je Schlüsselendung, Header, Body, Zielsprache-Präfix nur mit bekannten Codes.
@MainActor private func runDeepLRequest() {
    let free = DeepL.request(text: "guten Tag", target: "EN-US", key: "abc-123:fx")
    let pro = DeepL.request(text: "guten Tag", target: "EN-US", key: "abc-123")
    check(free.url?.absoluteString == "https://api-free.deepl.com/v2/translate" && pro.url?.absoluteString == "https://api.deepl.com/v2/translate",
          "p34: Schlüssel mit :fx -> api-free, sonst api.deepl.com, POST /v2/translate")
    check(free.httpMethod == "POST" && free.value(forHTTPHeaderField: "Authorization") == "DeepL-Auth-Key abc-123:fx"
          && free.value(forHTTPHeaderField: "Content-Type") == "application/json", "p34: Header Authorization DeepL-Auth-Key, JSON")
    let body = free.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
    check(body?["text"] as? [String] == ["guten Tag"] && body?["target_lang"] as? String == "EN-US" && body?["source_lang"] == nil
          && body?.count == 2, "p34: Body text[] und target_lang, Quellsprache automatisch")
    let withSource = DeepL.request(text: "x", target: "DE", source: "EN", key: "k").httpBody
        .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
    check(withSource?["source_lang"] as? String == "EN", "p34: optional source_lang")
    check(free.url?.query == nil && !(free.url?.absoluteString.contains("abc") ?? true), "p34: Schlüssel nie in der URL")

    let p = DeepL.parse
    check(p("en: guten Tag", "DE") == ("guten Tag", "EN-US") && p("EN-GB: Hallo", "DE") == ("Hallo", "EN-GB")
          && p("de:hello", "EN-US") == ("hello", "DE") && p("zh-hant: hi", "DE") == ("hi", "ZH-HANT") && p("pt: oi", "DE") == ("oi", "PT-PT"),
          "p34: Präfix en:, EN-GB:, de:, zh-hant:, pt: wählt die Zielsprache")
    check(p("guten Tag", "FR") == ("guten Tag", "FR") && p("xx: hallo", "DE") == ("xx: hallo", "DE")
          && p("Uhrzeit: 10", "DE") == ("Uhrzeit: 10", "DE") && p("re: hallo", "DE") == ("re: hallo", "DE")
          && p("a b: c", "DE") == ("a b: c", "DE") && p("hallo", "??") == ("hallo", "DE"),
          "p34: unbekannte Codes und normaler Text bleiben, Standard-Zielsprache (ungültig -> DE)")
    check(DeepL.target(for: "EN") == "EN-US" && DeepL.target(for: "nb") == "NB" && DeepL.target(for: "xx") == nil
          && DeepL.targets.contains("DE") && DeepL.targets.allSatisfy { DeepL.target(for: $0.lowercased()) == $0 },
          "p34: Sprachcodes nur aus der DeepL-Liste")
    check(DeepL.languageName("DE", language: "de") == "Deutsch" && DeepL.languageName("DE", language: "en") == "German",
          "p34: Zielsprachen mit Systemnamen")
    check(Translation.request(DeepL.id, "en: a", GibbyConfig()) == nil && Translation.request(DeepL.id, "a", GibbyConfig()) == nil
          && Translation.request(DeepL.id, "ab", GibbyConfig())?.target == "DE", "p34: erst ab 2 Zeichen (ohne Präfix)")
}

/// 403/401 ungültig, 456 Kontingent, 429 zu viele, Netz, Antwort lesen; Texte de und en.
@MainActor private func runDeepLErrors() {
    func a(_ s: Int, _ b: String = "") -> Result<TranslationAnswer, TranslationError> { DeepL.answer(status: s, body: Data(b.utf8), target: "EN-US") }
    check(a(403) == .failure(.invalidKey) && a(401) == .failure(.invalidKey) && a(456) == .failure(.quota)
          && a(429) == .failure(.rateLimited) && a(500) == .failure(.server(500)), "p34: 403/401, 456, 429, 500 zugeordnet")
    check(a(200, #"{"translations":[{"detected_source_language":"DE","text":"Good day"}]}"#) == .success(.text("Good day", source: "DE", target: "EN-US"))
          && a(200, "{}") == .failure(.invalidResponse), "p34: Antwort mit erkannter Quellsprache, sonst unerwartete Antwort")
    check(DeepL.subtitle(source: "DE", target: "EN-US") == "DeepL, DE→EN-US", "p34: Unterschrift „DeepL, Quelle→Ziel“")
    let keys = MemorySecretStore()
    let sent = OSAllocatedUnfairLock<[URLRequest]>(initialState: [])
    let offline: HTTPTransport = { r, _ in sent.withLock { $0.append(r) }; return .failure(.network) }
    let provider = DeepLProvider(keys: keys, transport: offline)
    check(provider.translate("hallo", target: "EN-US", isCancelled: { false }) == .failure(.noKey) && sent.withLock { $0.isEmpty },
          "p34: ohne Schlüssel kein Aufruf, Fehler „kein Schlüssel“")
    keys.write("k-1:fx")
    check(provider.translate("hallo", target: "EN-US", isCancelled: { false }) == .failure(.network)
          && sent.withLock { $0.first?.value(forHTTPHeaderField: "Authorization") } == "DeepL-Auth-Key k-1:fx",
          "p34: Netzfehler sichtbar, Schlüssel aus dem Speicher je Aufruf")
    let long = String(repeating: "a", count: DeepL.maxLength + 1)
    check(provider.translate(long, target: "DE", isCancelled: { false }) == .failure(.tooLong) && sent.withLock { $0.count } == 1,
          "p34: überlanger Text geht nicht raus")
    let ok = DeepLProvider(keys: keys) { _, _ in .success((200, Data(#"{"translations":[{"detected_source_language":"DE","text":"Hello"}]}"#.utf8))) }
    let quota = DeepLProvider(keys: keys) { _, _ in .success((456, Data())) }
    check(ok.translate("hallo", target: "EN-US", isCancelled: { false }) == .success(.text("Hello", source: "DE", target: "EN-US"))
          && quota.translate("hallo", target: "EN-US", isCancelled: { false }) == .failure(.quota), "p34: Transport-Fake: Erfolg und 456")
    let all: [TranslationError] = [.noKey, .invalidKey, .quota, .rateLimited, .network, .tooLong, .invalidResponse, .server(502)]
    for lang in ["de", "en"] {
        L10n.set(language: lang)
        let m = all.map { $0.message("DeepL") }
        check(Set(m).count == all.count && m.allSatisfy { $0.hasPrefix("DeepL") && !$0.contains("item.") } && m.last?.contains("502") == true,
              "p34: Fehlertexte \(lang) verständlich und verschieden")
    }
    L10n.set(language: "de")
    check(all.filter(\.needsSettings) == [.noKey, .invalidKey], "p34: nur Schlüsselfehler führen in die Einstellungen")
}

/// Standard aus, Keyword deepl, Zielsprache Deutsch; alte Config; Schlüssel nie in config.json.
@MainActor private func runDeepLConfig() {
    let d = GibbyConfig()
    check(!d.deepl.enabled && d.deepl.keyword == "deepl" && d.deepl.targetLanguage == "DE" && !d.isEnabled(feature: "deepl"),
          "p34: DeepL Standard aus, Keyword deepl, Zielsprache Deutsch")
    let old = try? JSONDecoder().decode(GibbyConfig.self, from: Data(#"{"dictionary":{"keyword":"wb","enabled":true}}"#.utf8))
    check(old?.deepl == DeepLConfig() && old?.dictionary.keyword == "wb", "p34: alte Config ohne Feld -> Standard, Wörterbuch bleibt")
    let odd = try? JSONDecoder().decode(GibbyConfig.self, from: Data(#"{"deepl":{"enabled":true,"targetLanguage":"KLINGON"}}"#.utf8))
    check(odd?.deepl.enabled == true && odd?.deepl.targetLanguage == "DE" && odd?.deepl.keyword == "deepl", "p34: unbekannte Zielsprache -> Deutsch")
    var t = d
    t.setEnabled(feature: "deepl", true)
    let enc = (try? JSONEncoder().encode(t)).map { String(decoding: $0, as: UTF8.self) } ?? ""
    check(t.deepl.enabled && enc.contains("\"deepl\"") && !enc.contains("\"key\"") && !enc.contains("apiKey") && !enc.contains("authKey"),
          "p34: Schalter deepl, config.json ohne Schlüsselfeld")
    let tile = FeatureInfo.overview(d, workflows: []).first { $0.id == "deepl" }
    check(tile?.enabled == false && tile?.settingsPage == "translation" && SettingsPage.all.map(\.id).contains("translation")
          && SettingsPage.all.map(\.id).contains("dictionary"), "p34: Kachel DeepL (aus) auf der Seite Übersetzung, alte Seiten-ID bleibt")
    check(SettingsPage.all.first { $0.id == "translation" }?.title == "Übersetzung", "p34: Seitentitel Übersetzung")
}

/// Schlüsselbund-Logik mit eigenem Test-Dienst (nie `gibby.deepl`): schreiben, lesen, nur eigene Einträge, entfernen.
@MainActor private func runSecretStores() {
    check(KeychainSecretStore.deepl.service == "gibby.deepl" && DeepL.keychainService == "gibby.deepl", "p34: Dienst gibby.deepl")
    check(DeepL.cleanKey("  abc:fx \n") == "abc:fx" && DeepL.cleanKey("") == nil && DeepL.cleanKey("a b") == nil
          && DeepL.cleanKey(String(repeating: "k", count: 201)) == nil, "p34: Schlüssel bereinigt, Leer- und Steuerzeichen abgelehnt")
    let service = "gibby.selftest.p54.\(UUID().uuidString)"
    let store = KeychainSecretStore(service: service)
    check(store.service != DeepL.keychainService, "p34: Test-Dienst, nie der echte Eintrag")
    defer { store.remove() }
    check(!store.exists && store.read() == nil, "p34: leer -> kein Schlüssel")
    let wrote = store.write("test-not-a-key:fx")
    check(wrote && store.exists && store.read() == "test-not-a-key:fx", "p34: schreiben und lesen (generisches Passwort)")
    check(store.write("second") && store.read() == "second", "p34: neuer Schlüssel ersetzt den alten")
    check(store.remove() && !store.exists && store.read() == nil && store.remove(), "p34: Schlüssel entfernen, zweimal harmlos")
    // Fremder Eintrag (ohne Kennung und Beschriftung von gibby) wird verworfen
    let foreign: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                  kSecAttrAccount as String: "api-key", kSecValueData as String: Data("fremd".utf8)]
    let added = SecItemAdd(foreign as CFDictionary, nil) == errSecSuccess
    check(added && store.read() == nil && !store.exists, "p34: fremder Eintrag wird nicht gelesen")
    check(store.write("eigen") && store.read() == "eigen", "p34: eigener Schlüssel ersetzt einen fremden Eintrag")
}

/// Engine: Debounce 400 ms, ab 2 Zeichen, nie auf dem Hauptthread, Abbruch, gleiche Anfrage aus dem Speicher, Fehlerzeilen.
@MainActor private func runTranslationEngine() {
    let fake = FakeTranslator { text, target in
        if text == "kein schlüssel" { return .failure(.noKey) }
        if text == "limit" { return .failure(.quota) }
        if text == "springen" { return .success(.sections(leo, url: "https://example.org/springen")) }
        return .success(.text("[\(target)] " + text, source: "DE", target: target))
    }
    let (off, offDir) = engine { _ in }
    off.translationProviders = [fake]
    check(off.route("deepl guten Tag") == .standard("deepl guten Tag"), "p34: Standard aus -> kein Keyword")
    let (plain, plainDir) = engine { $0.deepl.enabled = true }
    check(plain.route("deepl guten Tag") == .standard("deepl guten Tag"), "p34: ohne Dienst der App kein Keyword")
    let (e, dir) = engine { $0.deepl.enabled = true; $0.deepl.targetLanguage = "EN-GB" }
    e.translationProviders = [fake]
    check(e.route("deepl guten Tag") == .translate("deepl", "guten Tag") && e.route("DEEPL en: hi") == .translate("deepl", "en: hi")
          && e.route("deepl") == .standard("deepl"), "p34: Router: deepl <text> -> Übersetzung")
    check(e.search("deepl", limit: 9).first?.item.action == .autocomplete("deepl ") && e.keywordConflict("deepl", ignoring: nil) == "DeepL",
          "p34: deepl allein vervollständigt, Keyword belegt")

    func run(_ q: String, count: Int = 2) -> [[SearchResult]] {
        let u = Updates()
        _ = e.searchAsync(q, limit: 9) { u.add($0) }
        _ = waitFor { u.list.count >= count }
        return u.list
    }
    check(run("deepl g", count: 1).last?.isEmpty == true, "p34: unter 2 Zeichen keine Zeile")
    Thread.sleep(forTimeInterval: 0.5)
    check(fake.calls.withLock { $0 }.isEmpty, "p34: unter 2 Zeichen keine Anfrage")
    let start = Date()
    let u = run("deepl guten Tag")
    let elapsed = Date().timeIntervalSince(start)
    check(u.first?.map(\.item.id) == ["translate:deepl:loading"] && elapsed >= 0.38, "p34: erst „Übersetze …“, Debounce 400 ms (\(elapsed))")
    let hit = u.last?.first?.item
    check(hit?.title == "[EN-GB] guten Tag" && hit?.subtitle == "DeepL, DE→EN-GB" && hit?.action == .copyText("[EN-GB] guten Tag")
          && hit?.kind == .translation, "p34: Treffer: Übersetzung, „DeepL, DE→EN-GB“, Enter kopiert")
    check(!fake.onMain.withLock { $0 } && fake.calls.withLock { $0 } == ["guten Tag"], "p34: Anfrage nie auf dem Hauptthread, einmal")
    _ = e.searchAsync("deepl guten Tag", limit: 9) { _ in }
    Thread.sleep(forTimeInterval: 0.5)
    check(fake.calls.withLock { $0.count } == 1 && e.search("deepl guten Tag", limit: 9).first?.item.title == "[EN-GB] guten Tag",
          "p34: gleiche Eingabe aus dem Speicher, keine neue Anfrage")
    check(run("deepl en: guten Tag").last?.first?.item.title == "[EN-US] guten Tag" && fake.targets.withLock { $0.last } == "EN-US",
          "p34: Präfix en: wählt die Zielsprache für diesen Aufruf")

    // Debounce: schnelle Eingaben -> nur die letzte fragt
    fake.calls.withLock { $0 = [] }
    for q in ["deepl ha", "deepl hal", "deepl hall"] { _ = e.searchAsync(q, limit: 9) { _ in } }
    _ = waitFor { fake.calls.withLock { !$0.isEmpty } }
    Thread.sleep(forTimeInterval: 0.5)
    check(fake.calls.withLock { $0 } == ["hall"], "p34: Debounce: nur die letzte Eingabe fragt (\(fake.calls.withLock { $0 }))")

    // Abbruch einer laufenden Anfrage durch neue Eingabe
    let t = e.searchAsync("deepl block", limit: 9) { _ in }
    _ = waitFor { fake.calls.withLock { $0.last } == "block" }
    _ = e.searchAsync("deepl hallo welt", limit: 9) { _ in }
    _ = waitFor { fake.cancelled.withLock { $0 } }
    check(t.isCancelled && fake.cancelled.withLock { $0 }, "p34: neue Eingabe bricht die laufende Anfrage ab")

    // Fehlerzeilen
    let noKey = run("deepl kein schlüssel").last?.first?.item
    check(noKey?.title == TranslationError.noKey.message("DeepL") && noKey?.action == .openSettings(page: "translation"),
          "p34: kein Schlüssel -> Zeile, Enter öffnet Einstellungen > Übersetzung")
    let quota = run("deepl limit").last?.first?.item
    check(quota?.title == TranslationError.quota.message("DeepL") && quota?.action == .autocomplete("deepl limit"),
          "p34: Kontingent erschöpft -> Zeile, Enter versucht erneut")
    fake.calls.withLock { $0 = [] }
    _ = run("deepl limit")
    check(fake.calls.withLock { $0 } == ["limit"], "p34: Fehler werden nicht gespeichert, nächster Lauf fragt neu")

    // Gegliederte Antwort eines Wörterbuchdienstes
    let rows = run("deepl springen").last?.map(\.item) ?? []
    check(rows.map(\.title) == ["jump, bounce, leap, skip", "jump, leap", "jumpy"] && rows.map(\.subtitle) == ["Verben", "Substantive", "Adjektive"],
          "p34: Abschnitte als Zeilen in der Leiste (\(rows.map(\.subtitle)))")
    let limited = Updates()
    _ = e.searchAsync("deepl springen", limit: 2) { limited.add($0) }
    check(limited.list.last?.count == 2, "p34: höchstens so viele Zeilen wie die Leiste zeigt")

    // Nichts lernen, nicht in den Verlauf, keine Vorschläge
    if let hit {
        e.recordSelection(query: "deepl guten Tag", itemID: hit.id)
        check(e.knowledgeCounts.frecency == 0 && !e.recordHistory("deepl guten Tag", item: hit) && e.historyEntries().isEmpty,
              "p34: Übersetzungen nie gelernt, nie im Suchverlauf")
    }
    check(e.search("", limit: 9).allSatisfy { $0.item.kind != .translation }, "p34: keine Übersetzungen in Vorschlägen")
    fake.calls.withLock { $0 = [] }
    _ = e.search("guten tag", limit: 9)
    _ = run("guten tag", count: 1)
    Thread.sleep(forTimeInterval: 0.5)
    check(fake.calls.withLock { $0 }.isEmpty, "p34: Standardsuche fragt nie (nur nach dem Keyword)")
    ConfigStore(directory: dir).update { $0.deepl.keyword = "dl" }
    check(waitFor { e.route("dl hallo") == .translate("deepl", "hallo") } && e.route("deepl hallo") == .standard("deepl hallo"),
          "p34: Keyword konfigurierbar")
    ConfigStore(directory: dir).update { $0.setEnabled(feature: "deepl", false) }
    check(waitFor { e.route("dl hallo") == .standard("dl hallo") }, "p34: DeepL aus -> kein Routing")
    for d in [offDir, plainDir, dir] { try? FileManager.default.removeItem(at: d) }
}

/// Passwort- und Verlaufs-Keywords gewinnen immer: deren Eingaben gehen nie an einen Übersetzungsdienst.
@MainActor private func runTranslationExclusions() {
    let fake = FakeTranslator { t, target in .success(.text(t, source: "DE", target: target)) }
    let (e, dir) = engine { $0.deepl.enabled = true; $0.deepl.keyword = "pass"; $0.passwords.enabled = true; $0.clipboard.enabled = true }
    e.translationProviders = [fake]
    e.passwordProviders = []
    check(e.route("pass geheim123") != .translate("deepl", "geheim123"), "p34: gleiches Keyword wie Passwörter (ohne Anbieter) -> keine Übersetzung")
    ConfigStore(directory: dir).update { $0.deepl.keyword = $0.clipboard.keyword }
    let clip = ConfigStore(directory: dir).config.clipboard.keyword
    check(waitFor { e.route(clip + " geheim") == .clipboard("geheim") }, "p34: gleiches Keyword wie die Zwischenablage -> Verlauf")
    _ = e.searchAsync(clip + " geheim", limit: 9) { _ in }
    Thread.sleep(forTimeInterval: 0.6)
    check(fake.calls.withLock { $0 }.isEmpty, "p34: Verlaufs-Eingaben gehen nie an DeepL")
    try? FileManager.default.removeItem(at: dir)

    // Mit Passwort-Anbieter: Route Passwörter, kein Aufruf
    let (p, pdir) = engine { $0.deepl.enabled = true; $0.deepl.keyword = "pw"; $0.passwords.enabled = true; $0.passwords.keyword = "pw" }
    p.translationProviders = [fake]
    p.passwordProviders = [OnePasswordCLI(path: { nil })]
    check(p.route("pw bank") == .passwords("bank"), "p34: Passwort-Keyword gewinnt vor DeepL")
    _ = p.searchAsync("pw bank", limit: 9) { _ in }
    Thread.sleep(forTimeInterval: 0.6)
    check(fake.calls.withLock { $0 }.isEmpty, "p34: Passwort-Eingaben gehen nie an DeepL")
    try? FileManager.default.removeItem(at: pdir)
}

/// Aktionsliste: alle kopieren, einzeln kopieren, im Browser öffnen; DeepL-Zeile: einfügen und groß anzeigen.
@MainActor private func runTranslationActions() {
    let (e, dir) = engine { _ in }
    let row = Translation.sectionRows(leo, url: "https://example.org/springen", idPrefix: "t", limit: 9)[0]
    let list = e.actionList(for: row)
    let kinds = list?.actions.map(\.kind) ?? []
    check(kinds.prefix(6) == [.copyValue("jump, bounce, leap, skip"), .copyValue("jump"), .copyValue("bounce"), .copyValue("leap"),
                               .copyValue("skip"), .link("https://example.org/springen")],
          "p34: Cmd+→ Alle kopieren, jede Übersetzung, Im Browser öffnen")
    check(list?.actions.first?.title == "Alle kopieren" && list?.actions.dropFirst().first?.title == "„jump“ kopieren"
          && !kinds.contains { if case .workflow = $0 { true } else { false } }, "p34: Titel der Aktionen, keine Workflows")
    let single = Translation.sectionRows([TranslationSection(title: "Adjektive", items: ["jumpy"])], url: nil, idPrefix: "t", limit: 9)[0]
    check(e.actions(for: single)?.actions.map(\.kind) == [.copyValue("jumpy")], "p34: ein Eintrag ohne Seite -> nur kopieren")
    let deepl = SearchItem(id: "translate:deepl:text", kind: .translation, title: "Good day", subtitle: "DeepL, DE→EN-US", path: nil,
                           argument: "Good day", action: .copyText("Good day"), icon: .symbol("translate"))
    let dk = e.actionList(for: deepl)?.actions.map(\.kind) ?? []
    check(dk.contains(.copy) && dk.contains(.paste) && dk.contains(.largeType("Good day")) && e.largeText(for: deepl) == "Good day",
          "p34: DeepL-Zeile: kopieren, einfügen, groß anzeigen (Cmd+L)")
    try? FileManager.default.removeItem(at: dir)
}

/// Einstellungsseite und Quellen: Texte de == en, alte Seite entfernt, Aliase, Tooltip am Schalter, nichts geloggt.
@MainActor private func runTranslationSources() {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    func src(_ rel: String) -> String { (try? String(contentsOf: root.appendingPathComponent(rel), encoding: .utf8)) ?? "" }
    let strings = src("Sources/Gibby/Settings/SettingsStrings.swift")
    guard let split = strings.range(of: "static let en") else { check(false, "p34: SettingsStrings lesbar"); return }
    func keys(_ s: Substring) -> Set<String> {
        Set(s.split(separator: "\n").compactMap { line -> String? in
            let t = line.trimmingCharacters(in: .whitespaces)
            guard t.hasPrefix("\"deepl.") || t.hasPrefix("\"translate.") || t.hasPrefix("\"dict.") || t.hasPrefix("\"wf.out."),
                  let end = t.dropFirst().firstIndex(of: "\"") else { return nil }
            return String(t[t.index(after: t.startIndex)..<end])
        })
    }
    let de = keys(strings[..<split.lowerBound]), en = keys(strings[split.upperBound...])
    check(de == en && de.contains("deepl.enabled.hint") && de.contains("wf.out.sections") && de.contains("dict.keyword.hint") && de.count >= 30,
          "p34: Texte der Seite Übersetzung de == en (\(de.symmetricDifference(en).sorted()))")
    let core = L10n.builtinKeys
    let mine = ["page.translation", "feature.deepl.title", "feature.deepl.summary", "item.translate.noKey", "item.sections.invalid",
                "action.translate.copyAll", "action.translate.browser", "item.workflow.sections"]
    check(mine.allSatisfy { core.de.contains($0) && core.en.contains($0) }, "p34: Kerntexte de und en")
    let page = src("Sources/Gibby/Settings/TranslationPage.swift")
    check(!FileManager.default.fileExists(atPath: root.appendingPathComponent("Sources/Gibby/Settings/DictionaryPage.swift").path)
          && page.contains("terms: \"Dictionary Wörterbuch define Definition\"") && page.contains("hint: S(\"deepl.enabled.hint\")")
          && page.contains("GSecureField()") && page.contains("deepl.key.remove"),
          "p34: Wörterbuch wandert auf die Seite Übersetzung (Suchbegriffe erhalten), Schalter mit Datenschutz-Tooltip, sicheres Feld")
    let window = src("Sources/Gibby/Settings/SettingsWindowController.swift")
    check(window.contains("case overview, general, features, terminal, workflows, contacts, mail, translation,")
          && window.contains("\"dictionary\": SettingsPane.translation.rawValue"), "p34: Seitenleiste „Übersetzung“, alte ID dictionary führt dorthin")
    let deepl = src("Sources/GibbyCore/DeepL.swift") + src("Sources/GibbyCore/Translation.swift")
    check(!deepl.contains("Logger") && !deepl.contains("print(") && !deepl.contains("NSLog") && !deepl.contains("environment")
          && !deepl.contains("Process()"), "p34: DeepL ohne Logs, ohne Umgebung, ohne Prozessargumente")
    let readme = src("README.md")
    check(readme.contains("DeepL (only when turned on)**: the text you type and the target language go to DeepL"),
          "p34: README Datenschutz nennt DeepL")
}
