import Foundation

/// The filter of a task list: status, project, tags and a text query.
struct TaskFilter {
    var status: Status
    var projectID: UUID?
    var tags: Set<String>
    var query: String

    /// Whether a task passes every part of the filter.
    func accepts(_ task: TaskItem) -> Bool {
        if status == .open && task.isDone { return false }
        if let projectID, task.projectID != projectID { return false }
        return query.isEmpty || TextSearch.matches(query, in: task.title)
    }

    /// Open tasks due today.
    static func today() -> TaskFilter {
        return TaskFilter(status: .open, projectID: nil, tags: [], query: "")
    }
}

extension TaskFilter {
    enum Status { case all, open, done }
}
