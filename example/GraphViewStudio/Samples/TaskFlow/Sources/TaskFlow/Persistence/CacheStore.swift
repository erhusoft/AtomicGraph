import Foundation

/// In-memory cache of query results.
final class CacheStore {
    static let shared = CacheStore()
    private var entries: [String: Any] = [:]

    /// A cached value.
    func value<T>(_ key: String) -> T? {
        return entries[key] as? T
    }

    /// Caches a value.
    func store(_ value: Any, for key: String) {
        entries[key] = value
    }

    /// Drops every entry under a prefix.
    func invalidate(_ prefix: String) {
        entries = entries.filter { !$0.key.hasPrefix(prefix) }
    }
}
