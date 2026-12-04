import AppKit
import Contacts
import GibbyCore

/// Adressbuch über `CNContactStore`. Nur hinter `ContactSource`, Tests nutzen eine feste Liste.
struct SystemContacts: ContactSource {
    func contacts() throws -> [Contact] {
        let keys: [CNKeyDescriptor] = [
            CNContactFormatter.descriptorForRequiredKeys(for: .fullName),
            CNContactOrganizationNameKey as CNKeyDescriptor, CNContactNicknameKey as CNKeyDescriptor,
            CNContactEmailAddressesKey as CNKeyDescriptor, CNContactPhoneNumbersKey as CNKeyDescriptor,
            CNContactPostalAddressesKey as CNKeyDescriptor,
        ]
        var out: [Contact] = []
        try CNContactStore().enumerateContacts(with: CNContactFetchRequest(keysToFetch: keys)) { c, _ in
            let addresses = c.postalAddresses.map {
                CNPostalAddressFormatter.string(from: $0.value, style: .mailingAddress)
                    .split(whereSeparator: \.isNewline).joined(separator: ", ")
            }
            out.append(Contact(id: c.identifier, name: CNContactFormatter.string(from: c, style: .fullName) ?? "",
                               organization: c.organizationName, nickname: c.nickname,
                               emails: c.emailAddresses.map { $0.value as String },
                               phones: c.phoneNumbers.map { $0.value.stringValue }, addresses: addresses))
        }
        return out
    }
}

/// Hält den Kontakt-Index aktuell: beim Start, bei Änderungen im Adressbuch, beim Einschalten und nach der Freigabe.
/// Ausgeschaltet oder ohne Recht bleibt der Index leer.
@MainActor
final class ContactsLoader {
    static let shared = ContactsLoader()
    private var engine: SearchEngine?
    private var enabled = false

    func start(_ engine: SearchEngine) {
        self.engine = engine
        enabled = ConfigStore.shared.config.contacts.enabled
        let center = NotificationCenter.default
        center.addObserver(forName: .CNContactStoreDidChange, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { ContactsLoader.shared.reload() }
        }
        center.addObserver(forName: ConfigStore.didChange, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { ContactsLoader.shared.configChanged() }
        }
        // Freigabe oder Entzug in den Systemeinstellungen: beim nächsten Aktivieren laden bzw. leeren
        center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                let me = ContactsLoader.shared
                let granted = CNContactStore.authorizationStatus(for: .contacts) == .authorized
                if !granted || me.enabled && me.engine?.contacts.count == 0 { me.reload() }
            }
        }
        reload()
    }

    /// Eingeschaltet ohne Recht: Einrichtungsassistent mit der Zeile „Kontakte“.
    private func configChanged() {
        let on = ConfigStore.shared.config.contacts.enabled
        guard on != enabled else { return }
        enabled = on
        reload()
        if on, CNContactStore.authorizationStatus(for: .contacts) != .authorized {
            NotificationCenter.default.post(name: SetupAssistant.openRequest, object: nil)
        }
    }

    func reload() {
        guard let engine else { return }
        guard enabled, CNContactStore.authorizationStatus(for: .contacts) == .authorized else {
            engine.contacts.clear()
            return
        }
        engine.contacts.reload(from: SystemContacts())
    }
}
