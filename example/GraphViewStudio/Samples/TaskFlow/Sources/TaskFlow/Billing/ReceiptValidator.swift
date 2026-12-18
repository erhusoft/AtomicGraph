import Foundation

/// Checks receipts with the server.
enum ReceiptValidator {
    /// The receipt on disk.
    static func current() -> Data {
        return Data()
    }

    /// The plan the receipt grants.
    static func plan(from receipt: Data) async -> Plan {
        let reply: [String: String]? = try? await APIClient.shared.send(Endpoint(method: "POST", path: "/receipts", body: receipt, query: [:]))
        return Plan(rawValue: reply?["plan"] ?? "free") ?? .free
    }
}
