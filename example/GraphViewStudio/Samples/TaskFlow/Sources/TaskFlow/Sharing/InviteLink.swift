import Foundation

/// Builds and reads taskflow://invite links.
enum InviteLink {
    /// A link that joins the project.
    static func make(for project: Project) -> URL {
        return URL(string: "taskflow://invite/\(project.id)")!
    }

    /// The project in a link.
    static func projectID(from url: URL) -> UUID? {
        return DeepLink.taskID(from: url)
    }
}
