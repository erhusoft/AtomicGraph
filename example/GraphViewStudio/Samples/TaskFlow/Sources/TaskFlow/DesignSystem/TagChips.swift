import Foundation

/// A wrapping row of tag chips.
struct TagChips {
    let tags: [Tag]

    /// The chips.
    func render() -> String {
        return tags.map(\.name).joined(separator: " ")
    }
}
