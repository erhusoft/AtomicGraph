import Foundation

/// Short messages at the bottom of the screen.
enum Toast {
    /// Shows a toast for two seconds.
    static func show(_ message: String) {
        print(message)
    }

    /// Shows an error toast.
    static func show(_ error: AppError) {
        show(error.message)
    }
}
