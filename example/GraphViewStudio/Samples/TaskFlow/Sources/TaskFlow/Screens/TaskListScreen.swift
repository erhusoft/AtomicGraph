import SwiftUI

/// Today's tasks, grouped by day.
struct TaskListScreen: View {
    @State var model = TaskListViewModel()
    @State var quickAdd = ""
    @State var showSettings = false

    var body: some View {
        List {
            TextField("Add a task", text: $quickAdd)
                .onSubmit {
                    let task = QuickAddParser.parse(quickAdd)
                    if task.title.isEmpty { return }
                    try? TaskRepository.shared.save(task)
                    ReminderScheduler.shared.schedule(for: task)
                    model.load()
                }
            ForEach(model.sections, id: \.title) { section in
                ForEach(section.tasks, id: \.id) { task in
                    Text(task.title)
                        .onTapGesture { AppCoordinator.shared.showTask(task.id) }
                        .onLongPressGesture { model.toggle(task) }
                }
            }
            .onDelete { offsets in
                for section in model.sections {
                    for task in section.tasks { model.delete(task) }
                }
            }
        }
        .toolbar {
            Button("Settings") { showSettings = true }
        }
        .sheet(isPresented: $showSettings) { SettingsScreen() }
        .task { model.load() }
        .refreshable { await model.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in model.load() }
    }
}
