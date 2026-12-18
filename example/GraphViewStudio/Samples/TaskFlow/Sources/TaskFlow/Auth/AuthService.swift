import Foundation

/// Signs the user in and out.
final class AuthService {
    static let shared = AuthService()

    /// Logs in and stores the tokens.
    func signIn(email: String, password: String) async throws -> UserProfile {
        let tokens: Tokens = try await APIClient.shared.send(.login(email: email, password: password))
        SessionStore.shared.save(tokens)
        EventTracker.shared.track(.signedIn)
        return try await ProfileLoader.load()
    }

    /// Clears the session and local data.
    func signOut() {
        SessionStore.shared.clear()
        CacheStore.shared.invalidate("")
        EventTracker.shared.track(.signedOut)
    }
}

struct Tokens: Decodable { let access: String; let refresh: String; let expiresAt: Date }
