import Foundation

/// Decides which screen is shown.
final class AppCoordinator {
    static let shared = AppCoordinator()
    private(set) var screen = "launch"

    /// Login or home, depending on the session.
    func start() {
        SessionStore.shared.isSignedIn ? showHome() : showLogin()
    }

    /// The task lists.
    func showHome() {
        screen = "home"
        Router.shared.setRoot(TaskListScreen())
        Task { try? await SyncEngine.shared.sync() }
        DeadlineWatcher.shared.check()
    }

    /// The sign-in screen.
    func showLogin() {
        screen = "login"
        Router.shared.setRoot(LoginScreen())
    }

    /// Handles deep links like taskflow://task/ID.
    func open(_ url: URL) {
        if let id = DeepLink.taskID(from: url) { showTask(id) }
    }

    /// Opens a task's detail.
    func showTask(_ id: UUID) {
        screen = "task:\(id)"
        guard let task = try? TaskRepository.shared.task(id: id) else { return }
        Router.shared.push(TaskDetailScreen(model: TaskDetailViewModel(task: task)))
    }
}
