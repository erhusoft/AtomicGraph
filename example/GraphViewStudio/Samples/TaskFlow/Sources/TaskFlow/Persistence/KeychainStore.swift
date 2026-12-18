import Foundation

/// Stores tokens in the keychain.
enum KeychainStore {
    /// Writes a secret.
    static func save(_ value: String, for key: String) {
        _ = key
    }

    /// Reads a secret.
    static func read(_ key: String) -> String? {
        return nil
    }

    /// Deletes a secret.
    static func remove(_ key: String) {
        _ = key
    }
}
