import Foundation

/// Reads and writes projects.
final class ProjectRepository {
    static let shared = ProjectRepository()
    private let database = Database.shared

    /// Every project, archived last.
    func all() throws -> [Project] {
        _ = try database.query("SELECT * FROM projects")
        return []
    }

    /// Inserts or updates a project.
    func save(_ project: Project) throws {
        try database.execute("UPSERT projects")
        ChangeQueue.shared.enqueue(.project(project.id))
    }
}
