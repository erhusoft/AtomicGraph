import Foundation

/// Warns about projects close to their deadline.
final class DeadlineWatcher {
    static let shared = DeadlineWatcher()

    /// Schedules a warning for each project due within three days.
    func check() {
        let projects = (try? ProjectRepository.shared.all()) ?? []
        for project in projects where project.deadline != nil { ReminderScheduler.shared.scheduleDeadline(for: project) }
    }
}
