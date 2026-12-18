import Foundation

/// Whether the user agreed to analytics.
final class ConsentStore {
    static let shared = ConsentStore()
    var allowsAnalytics = false

    /// Saves the choice.
    func update(_ allowed: Bool) {
        allowsAnalytics = allowed
    }
}
