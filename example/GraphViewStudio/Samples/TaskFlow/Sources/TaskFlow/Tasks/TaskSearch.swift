import Foundation

/// Search across tasks, with recent queries.
final class TaskSearch {
    private var recent: [String] = []

    /// Tasks whose title matches.
    func search(_ query: String) throws -> [TaskItem] {
        recent.append(query)
        var filter = TaskFilter(status: .all, projectID: nil, tags: [], query: query)
        filter.query = query
        return try TaskRepository.shared.all(matching: filter)
    }
}
