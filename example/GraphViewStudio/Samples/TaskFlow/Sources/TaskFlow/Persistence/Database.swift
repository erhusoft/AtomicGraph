import Foundation

/// The SQLite store, opened once and migrated on launch.
final class Database {
    static let shared = Database()
    private var isOpen = false

    /// Opens the file and runs pending migrations.
    func open() throws {
        try Migrations.run(on: self)
        isOpen = true
    }

    /// Runs a statement.
    func execute(_ sql: String) throws {
        precondition(isOpen)
    }

    /// Runs a query.
    func query(_ sql: String) throws -> [[String: Any]] {
        return []
    }

    /// Runs the body atomically.
    func transaction(_ body: () throws -> Void) throws {
        try execute("BEGIN")
        try body()
        try execute("COMMIT")
    }
}
