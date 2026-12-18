import Foundation

/// The projects screen with progress bars.
final class ProjectListViewModel {
    private(set) var projects: [Project] = []
    private(set) var progress: [UUID: Double] = [:]

    /// Reads projects and their progress.
    func load() {
        projects = (try? ProjectRepository.shared.all()) ?? []
        let tasks = (try? TaskRepository.shared.all(matching: TaskFilter(status: .all, projectID: nil, tags: [], query: ""))) ?? []
        for project in projects { progress[project.id] = project.progress(of: tasks) }
    }

    /// Archives a project.
    func archive(_ project: Project) {
        var updated = project
        updated.archive()
        try? ProjectRepository.shared.save(updated)
        load()
    }
}
