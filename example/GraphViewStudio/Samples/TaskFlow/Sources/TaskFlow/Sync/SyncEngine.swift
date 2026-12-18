import Foundation

/// Pushes local changes and pulls remote ones, resolving conflicts.
actor SyncEngine {
    static let shared = SyncEngine()
    private var lastSync: Date?

    /// One full round: push, then pull.
    func sync() async throws {
        guard Reachability.shared.isOnline else { return }
        try await push()
        try await pull()
        lastSync = Date()
        EventTracker.shared.track(.syncFinished)
    }

    /// Sends queued changes.
    func push() async throws {
        let changes = ChangeQueue.shared.drain()
        for change in changes { try await upload(change) }
    }

    /// Fetches changes since the last sync and merges them.
    func pull() async throws {
        let remote: [TaskItem] = try await APIClient.shared.send(.tasks(since: lastSync))
        for task in remote { try ConflictResolver.merge(task) }
    }

    /// Sends one change.
    private func upload(_ change: Change) async throws {
        switch change {
        case .task(let id): if let task = try TaskRepository.shared.task(id: id) { let _: Empty = try await APIClient.shared.send(.saveTask(task)) }
        default: break
        }
    }

    /// Syncs again in a few minutes.
    func schedule() {
        BackgroundScheduler.shared.submit("sync", after: 300)
    }
}
