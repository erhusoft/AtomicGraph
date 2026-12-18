import SwiftUI

/// What an export includes.
struct ExportOptionsScreen: View {
    @State var model = SettingsViewModel()
    @State var includeDone = true

    var body: some View {
        Form {
            Toggle("Include finished tasks", isOn: $includeDone)
            Button("Export now") {
                if let url = try? model.exportData() {
                    Toast.show("Exported to \(url.lastPathComponent)")
                }
            }
        }
    }
}
