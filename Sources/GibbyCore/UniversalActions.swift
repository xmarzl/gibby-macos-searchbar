import Foundation

/// Objekt, auf das eine Universal Action wirkt.
public enum ActionSubject: Sendable, Hashable {
    case file(String)   // Pfad einer Datei, eines Ordners oder einer App
    case text(String)
    case url(String)
    case contact(Contact)
    case password(PasswordItem)   // nur Metadaten; Geheimnisse holt die App erst beim Ausführen
    case mail(MailMessage)
    case translation(TranslationRow)   // Wortart-Gruppe: alle Einträge, einzeln, Seite des Dienstes

    /// Wert als Text (Argument für Workflows).
    public var value: String {
        switch self {
        case .file(let s), .text(let s), .url(let s): s
        case .contact(let c): c.title
        case .password(let i): i.title
        case .mail(let m): m.subject
        case .translation(let r): r.text
        }
    }

    /// Kurzform für die Zeilen der Aktionsliste.
    public var display: String {
        switch self {
        case .file(let p): AppScanner.displayName(atPath: p)
        case .text(let t): Snippet.preview(t, max: 80)
        case .url(let u): u
        case .contact(let c): c.title
        case .password(let i): i.title
        case .mail(let m): m.subject
        case .translation(let r): Snippet.preview(r.text, max: 80)
        }
    }
}

/// Aktion auf einem Treffer (Cmd+Pfeil-rechts). Die App führt sie aus.
public struct UniversalAction: Sendable, Hashable, Identifiable {
    public enum Kind: Sendable, Hashable {
        case open, openWith, openWithApp(String), reveal, copyPath, quickLook, trash
        case copy, paste, webSearch(String), uppercase, lowercase, saveSnippet
        case openURL, copyURL
        case link(String)        // URL öffnen (Kontakt: Kontakte-App, mailto:, tel:, sms:, Karten)
        case copyValue(String)   // Text kopieren (Kontakt: E-Mail, Telefon)
        case workflow(String)   // Workflow-ID, Objekt als Argument
        case passwordCopy(PasswordField)   // Benutzername, Passwort oder Einmalcode kopieren
        case largeType(String)   // Text bildschirmfüllend in großer Schrift
    }

    public let kind: Kind
    public let title: String
    public let symbol: String

    public init(kind: Kind, title: String, symbol: String) {
        self.kind = kind
        self.title = title
        self.symbol = symbol
    }

    /// Erst nach Bestätigung ausführen.
    public var confirm: Bool { kind == .trash }

    public var id: String {
        switch kind {
        case .openWithApp(let p): "openWithApp:" + p
        case .webSearch: "webSearch"
        case .workflow(let id): "workflow:" + id
        case .largeType: "largeType"
        default: String(describing: kind)
        }
    }
}

public enum UniversalActions {
    /// Objekt eines Treffers: Datei/App, Text (Rechner, Verlaufstext, Snippet, Listeneintrag), URL oder Kontakt. Sonst nil.
    public static func subject(for item: SearchItem, clipboard: ClipboardStore?, snippets: [Snippet],
                               contacts: ContactIndex? = nil) -> ActionSubject? {
        // Wörterbuch: Objekt ist die Definition (Kopieren, große Schrift), Enter öffnet die Wörterbuch-App
        if item.kind == .dictionary {
            if case .openURL = item.action { return .text(item.argument) }
            return nil
        }
        switch item.action {
        case .openApp(let p), .openFile(let p), .revealFile(let p): return .file(p)
        case .openURL(let u): return .url(u)
        case .copyText(let t): return .text(t)
        case .contact(let id): return contacts?.contact(id: id).map { .contact($0) }
        case .mail(let m): return .mail(m)
        case .translation(let r): return .translation(r)
        case .workflowItem(_, let arg): return .text(arg)
        case .snippet(let id): return snippets.first { $0.id == id }.map { .text($0.text) }
        case .clipboard(let id):
            guard let store = clipboard, let e = store.entry(id: id) else { return nil }
            switch e.kind {
            case .text: return store.text(e).map { .text($0) }
            case .files: return e.files.count == 1 ? .file(e.files[0]) : nil
            case .image: return nil
            }
        default: return nil
        }
    }

    /// Aktionen je Typ plus aktivierte Workflows mit Argument.
    public static func actions(for subject: ActionSubject, _ cfg: GibbyConfig, workflows: [Workflow]) -> [UniversalAction] {
        func a(_ kind: UniversalAction.Kind, _ key: String, _ symbol: String) -> UniversalAction {
            UniversalAction(kind: kind, title: L10n.t("action." + key), symbol: symbol)
        }
        var out: [UniversalAction]
        switch subject {
        case .file:
            out = [a(.open, "open", "arrow.up.forward.app"), a(.openWith, "openWith", "square.grid.2x2"),
                   a(.reveal, "reveal", "folder"), a(.copyPath, "copyPath", "doc.on.doc"), a(.quickLook, "quickLook", "eye"),
                   a(.trash, "trash", "trash")]
        case .text(let t):
            out = [a(.copy, "copy", "doc.on.doc"), a(.paste, "paste", "doc.on.clipboard")]
            if cfg.isEnabled(feature: "websearch"), let w = cfg.effectiveDefaultSearch {
                out.append(UniversalAction(kind: .webSearch(w.url(for: t)), title: L10n.t("action.search", ["title": w.title]),
                                           symbol: "magnifyingglass"))
            }
            out += [a(.uppercase, "uppercase", "textformat.size.larger"), a(.lowercase, "lowercase", "textformat.size.smaller")]
            if cfg.isEnabled(feature: "snippets") { out.append(a(.saveSnippet, "saveSnippet", "text.quote")) }
        case .url:
            out = [a(.openURL, "open", "safari"), a(.copyURL, "copy", "doc.on.doc")]
        case .contact(let c):
            out = contactActions(c)
        case .password(let i):
            return passwordActions(i)
        case .mail(let m):
            return mailActions(m)
        case .translation(let r):
            return translationActions(r)
        }
        if cfg.isEnabled(feature: "workflows") {
            for w in workflows where w.enabled && w.input == .query && w.argument != .none {
                out.append(UniversalAction(kind: .workflow(w.id), title: w.name, symbol: "bolt"))
            }
        }
        return out
    }

