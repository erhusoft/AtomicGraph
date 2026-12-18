import Foundation

/// Shares a project with teammates (team plan).
final class ShareService {
    static let shared = ShareService()

    /// Sends an invitation.
    func invite(email: String, to project: Project) async throws {
        guard SubscriptionStore.shared.isPro else { throw AppError.unknown }
        let _: Empty = try await APIClient.shared.send(Endpoint(method: "POST", path: "/projects/\(project.id)/invites", body: Data(email.utf8), query: [:]))
        EventTracker.shared.track(.projectSaved)
    }

    /// Who can see the project.
    func members(of project: Project) async throws -> [Member] {
        return try await APIClient.shared.send(Endpoint(method: "GET", path: "/projects/\(project.id)/members", body: nil, query: [:]))
    }

    /// Stops sharing.
    func leave(_ project: Project) async throws {
        let _: Empty = try await APIClient.shared.send(Endpoint(method: "DELETE", path: "/projects/\(project.id)/members/me", body: nil, query: [:]))
        try? await SyncEngine.shared.sync()
    }
}

struct Member: Decodable { let id: UUID; let name: String; let role: String }
