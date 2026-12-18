import Foundation

/// Feature flags fetched at launch.
final class RemoteFlags {
    static let shared = RemoteFlags()
    private var flags: [String: Bool] = [:]

    /// A flag, when the server set it.
    func value(for key: String) -> Bool? {
        return flags[key]
    }

    /// Fetches the flags.
    func refresh() async {
        flags = (try? await APIClient.shared.send(Endpoint(method: "GET", path: "/flags", body: nil, query: [:]))) ?? [:]
    }
}
