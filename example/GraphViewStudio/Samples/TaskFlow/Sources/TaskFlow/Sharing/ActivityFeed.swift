import Foundation

/// WIP: who changed what in a shared project.
final class ActivityFeed {
    private(set) var entries: [String] = []

    /// TODO: paginate.
    func load(for project: Project) async {
        let changes: [String]? = try? await APIClient.shared.send(Endpoint(method: "GET", path: "/projects/\(project.id)/activity", body: nil, query: [:]))
        entries = changes ?? []
    }

    /// The latest change.
    func summary() -> String {
        return entries.first ?? "No activity yet"
    }
}
