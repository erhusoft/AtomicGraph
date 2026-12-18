import Foundation

/// A ring that fills with a project's progress.
struct ProgressRing {
    let value: Double

    /// The ring.
    func render() -> String {
        return String(format: "%.0f%%", value * 100)
    }
}
