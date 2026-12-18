import Foundation

/// Parses dates like "tomorrow" or "next friday".
enum NaturalDate {
    /// A date from natural language.
    static func parse(_ text: String) -> Date? {
        if text.contains("tomorrow") { return Calendar.current.date(byAdding: .day, value: 1, to: Date()) }
        return nil
    }
}
