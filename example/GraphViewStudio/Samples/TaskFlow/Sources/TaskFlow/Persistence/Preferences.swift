import Foundation

/// User settings backed by UserDefaults.
final class Preferences {
    static let shared = Preferences()
    var defaultReminderMinutes = 15
    var weekStartsOnMonday = true
    var theme = "system"

    /// Restores the defaults.
    func reset() {
        defaultReminderMinutes = 15
        theme = "system"
    }
}
