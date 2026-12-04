import Foundation
import Security

/// Aufräumen nach dem Ende des SSH-Passwortspeichers: Einträge des alten Dienstes `gibby.ssh` löschen, ohne sie zu lesen.
public enum SSHKeychain {
    public static let legacyService = "gibby.ssh"

    /// Löscht alle generischen Passwörter des Dienstes (Daten werden nie gelesen). `service` ist nur für Tests änderbar.
    /// Rückgabe: Status des letzten Löschversuchs (`errSecItemNotFound` = nichts mehr da).
    @discardableResult
    public static func removeAll(service: String = legacyService) -> OSStatus {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service]
        // Wiederholen, bis nichts mehr gelöscht wird (falls ein Aufruf nicht alle Treffer erfasst), höchstens 1000-mal
        var status = errSecSuccess
        for _ in 0..<1000 {
            status = SecItemDelete(query as CFDictionary)
            if status != errSecSuccess { break }
        }
        return status
    }

    /// Merker setzen? Nur wenn alles gelöscht ist oder nichts da war; sonst beim nächsten Start erneut versuchen.
    public static func purgeDone(_ status: OSStatus) -> Bool {
        status == errSecSuccess || status == errSecItemNotFound
    }
}
