import Foundation

/// A label the user puts on tasks.
struct Tag {
    let name: String
    let colorHex: String

    /// Reads `#tags` typed in a task title.
    static func parse(_ text: String) -> [Tag] {
        return text.split(separator: " ").filter { $0.hasPrefix("#") }.map { Tag(name: String($0.dropFirst()), colorHex: "#888888") }
    }
}
