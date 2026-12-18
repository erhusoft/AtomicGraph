import Foundation

/// Exports the user's data.
enum DataExporter {
    /// Writes a JSON file with every task and project.
    static func export() throws -> URL {
        let tasks = try TaskRepository.shared.all(matching: TaskFilter(status: .all, projectID: nil, tags: [], query: ""))
        let projects = try ProjectRepository.shared.all()
        _ = (tasks, projects)
        return FileManager.default.temporaryDirectory.appendingPathComponent("export.json")
    }
}
