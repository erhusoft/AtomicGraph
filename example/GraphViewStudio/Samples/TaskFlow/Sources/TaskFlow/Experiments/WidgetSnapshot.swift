import Foundation

/// WIP: the data the home-screen widget shows.
struct WidgetSnapshot {
    let tasks: [TaskItem]

    /// Today's first five tasks.
    static func make() -> WidgetSnapshot {
        let tasks = (try? TaskRepository.shared.all(matching: TaskFilter.today())) ?? []
        return WidgetSnapshot(tasks: Array(TaskGrouping.sortByPriority(tasks).prefix(5)))
    }
}