    /// Passwort-Eintrag: Benutzername (falls vorhanden), Passwort, Einmalcode (nicht, wenn der Eintrag sicher keinen hat),
    /// Website (http/https). Keine Workflows: Geheimnisse gehen nie an Skripte.
    static func passwordActions(_ i: PasswordItem) -> [UniversalAction] {
        func a(_ kind: UniversalAction.Kind, _ key: String, _ symbol: String) -> UniversalAction {
            UniversalAction(kind: kind, title: L10n.t("action.pass." + key), symbol: symbol)
        }
        var out: [UniversalAction] = []
        if !i.username.isEmpty { out.append(a(.passwordCopy(.username), "username", "person")) }
        out.append(a(.passwordCopy(.password), "password", "key"))
        if i.hasTOTP != false { out.append(a(.passwordCopy(.totp), "totp", "clock")) }
        if let w = i.website { out.append(a(.link(w), "website", "safari")) }
        return out
    }

    /// Mail: Betreff und Absender kopieren. Keine Workflows: Mail-Daten gehen nicht an Skripte.
    static func mailActions(_ m: MailMessage) -> [UniversalAction] {
        var out: [UniversalAction] = []
        if !m.subject.isEmpty { out.append(UniversalAction(kind: .copyValue(m.subject), title: L10n.t("action.mail.subject"), symbol: "doc.on.doc")) }
        if !m.senderLine.isEmpty { out.append(UniversalAction(kind: .copyValue(m.senderLine), title: L10n.t("action.mail.sender"), symbol: "person")) }
        return out
    }

    /// Wortart-Gruppe: alle kopieren, jede Übersetzung einzeln kopieren, Seite des Dienstes im Browser.
    static func translationActions(_ r: TranslationRow) -> [UniversalAction] {
        var out = [UniversalAction(kind: .copyValue(r.text), title: L10n.t("action.translate.copyAll"), symbol: "doc.on.doc")]
        if r.items.count > 1 {
            out += r.items.map { UniversalAction(kind: .copyValue($0), title: L10n.t("action.translate.copy", ["value": $0]), symbol: "doc.on.doc") }
        }
        if let u = r.url { out.append(UniversalAction(kind: .link(u), title: L10n.t("action.translate.browser"), symbol: "safari")) }
        return out
    }

    /// Kontakt: öffnen, je E-Mail schreiben, je Nummer anrufen und Nachricht (ohne Nummer: iMessage an die E-Mail),
    /// je Adresse in Karten, E-Mail und Nummer kopieren.
    static func contactActions(_ c: Contact) -> [UniversalAction] {
        func a(_ kind: UniversalAction.Kind, _ key: String, _ value: String, _ symbol: String) -> UniversalAction {
            UniversalAction(kind: kind, title: L10n.t("action.contact." + key, ["value": value]), symbol: symbol)
        }
        // tel: mit Durchwahl nach RFC 3966 (`;ext=`), sms: nur die Nummer
        let tel = { (p: String) in let d = ContactIndex.dial(p); return d.number + (d.extension.map { ";ext=" + $0 } ?? "") }
        let sms = { (p: String) in ContactIndex.dial(p).number }
        let path = { (s: String) in s.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? s }
        var out = [UniversalAction(kind: .link(c.url), title: L10n.t("action.contact.open"), symbol: "person.crop.circle")]
        out += c.emails.map { a(.link("mailto:" + path($0)), "mail", $0, "envelope") }
        out += c.phones.map { a(.link("tel:" + tel($0)), "call", $0, "phone") }
        out += c.phones.map { a(.link("sms:" + sms($0)), "message", $0, "message") }
        if c.phones.isEmpty { out += c.emails.map { a(.link("imessage:" + path($0)), "message", $0, "message") } }
        out += c.addresses.map { a(.link("maps://?q=" + WebSearch.encode($0)), "map", $0, "map") }
        out += (c.emails + c.phones).map { a(.copyValue($0), "copy", $0, "doc.on.doc") }
        return out
    }

    /// Nach Titel gefiltert (Präfix, Wortpräfix, Akronym, Subsequenz), beste zuerst. Leer = alle.
    public static func filter(_ actions: [UniversalAction], _ query: String) -> [UniversalAction] {
        let t = query.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty else { return actions }
        let q = Query(t)
        return actions.enumerated().compactMap { i, a -> (UniversalAction, Double)? in
            let n = NormalizedName(a.title)
            return (Matcher.cheap(q, n) ?? Matcher.subsequence(q, n)).map { (a, $0 - 0.0001 * Double(i)) }
        }.sorted { $0.1 > $1.1 }.map(\.0)
    }
}
