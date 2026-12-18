import SwiftUI

/// Editing one task: title, date, tags and suggestions.
struct TaskDetailScreen: View {
    @State var model: TaskDetailViewModel

    var body: some View {
        Form {
            TextField("Title", text: $model.task.title)
                .onChange(of: model.task.title) { model.addTags(from: model.task.title) }
            Button("Suggest a date") {
                if let date = SmartSuggestions.shared.suggestDueDate(for: model.task) {
                    model.setDueDate(date)
                } else {
                    Toast.show("No suggestion yet")
                }
            }
            Button("Save") {
                model.save()
                AppCoordinator.shared.showHome()
            }
        }
        .onDisappear {
            if model.isDirty { model.save() }
        }
    }
}
