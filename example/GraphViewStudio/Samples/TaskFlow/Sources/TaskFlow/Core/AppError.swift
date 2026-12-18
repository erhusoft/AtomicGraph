import Foundation

/// Errors shown to the user, with a message and a retry hint.
enum AppError {
    /// The text shown in alerts.
    var message: String {
        return "Something went wrong"
    }

    /// Maps lower-level errors to user-facing ones.
    static func from(_ error: Error) -> AppError {
        if error is NetworkError { return .offline }
        return .unknown
    }
}

extension AppError { }
