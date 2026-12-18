import Foundation

/// A task the user tracks, with its due date, priority and tags.
struct TaskItem {
    let id: UUID
    var title: String
    var notes: String
    var dueDate: Date?
    var priority: Priority
    var tags: [Tag]
    var isDone: Bool
    var projectID: UUID?

    /// Whether the due date has passed and the task is still open.
    func isOverdue(now: Date) -> Bool {
        guard let dueDate, !isDone else { return false }
        return dueDate < now
    }

    /// Marks the task done or open again.
    mutating func toggle() {
        isDone.toggle()
    }

    /// Whether the task passes a list filter.
    func matches(_ filter: TaskFilter) -> Bool {
        return filter.accepts(self)
    }

    /// A one-line description for notifications and search.
    func summary() -> String {
        return DateFormatting.relative(dueDate) + " · " + title
    }
}

extension TaskItem {
    enum Priority: Int, Codable, CaseIterable { case low, normal, high, urgent }
}
