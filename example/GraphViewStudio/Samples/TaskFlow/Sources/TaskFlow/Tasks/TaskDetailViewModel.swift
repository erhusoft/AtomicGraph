import Foundation

/// Editing one task.
final class TaskDetailViewModel {
    var task: TaskItem
    var isDirty = false

    init(task: TaskItem) {
        self.task = task
    }

    /// Saves the edits and reschedules the reminder.
    func save() {
        try? TaskRepository.shared.save(task)
        ReminderScheduler.shared.schedule(for: task)
        EventTracker.shared.track(.taskEdited)
        isDirty = false
    }

    /// Changes the due date.
    func setDueDate(_ date: Date?) {
        task.dueDate = date
        isDirty = true
    }

    /// Adds the #tags typed in the title.
    func addTags(from text: String) {
        task.tags += Tag.parse(text)
        isDirty = true
    }
}
