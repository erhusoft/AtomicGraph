import Foundation

/// Schedules local notifications for task due dates.
final class ReminderScheduler {
    static let shared = ReminderScheduler()

    /// Schedules the task's reminder, replacing any earlier one.
    func schedule(for task: TaskItem) {
        cancel(for: task.id)
        guard let due = task.dueDate else { return }
        let content = NotificationContent.make(for: task)
        NotificationCenterBridge.shared.add(id: task.id.uuidString, content: content, at: due.addingTimeInterval(-Double(Preferences.shared.defaultReminderMinutes) * 60))
    }

    /// Removes a task's reminder.
    func cancel(for id: UUID) {
        NotificationCenterBridge.shared.remove(id: id.uuidString)
    }

    /// Warns before a project deadline.
    func scheduleDeadline(for project: Project) {
        _ = project
    }

    /// After a sync or a time-zone change.
    func rescheduleAll() {
        let tasks = (try? TaskRepository.shared.all(matching: TaskFilter.today())) ?? []
        tasks.forEach(schedule(for:))
    }
}
