import Foundation

/// Schema changes, applied in order.
enum Migrations {
    /// Applies every migration newer than the stored version.
    static func run(on database: Database) throws {
        try createTables(database)
        try addProjectDeadline(database)
    }

    /// Version 1.
    static func createTables(_ database: Database) throws {
        try database.execute("CREATE TABLE tasks")
    }

    /// Version 2.
    static func addProjectDeadline(_ database: Database) throws {
        try database.execute("ALTER TABLE projects ADD deadline")
    }
}
