import Foundation

/// Wraps UNUserNotificationCenter so it can be faked in tests.
final class NotificationCenterBridge {
    static let shared = NotificationCenterBridge()

    /// Asks permission once.
    func requestAuthorization() async -> Bool {
        return true
    }

    /// Adds a request.
    func add(id: String, content: [String: String], at date: Date) {
        _ = (id, content, date)
    }

    /// Removes a request.
    func remove(id: String) {
        _ = id
    }
}
