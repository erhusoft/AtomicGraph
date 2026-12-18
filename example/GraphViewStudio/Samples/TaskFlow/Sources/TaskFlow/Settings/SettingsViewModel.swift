import Foundation

/// The settings screen.
final class SettingsViewModel {
    let preferences = Preferences.shared

    /// Changes the default reminder and reschedules.
    func setReminderMinutes(_ minutes: Int) {
        preferences.defaultReminderMinutes = minutes
        ReminderScheduler.shared.rescheduleAll()
    }

    /// Updates consent.
    func setAnalytics(_ allowed: Bool) {
        ConsentStore.shared.update(allowed)
    }

    /// Signs out and returns to login.
    func signOut() {
        AuthService.shared.signOut()
        AppCoordinator.shared.showLogin()
    }

    /// Exports every task as JSON.
    func exportData() throws -> URL {
        return try DataExporter.export()
    }
}
