import Foundation

/// A route of the API with its method, path and body.
struct Endpoint {
    let method: String
    let path: String
    var body: Data?
    var query: [String: String]

    /// Tasks changed since a date.
    static func tasks(since: Date?) -> Endpoint {
        return Endpoint(method: "GET", path: "/tasks", body: nil, query: [:])
    }

    /// Creates or updates a task.
    static func saveTask(_ task: TaskItem) -> Endpoint {
        return Endpoint(method: "PUT", path: "/tasks", body: try? JSONEncoder().encode(task.id), query: [:])
    }

    /// Every project of the user.
    static func projects() -> Endpoint {
        return Endpoint(method: "GET", path: "/projects", body: nil, query: [:])
    }

    /// Exchanges credentials for tokens.
    static func login(email: String, password: String) -> Endpoint {
        return Endpoint(method: "POST", path: "/auth/login", body: nil, query: [:])
    }

    /// Exchanges a refresh token.
    static func refresh(token: String) -> Endpoint {
        return Endpoint(method: "POST", path: "/auth/refresh", body: nil, query: [:])
    }

    /// Uploads analytics events.
    static func events(_ batch: [AnalyticsEvent]) -> Endpoint {
        return Endpoint(method: "POST", path: "/events", body: nil, query: [:])
    }
}
