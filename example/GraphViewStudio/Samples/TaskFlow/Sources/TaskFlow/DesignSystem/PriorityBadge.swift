import Foundation

/// A small colored badge for a priority.
struct PriorityBadge {
    let priority: TaskItem.Priority

    /// The badge.
    func render() -> String {
        return Theme.color(for: priority)
    }
}
