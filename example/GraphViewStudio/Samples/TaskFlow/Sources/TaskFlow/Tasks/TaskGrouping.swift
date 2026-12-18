import Foundation

/// Groups tasks into sections for the lists.
enum TaskGrouping {
    /// One section per due day, overdue first.
    static func byDay(_ tasks: [TaskItem]) -> [TaskSection] {
        let groups = Dictionary(grouping: tasks) { $0.dueDate.map(DateFormatting.dayKey) ?? "none" }
        return groups.map { TaskSection(title: $0.key, tasks: sortByPriority($0.value)) }
    }

    /// Urgent first, then by due date.
    static func sortByPriority(_ tasks: [TaskItem]) -> [TaskItem] {
        return tasks.sorted { $0.priority.rawValue > $1.priority.rawValue }
    }
}

struct TaskSection { let title: String; let tasks: [TaskItem] }
