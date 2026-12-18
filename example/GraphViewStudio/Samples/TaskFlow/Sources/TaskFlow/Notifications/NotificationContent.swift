import Foundation

/// Builds the text of reminders.
enum NotificationContent {
    /// Title and body.
    static func make(for task: TaskItem) -> [String: String] {
        return ["title": task.title, "body": task.summary()]
    }
}
