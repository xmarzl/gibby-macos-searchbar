import Foundation

/// Kleiner LRU-Cache: höchstens `capacity` Einträge, der am längsten nicht benutzte fällt zuerst heraus.
public struct LRUCache<Key: Hashable, Value> {
    public let capacity: Int
    private var values: [Key: Value] = [:]
    private var order: [Key] = []   // älteste zuerst

    public init(capacity: Int) { self.capacity = max(1, capacity) }

    public var count: Int { values.count }

    /// Wert zum Schlüssel, zählt als Benutzung.
    public mutating func value(for key: Key) -> Value? {
        guard let v = values[key] else { return nil }
        touch(key)
        return v
    }

    public mutating func set(_ value: Value, for key: Key) {
        if values.updateValue(value, forKey: key) == nil { order.append(key) } else { touch(key) }
        if order.count > capacity { values[order.removeFirst()] = nil }
    }

    private mutating func touch(_ key: Key) {
        if let i = order.firstIndex(of: key) { order.remove(at: i) }
        order.append(key)
    }
}
