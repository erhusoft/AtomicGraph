import SwiftUI

/// Preferences, account and data export.
struct SettingsScreen: View {
    @State var model = SettingsViewModel()
    @State var analytics = false

    var body: some View {
        Form {
            Toggle("Share analytics", isOn: $analytics)
                .onChange(of: analytics) { model.setAnalytics(analytics) }
            Button("Remind me 30 minutes before") { model.setReminderMinutes(30) }
            Button("Export my data") {
                do {
                    let url = try model.exportData()
                    Toast.show("Exported to \(url.lastPathComponent)")
                } catch {
                    Toast.show(AppError.from(error))
                }
            }
            Button("Upgrade to Pro") { PaywallCoordinator.shared.present(for: .sync) }
            NavigationLink("Export settings") { ExportOptionsScreen() }
            Button("Sign out", role: .destructive) { model.signOut() }
        }
    }
}
