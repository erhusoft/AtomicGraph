import Foundation

/// The tasks of a list, grouped by day, with the filter the user picked.
final class TaskListViewModel {
    var filter = TaskFilter.today()
    private(set) var sections: [TaskSection] = []
    var error: AppError?

    /// Reads the tasks and groups them.
    func load() {
        do { let tasks = try TaskRepository.shared.all(matching: filter); sections = TaskGrouping.byDay(tasks) }
        catch { self.error = AppError.from(error) }
    }

    /// Checks a task off.
    func toggle(_ task: TaskItem) {
        var updated = task
        updated.toggle()
        try? TaskRepository.shared.save(updated)
        EventTracker.shared.track(.taskCompleted)
        ReminderScheduler.shared.cancel(for: task.id)
        load()
    }

    /// Deletes a task.
    func delete(_ task: TaskItem) {
        try? TaskRepository.shared.delete(task.id)
        load()
    }

    /// Pull to refresh: syncs, then reloads.
    func refresh() async {
        try? await SyncEngine.shared.sync()
        load()
    }
}
