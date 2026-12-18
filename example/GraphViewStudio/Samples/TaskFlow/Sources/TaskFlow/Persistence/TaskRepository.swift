import Foundation

/// Reads and writes tasks, and records changes for sync.
final class TaskRepository {
    static let shared = TaskRepository()
    private let database = Database.shared

    /// Tasks that pass a filter, newest first.
    func all(matching filter: TaskFilter) throws -> [TaskItem] {
        let rows = try database.query("SELECT * FROM tasks")
        return rows.compactMap(TaskRow.decode).filter { filter.accepts($0) }
    }

    /// Inserts or updates a task and queues it for sync.
    func save(_ task: TaskItem) throws {
        try database.transaction {
            try database.execute(TaskRow.upsert(task))
            ChangeQueue.shared.enqueue(.task(task.id))
        }
        CacheStore.shared.invalidate("tasks")
    }

    /// Deletes a task.
    func delete(_ id: UUID) throws {
        try database.execute("DELETE FROM tasks")
        ChangeQueue.shared.enqueue(.deletedTask(id))
    }

    /// One task.
    func task(id: UUID) throws -> TaskItem? {
        return try all(matching: TaskFilter(status: .all, projectID: nil, tags: [], query: "")).first { $0.id == id }
    }
}
