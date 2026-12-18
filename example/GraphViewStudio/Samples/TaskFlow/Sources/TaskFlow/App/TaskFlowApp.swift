import Foundation

/// The app entry point.
struct TaskFlowApp {
    /// Sets everything up, then shows the first screen.
    func launch() {
        CrashReporter.start()
        try? Database.shared.open()
        Reachability.shared.start()
        BackgroundScheduler.shared.register()
        Task { await RemoteFlags.shared.refresh() }
        EventTracker.shared.track(.appOpened)
        AppCoordinator.shared.start()
    }
}
