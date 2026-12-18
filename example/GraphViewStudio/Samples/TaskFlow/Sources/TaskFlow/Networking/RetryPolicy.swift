import Foundation

/// Retries transient failures with exponential backoff.
struct RetryPolicy {
    static let standard = RetryPolicy(attempts: 3)
    let attempts: Int

    /// Runs the body, retrying network errors.
    func run<T>(_ body: () async throws -> T) async throws -> T {
        var lastError: Error?
        for attempt in 0..<attempts {
            do { return try await body() } catch { lastError = error; try await Task.sleep(nanoseconds: delay(attempt)) }
        }
        throw lastError ?? NetworkError.timedOut
    }

    /// Backoff for an attempt.
    func delay(_ attempt: Int) -> UInt64 {
        return UInt64(200_000_000 << attempt)
    }
}
