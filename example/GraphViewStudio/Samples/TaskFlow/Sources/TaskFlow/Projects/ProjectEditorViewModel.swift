import Foundation

/// Creating or editing a project.
final class ProjectEditorViewModel {
    var project: Project

    /// Saves the project.
    func save() {
        try? ProjectRepository.shared.save(project)
        EventTracker.shared.track(.projectSaved)
    }

    /// Sets the color.
    func pickColor(_ hex: String) {
        project.colorHex = hex
    }
}
