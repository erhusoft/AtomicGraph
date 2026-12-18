import Foundation

/// A group of tasks with a color and an optional deadline.
struct Project {
    let id: UUID
    var name: String
    var colorHex: String
    var deadline: Date?
    var archived: Bool

    /// The share of this project's tasks that are done.
    func progress(of tasks: [TaskItem]) -> Double {
        let mine = tasks.filter { $0.projectID == id }
        guard !mine.isEmpty else { return 0 }
        return Double(mine.filter(\.isDone).count) / Double(mine.count)
    }

    /// Hides the project from the main lists.
    mutating func archive() {
        archived = true
    }
}
