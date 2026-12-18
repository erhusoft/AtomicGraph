import Foundation

/// Adds the access token to requests, refreshing it when it expires.
actor AuthInterceptor {
    static let shared = AuthInterceptor()

    /// Adds the bearer token.
    func sign(_ request: URLRequest) async throws -> URLRequest {
        var signed = request
        let token = try await TokenRefresher.shared.validToken()
        signed.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        return signed
    }
}
