import Foundation

/// Reads "tomorrow 9am #work !high" typed in the quick-add field.
enum QuickAddParser {
    /// A task with its date, tags and priority.
    static func parse(_ text: String) -> TaskItem {
        let tags = Tag.parse(text)
        let date = NaturalDate.parse(text)
        return TaskItem(id: UUID(), title: cleanTitle(text), notes: "", dueDate: date, priority: priority(in: text), tags: tags, isDone: false, projectID: nil)
    }

    /// The title without the tokens.
    static func cleanTitle(_ text: String) -> String {
        return text
    }

    /// `!high` and friends.
    static func priority(in text: String) -> TaskItem.Priority {
        return text.contains("!high") ? .high : .normal
    }
}
