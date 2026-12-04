import Foundation

/// Schreibweisen von Hotkeys im Config-Format vergleichen: `Alt + Space` und `option+space` sind dieselbe Kombination.
public enum HotKeyNames {
    private static let modifiers = ["ctrl": "ctrl", "control": "ctrl", "option": "option", "opt": "option", "alt": "option",
                                    "shift": "shift", "cmd": "cmd", "command": "cmd"]
    private static let order = ["ctrl", "option", "shift", "cmd"]
    private static let keys = ["enter": "return"]

    /// Einheitliche Schreibweise (Modifier sortiert, Aliasse aufgelöst), nil bei unbekanntem Modifier oder ohne Taste.
    public static func canonical(_ s: String) -> String? {
        let parts = s.lowercased().split(separator: "+").map { $0.trimmingCharacters(in: .whitespaces) }
        guard let key = parts.last, !key.isEmpty else { return nil }
        var mods = Set<String>()
        for m in parts.dropLast() {
            guard let c = modifiers[m] else { return nil }
            mods.insert(c)
        }
        return (order.filter(mods.contains) + [keys[key] ?? key]).joined(separator: "+")
    }

    /// Gleiche Kombination (nil = kein Hotkey). Unlesbare Angaben zählen nur bei gleichem Text als gleich.
    public static func same(_ a: String?, _ b: String?) -> Bool {
        a.map { canonical($0) ?? $0 } == b.map { canonical($0) ?? $0 }
    }
}
