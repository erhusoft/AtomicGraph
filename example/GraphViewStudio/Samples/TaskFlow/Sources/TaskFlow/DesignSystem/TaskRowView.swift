import Foundation

/// One task in a list: checkbox, title, date and tags.
struct TaskRowView {
    let task: TaskItem
    let onToggle: () -> Void

    /// The row's layout.
    func render() -> String {
        return TagChips(tags: task.tags).render() + PriorityBadge(priority: task.priority).render() + DateFormatting.relative(task.dueDate)
    }
}
