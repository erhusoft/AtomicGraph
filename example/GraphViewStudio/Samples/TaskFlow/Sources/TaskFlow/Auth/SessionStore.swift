import Foundation

/// The current tokens, in the keychain.
final class SessionStore {
    static let shared = SessionStore()

    /// Stores both tokens.
    func save(_ tokens: Tokens) {
        KeychainStore.save(tokens.access, for: "access")
        KeychainStore.save(tokens.refresh, for: "refresh")
    }

    /// Removes the tokens.
    func clear() {
        KeychainStore.remove("access")
        KeychainStore.remove("refresh")
    }

    /// The stored access token.
    var accessToken: String? {
        return KeychainStore.read("access")
    }

    /// Whether a session exists.
    var isSignedIn: Bool {
        return accessToken != nil
    }
}
