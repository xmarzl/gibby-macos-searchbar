import Foundation
import os

/// Kontakt aus dem Adressbuch, nur die Felder, die gibby sucht und anbietet.
public struct Contact: Sendable, Hashable, Identifiable {
    public let id: String            // Kennung im Adressbuch (`CNContact.identifier`)
    public let name: String          // Vor- und Nachname, leer bei reinen Firmenkontakten
    public let organization: String
    public let nickname: String
    public let emails: [String]
    public let phones: [String]
    public let addresses: [String]   // einzeilig, z. B. "Musterstraße 1, 12345 Musterstadt"

    public init(id: String, name: String, organization: String = "", nickname: String = "", emails: [String] = [],
                phones: [String] = [], addresses: [String] = []) {
        self.id = id
        self.name = name
        self.organization = organization
        self.nickname = nickname
        self.emails = emails
        self.phones = phones
        self.addresses = addresses
    }

    /// Anzeigename: Name, sonst Firma, sonst erste E-Mail.
    public var title: String { [name, organization, emails.first ?? ""].first { !$0.isEmpty } ?? "" }

    /// `addressbook://<id>` öffnet den Kontakt in der Kontakte-App.
    public var url: String { Self.url(id: id) }
    public static func url(id: String) -> String { "addressbook://" + id }
}

/// Quelle der Kontakte. Die App liest `CNContactStore`, Tests eine feste Liste.
public protocol ContactSource: Sendable {
    func contacts() throws -> [Contact]
}

/// Kontakt-Index im Speicher. Suche auf einem Snapshot; der Lock schützt nur den Zeigertausch.
public final class ContactIndex: @unchecked Sendable {
    /// Nach jedem `set`/`clear`, auf dem Main-Thread.
    public static let didChange = Notification.Name("GibbyContactsDidChange")

    struct Entry: Sendable {
        let contact: Contact
        let names: [NormalizedName]     // Name, Firma, Spitzname, je mit Umlaut-Schreibweise
        let emails: [NormalizedName]
        let digits: [String]            // Telefonnummern, nur Ziffern
    }

    /// Index plus Generation: jedes `reload`/`clear` zählt hoch, ältere Ladeläufe werden verworfen.
    private let state = OSAllocatedUnfairLock(initialState: (entries: [Entry](), generation: 0))
    private let queue = DispatchQueue(label: "gibby.contacts", qos: .utility)

    public init() {}

    public var count: Int { state.withLock { $0.entries.count } }

    private var entries: [Entry] { state.withLock { $0.entries } }

    public func contact(id: String) -> Contact? {
        entries.first { $0.contact.id == id }?.contact
    }

    /// Ersetzt den Index sofort (Tests, Bench).
    public func set(_ contacts: [Contact]) {
        let gen = state.withLock { s -> Int in s.generation += 1; return s.generation }
        apply(contacts, generation: gen)
    }

    /// Leert den Index; ein noch laufendes `reload` setzt danach nichts mehr.
    public func clear() {
        let gen = state.withLock { s -> Int in s.generation += 1; return s.generation }
        queue.async { [weak self] in self?.apply([], generation: gen) }
    }

    /// Liest `source` im Hintergrund und tauscht den Index, wenn inzwischen kein neueres `reload`/`clear` kam.
    /// Fehler (kein Recht) leeren ihn.
    public func reload(from source: ContactSource) {
        let gen = state.withLock { s -> Int in s.generation += 1; return s.generation }
        queue.async { [weak self] in
            guard let self, self.state.withLock({ $0.generation }) == gen else { return }
            self.apply((try? source.contacts()) ?? [], generation: gen)
        }
    }

    private func apply(_ contacts: [Contact], generation: Int) {
        let new = contacts.map { c in
            let raw = [c.name, c.organization, c.nickname].filter { !$0.isEmpty }
            let names = (raw + raw.compactMap(NormalizedName.umlautSpelling)).map(NormalizedName.init)
            return Entry(contact: c, names: names, emails: c.emails.map(NormalizedName.init),
                         digits: c.phones.map(Self.digits).filter { !$0.isEmpty })
        }
        let applied = state.withLock { s -> Bool in
            guard s.generation == generation else { return false }
            s.entries = new
            return true
        }
        if applied { DispatchQueue.main.async { NotificationCenter.default.post(name: Self.didChange, object: self) } }
    }

    /// Wählbare Nummer für `tel:`/`sms:`: nur `+` und Ziffern, „(0)“ nach der Landesvorwahl entfällt,
    /// Durchwahl (`x`, `ext`, `,`, `;`) getrennt. `+49 (0)170 123` -> (`+49170123`, nil), `030 1234 x56` -> (`0301234`, `56`).
    public static func dial(_ phone: String) -> (number: String, extension: String?) {
        let lower = phone.lowercased()
        let cut = lower.firstIndex { "x,;".contains($0) } ?? lower.endIndex
        let main = String(lower[..<cut]).replacingOccurrences(of: "(0)", with: "")
        let number = String(main.filter { $0 == "+" || ($0.isASCII && $0.isNumber) })
        let ext = Self.digits(String(lower[cut...]))
        return (number, ext.isEmpty ? nil : ext)
    }

    static func digits(_ s: String) -> String { String(s.filter { $0.isASCII && $0.isNumber }) }

    /// Treffer mit Qualität. `details`: auch E-Mail und Telefon, Subsequenz erlaubt (nach dem Keyword).
    /// Ohne `details` nur Name, Firma, Spitzname mit exakt, Präfix, Wortpräfix, Akronym.
    func search(_ text: String, details: Bool) -> [(contact: Contact, quality: Double)] {
        let q = Query(text)
        guard !q.compact.isEmpty else { return [] }
        // Telefonsuche nur bei Ziffern-Eingabe ab 3 Ziffern. Führende Nullen fallen weg: `0170` passt auf `+49 170 …`.
        let digits = String(Self.digits(text).drop { $0 == "0" })
        let phone = details && digits.count >= 3 && text.allSatisfy { $0.isNumber || " +-/()".contains($0) }
        return entries.compactMap { e in
            var best: Double?
            for n in e.names {
                if let v = Matcher.cheap(q, n) ?? (details && !phone ? Matcher.subsequence(q, n) : nil), v > (best ?? -1) { best = v }
            }
            if details {
                for n in e.emails { if let v = Matcher.cheap(q, n), v > (best ?? -1) { best = v } }
                if phone, best == nil, e.digits.contains(where: { $0.contains(digits) }) { best = Quality.acronymPrefix }
            }
            return best.map { (e.contact, $0) }
        }
    }
}
