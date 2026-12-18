import Foundation

/// Colors, fonts and spacing of the app.
enum Theme {
    /// The color of a priority badge.
    static func color(for priority: TaskItem.Priority) -> String {
        switch priority { case .urgent: return "#E5484D" default: return "#8B93A3" }
    }

    /// Switches between light, dark and system.
    static func apply(_ name: String) {
        Preferences.shared.theme = name
    }
}
