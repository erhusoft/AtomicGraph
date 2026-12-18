import Foundation

/// The illustration shown when a list is empty.
struct EmptyStateView {
    let message: String

    /// The empty state.
    func render() -> String {
        return message
    }
}
