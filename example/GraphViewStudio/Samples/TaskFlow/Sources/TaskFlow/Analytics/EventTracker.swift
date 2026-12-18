import Foundation

/// Records product events and uploads them in batches.
final class EventTracker {
    static let shared = EventTracker()
    private var buffer: [AnalyticsEvent] = []

    /// Buffers an event; flushes every 20.
    func track(_ name: EventName) {
        guard ConsentStore.shared.allowsAnalytics else { return }
        buffer.append(AnalyticsEvent(name: name, date: Date()))
        if buffer.count >= 20 { flush() }
    }

    /// Uploads the buffer.
    func flush() {
        let batch = buffer
        buffer.removeAll()
        Task { let _: Empty = try await APIClient.shared.send(.events(batch)) }
    }
}

struct AnalyticsEvent: Encodable { let name: EventName; let date: Date }
enum EventName: String, Encodable { case signedIn, signedOut, taskCompleted, taskEdited, projectSaved, syncFinished, appOpened }
