import Foundation

/// WIP: suggests due dates from the user's habits. Behind the `aiSuggestions` flag.
final class SmartSuggestions {
    static let shared = SmartSuggestions()

    /// TODO: replace the heuristic with the model.
    func suggestDueDate(for task: TaskItem) -> Date? {
        guard FeatureGate.isEnabled(.aiSuggestions, for: .pro) else { return nil }
        let history = (try? TaskRepository.shared.all(matching: TaskFilter(status: .done, projectID: task.projectID, tags: [], query: ""))) ?? []
        return HabitModel.predict(from: history)
    }

    /// TODO: not wired to the UI yet.
    func suggestTags(for title: String) -> [Tag] {
        return Tag.parse(title)
    }
}
