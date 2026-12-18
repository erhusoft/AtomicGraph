import Foundation

/// Loads the signed-in user's profile.
enum ProfileLoader {
    /// Fetches the profile.
    static func load() async throws -> UserProfile {
        return try await APIClient.shared.send(Endpoint(method: "GET", path: "/me", body: nil, query: [:]))
    }
}
