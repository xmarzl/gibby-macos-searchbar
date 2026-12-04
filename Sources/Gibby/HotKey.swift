import AppKit
import Carbon.HIToolbox

/// Tastenkombination für den globalen Hotkey. Config-Format: `{"hotkey": "option+space"}`.
struct HotKeySpec {
    var keyCode: UInt32
    var modifiers: UInt32
    var display: String

    static let `default` = HotKeySpec(keyCode: UInt32(kVK_Space), modifiers: UInt32(optionKey), display: "⌥Space")

    private static let mods: [String: (UInt32, String)] = [
        "ctrl": (UInt32(controlKey), "⌃"), "control": (UInt32(controlKey), "⌃"),
        "option": (UInt32(optionKey), "⌥"), "opt": (UInt32(optionKey), "⌥"), "alt": (UInt32(optionKey), "⌥"),
        "shift": (UInt32(shiftKey), "⇧"),
        "cmd": (UInt32(cmdKey), "⌘"), "command": (UInt32(cmdKey), "⌘"),
    ]

    private static let keys: [String: Int] = [
        "space": kVK_Space, "return": kVK_Return, "enter": kVK_Return, "tab": kVK_Tab,
        "a": kVK_ANSI_A, "b": kVK_ANSI_B, "c": kVK_ANSI_C, "d": kVK_ANSI_D, "e": kVK_ANSI_E,
        "f": kVK_ANSI_F, "g": kVK_ANSI_G, "h": kVK_ANSI_H, "i": kVK_ANSI_I, "j": kVK_ANSI_J,
        "k": kVK_ANSI_K, "l": kVK_ANSI_L, "m": kVK_ANSI_M, "n": kVK_ANSI_N, "o": kVK_ANSI_O,
        "p": kVK_ANSI_P, "q": kVK_ANSI_Q, "r": kVK_ANSI_R, "s": kVK_ANSI_S, "t": kVK_ANSI_T,
        "u": kVK_ANSI_U, "v": kVK_ANSI_V, "w": kVK_ANSI_W, "x": kVK_ANSI_X, "y": kVK_ANSI_Y,
        "z": kVK_ANSI_Z,
        "0": kVK_ANSI_0, "1": kVK_ANSI_1, "2": kVK_ANSI_2, "3": kVK_ANSI_3, "4": kVK_ANSI_4,
        "5": kVK_ANSI_5, "6": kVK_ANSI_6, "7": kVK_ANSI_7, "8": kVK_ANSI_8, "9": kVK_ANSI_9,
    ]

    /// "cmd+shift+k" -> Spec. Nil bei unbekannter Taste oder unbekanntem Modifier.
    static func parse(_ s: String) -> HotKeySpec? {
        let parts = s.lowercased().split(separator: "+").map { $0.trimmingCharacters(in: .whitespaces) }
        guard let key = parts.last, let code = keys[key] else { return nil }
        var flags: UInt32 = 0
        var symbols = ""
        for m in parts.dropLast() {
            guard let (flag, sym) = mods[m] else { return nil }
            if flags & flag == 0 { symbols += sym }
            flags |= flag
        }
        let name = key.count == 1 ? key.uppercased() : key.capitalized
        return HotKeySpec(keyCode: UInt32(code), modifiers: flags, display: symbols + name)
    }

    /// Liest `config.json`. Fehlt Datei oder Schlüssel: Default ohne Meldung. Kein JSON oder falscher Typ: Default,
    /// die Meldung (mit Sicherung) kommt von `ConfigStore.problems`. Unbekannte Kombination: Default plus Meldung.
    static func load(from url: URL) -> (spec: HotKeySpec, problem: String?) {
        guard let data = try? Data(contentsOf: url) else { return (.default, nil) }
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return (.default, nil) }
        guard let value = obj["hotkey"] as? String else { return (.default, nil) }
        guard let spec = parse(value) else {
            return (.default, "Hotkey in config.json unbekannt: \(value). Beispiel: \"option+space\". Hotkey ist \(HotKeySpec.default.display).")
        }
        return (spec, nil)
    }
}

/// Globale Hotkeys über Carbon (braucht keine TCC-Rechte). Je `Slot` ein Hotkey: Suchleiste, Zwischenablage.
@MainActor
enum GlobalHotKey {
    enum Slot: Hashable { case launcher, clipboard }

    private struct Registration {
        let ref: EventHotKeyRef
        let id: UInt32
        let action: () -> Void
    }

    private static var registrations: [Slot: Registration] = [:]
    private static var handlerInstalled = false
    private static var nextID: UInt32 = 0

    /// Liefert den Carbon-Status (noErr bei Erfolg, z. B. -9878 wenn belegt).
    /// Der alte Hotkey des Slots wird erst nach erfolgreicher Registrierung abgemeldet. Ohne Modifier: abgelehnt (-9868).
    static func register(_ spec: HotKeySpec, slot: Slot = .launcher, action: @escaping () -> Void) -> OSStatus {
        guard spec.modifiers != 0 else { return OSStatus(eventHotKeyInvalidErr) }
        if !handlerInstalled {
            var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            let st = InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
                var hk = EventHotKeyID()
                let st = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                           nil, MemoryLayout<EventHotKeyID>.size, nil, &hk)
                guard st == noErr else { return st }
                let id = hk.id
                MainActor.assumeIsolated { GlobalHotKey.registrations.values.first { $0.id == id }?.action() }
                return noErr
            }, 1, &type, nil, nil)
            guard st == noErr else { return st }
            handlerInstalled = true
        }
        nextID += 1
        let id = EventHotKeyID(signature: OSType(0x6762_6279), id: nextID) // 'gbby'
        var newRef: EventHotKeyRef?
        let st = RegisterEventHotKey(spec.keyCode, spec.modifiers, id, GetApplicationEventTarget(), 0, &newRef)
        if st == noErr, let newRef {
            unregister(slot)
            registrations[slot] = Registration(ref: newRef, id: nextID, action: action)
        }
        return st
    }

    /// Meldet den Hotkey des Slots ab (z. B. Zwischenablage-Hotkey aus).
    static func unregister(_ slot: Slot) {
        if let old = registrations.removeValue(forKey: slot) { UnregisterEventHotKey(old.ref) }
    }
}
