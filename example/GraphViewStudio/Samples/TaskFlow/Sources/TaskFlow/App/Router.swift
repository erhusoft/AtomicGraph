import Foundation

/// Shows screens: the root, a pushed screen, a presented one.
final class Router {
    static let shared = Router()
    private(set) var stack: [Any] = []
    private(set) var presented: Any?

    /// Replaces everything with `screen`.
    func setRoot(_ screen: Any) {
        stack = [screen]
        presented = nil
    }

    /// Shows `screen` on top of the current one.
    func push(_ screen: Any) {
        stack.append(screen)
    }

    /// Shows `screen` over everything, as a sheet.
    func present(_ screen: Any) {
        presented = screen
    }

    /// Closes the presented screen.
    func dismiss() {
        presented = nil
    }
}
