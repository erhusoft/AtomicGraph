import Foundation

/// System callbacks: background refresh and notification actions.
final class AppDelegate {
    /// A notification button was tapped.
    func didReceive(action: String, taskID: UUID) {
        NotificationActions.handle(action, taskID: taskID)
    }

    /// The system woke the app.
    func performBackgroundRefresh() async {
        try? await SyncEngine.shared.sync()
        ReminderScheduler.shared.rescheduleAll()
        SyncEngine.shared.schedule()
    }
}
