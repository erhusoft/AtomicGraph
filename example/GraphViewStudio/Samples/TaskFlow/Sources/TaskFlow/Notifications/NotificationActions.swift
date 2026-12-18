import Foundation

/// Handles "Done" and "Snooze" from a notification.
enum NotificationActions {
    /// Runs the action.
    static func handle(_ action: String, taskID: UUID) {
        guard var task = try? TaskRepository.shared.task(id: taskID) else { return }
        if action == "done" { task.toggle(); try? TaskRepository.shared.save(task) }
        else { snooze(task) }
    }

    /// Moves the reminder ten minutes later.
    static func snooze(_ task: TaskItem) {
        var later = task
        later.dueDate = Date().addingTimeInterval(600)
        ReminderScheduler.shared.schedule(for: later)
    }
}
