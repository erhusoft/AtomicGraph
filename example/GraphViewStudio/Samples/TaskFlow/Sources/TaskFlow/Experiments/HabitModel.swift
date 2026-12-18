import Foundation

/// WIP: a tiny on-device model of when the user finishes tasks.
enum HabitModel {
    /// The most common completion hour, applied to tomorrow.
    static func predict(from history: [TaskItem]) -> Date? {
        guard !history.isEmpty else { return nil }
        return NaturalDate.parse("tomorrow")
    }

    /// TODO: persist the weights.
    static func train(on history: [TaskItem]) {
        _ = history
    }
}
