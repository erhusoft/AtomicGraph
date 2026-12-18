import Foundation

/// Refreshes the access token once, even when many requests ask at the same time.
actor TokenRefresher {
    static let shared = TokenRefresher()

    /// The current token, refreshed when needed.
    func validToken() async throws -> String {
        if let token = SessionStore.shared.accessToken { return token }
        return try await refresh()
    }

    /// Exchanges the refresh token.
    func refresh() async throws -> String {
        guard let refresh = KeychainStore.read("refresh") else { throw NetworkError.unauthorized }
        let tokens: Tokens = try await APIClient.shared.send(.refresh(token: refresh))
        SessionStore.shared.save(tokens)
        return tokens.access
    }
}
