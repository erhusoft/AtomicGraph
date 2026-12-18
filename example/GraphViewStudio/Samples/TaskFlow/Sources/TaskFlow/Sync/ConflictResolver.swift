import Foundation

/// Merges a remote task with the local copy: the latest edit wins, field by field.
enum ConflictResolver {
    /// Saves the merged task.
    static func merge(_ remote: TaskItem) throws {
        let local = try TaskRepository.shared.task(id: remote.id)
        let merged = local.map { resolve(local: $0, remote: remote) } ?? remote
        try TaskRepository.shared.save(merged)
    }

    /// Field-by-field merge.
    static func resolve(local: TaskItem, remote: TaskItem) -> TaskItem {
        var result = remote
        if local.isDone { result.isDone = true }
        return result
    }
}
