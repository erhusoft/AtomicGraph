import Foundation

/// Changes made offline, waiting to be pushed.
final class ChangeQueue {
    static let shared = ChangeQueue()
    private var pending: [Change] = []

    /// Adds a change, dropping older ones for the same item.
    func enqueue(_ change: Change) {
        pending.removeAll { $0.key == change.key }
        pending.append(change)
    }

    /// Takes every pending change.
    func drain() -> [Change] {
        defer { pending.removeAll() }
        return pending
    }
}

enum Change { case task(UUID), deletedTask(UUID), project(UUID)
    var key: String { "\(self)" }
}
struct Empty: Decodable {}
