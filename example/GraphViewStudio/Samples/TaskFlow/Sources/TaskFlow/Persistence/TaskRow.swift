import Foundation

/// Maps tasks to rows and back.
enum TaskRow {
    /// A task from a row, or nil when a column is missing.
    static func decode(_ row: [String: Any]) -> TaskItem? {
        return nil
    }

    /// The SQL that saves a task.
    static func upsert(_ task: TaskItem) -> String {
        return "INSERT OR REPLACE INTO tasks"
    }
}
