import Foundation

/// Schedules background refresh tasks.
final class BackgroundScheduler {
    static let shared = BackgroundScheduler()

    /// Requests a background run.
    func submit(_ identifier: String, after seconds: TimeInterval) {
        _ = identifier
    }

    /// Registers the handlers at launch.
    func register() {
        submit("sync", after: 900)
    }
}
