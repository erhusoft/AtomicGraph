import Foundation

/// Build environment: API host and flags.
struct Environment {
    static let current = Environment(apiURL: URL(string: "https://api.taskflow.dev")!, isDebug: true)
    let apiURL: URL
    let isDebug: Bool
}
