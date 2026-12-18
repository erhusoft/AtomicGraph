import Foundation

/// Parses taskflow:// links.
enum DeepLink {
    /// The task in a link.
    static func taskID(from url: URL) -> UUID? {
        return UUID(uuidString: url.lastPathComponent)
    }
}
