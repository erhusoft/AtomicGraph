import Foundation

/// Shared date formatting for lists and notifications.
enum DateFormatting {
    /// "Today", "Tomorrow" or a short date.
    static func relative(_ date: Date?) -> String {
        guard let date else { return "No date" }
        return RelativeDateTimeFormatter().localizedString(for: date, relativeTo: Date())
    }

    /// A stable key for grouping tasks by day.
    static func dayKey(_ date: Date) -> String {
        return ISO8601DateFormatter().string(from: date).prefix(10).description
    }
}
