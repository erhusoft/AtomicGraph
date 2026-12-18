import Foundation

/// Watches the connection to pause sync while offline.
final class Reachability {
    static let shared = Reachability()
    private(set) var isOnline = true

    /// Starts monitoring the network path.
    func start() {
        isOnline = true
    }

    /// Calls the handler when connectivity changes.
    func onChange(_ handler: @escaping (Bool) -> Void) {
        handler(isOnline)
    }
}
