import Foundation

// MARK: - Migration Protocol

/// Define a migration by conforming to this protocol.
///
/// ```swift
/// struct CreateUsersTable: Migration {
///     let version = 1
///
///     func up(db: Database) throws {
///         try db.execute("""
///             CREATE TABLE users (
///                 id INTEGER PRIMARY KEY AUTOINCREMENT,
///                 name TEXT NOT NULL,
///                 email TEXT UNIQUE NOT NULL,
///                 created_at REAL NOT NULL DEFAULT (strftime('%s', 'now'))
///             )
///         """)
///     }
///
///     func down(db: Database) throws {
///         try db.execute("DROP TABLE IF EXISTS users")
///     }
/// }
/// ```
public protocol Migration {
    /// Unique, monotonically increasing version number.
    var version: Int { get }

    /// A human-readable description of what this migration does.
    var name: String { get }

    /// Apply the migration (create tables, add columns, etc.).
    func up(db: Database) throws

    /// Reverse the migration (drop tables, remove columns, etc.).
    func down(db: Database) throws
}

extension Migration {
    public var name: String { String(describing: type(of: self)) }
}

// MARK: - Migration Runner

/// Manages schema migrations, tracking applied versions in a `_migrations` table.
///
/// ```swift
/// let migrator = MigrationRunner(db: db)
/// try migrator.run([
///     CreateUsersTable(),
///     CreatePostsTable(),
///     AddUserAvatarColumn(),
/// ])
/// ```
public final class MigrationRunner {

    private let db: Database

    public init(db: Database) {
        self.db = db
    }

    // MARK: - Run Migrations

    /// Applies all pending migrations in version order.
    /// Migrations already applied (tracked in `_migrations` table) are skipped.
    /// Each migration runs inside its own transaction for atomicity.
    public func run(_ migrations: [Migration]) throws {
        try ensureMigrationsTable()

        let applied = try appliedVersions()
        let pending = migrations
            .filter { !applied.contains($0.version) }
            .sorted(by: { $0.version < $1.version })

        for migration in pending {
            try db.transaction {
                do {
                    try migration.up(db: db)
                    try db.execute(
                        "INSERT INTO _migrations (version, name, applied_at) VALUES (?, ?, ?)",
                        [.int(migration.version), .string(migration.name), .date(Date())]
                    )
                } catch {
                    throw SQLiteError.migration(
                        message: "\(migration.name): \(error.localizedDescription)",
                        version: migration.version
                    )
                }
            }
        }
    }

    // MARK: - Rollback

    /// Rolls back the most recently applied migration.
    public func rollbackLast(_ migrations: [Migration]) throws {
        try ensureMigrationsTable()

        let applied = try appliedVersions()
        guard let lastVersion = applied.max() else { return }

        guard let migration = migrations.first(where: { $0.version == lastVersion }) else {
            throw SQLiteError.migration(message: "Migration v\(lastVersion) not found in provided list", version: lastVersion)
        }

        try db.transaction {
            try migration.down(db: db)
            try db.execute("DELETE FROM _migrations WHERE version = ?", [.int(lastVersion)])
        }
    }

    /// Rolls back to a specific version (exclusive — the target version stays applied).
    public func rollbackTo(version targetVersion: Int, migrations: [Migration]) throws {
        try ensureMigrationsTable()

        let applied = try appliedVersions().sorted(by: >)
        let toRollback = applied.filter { $0 > targetVersion }

        for ver in toRollback {
            guard let migration = migrations.first(where: { $0.version == ver }) else {
                throw SQLiteError.migration(message: "Migration v\(ver) not found", version: ver)
            }
            try db.transaction {
                try migration.down(db: db)
                try db.execute("DELETE FROM _migrations WHERE version = ?", [.int(ver)])
            }
        }
    }

    // MARK: - Status

    /// Returns the set of already-applied migration version numbers.
    public func appliedVersions() throws -> Set<Int> {
        let rows = try db.queryRows("SELECT version FROM _migrations ORDER BY version")
        return Set(rows.compactMap { $0.int("version") })
    }

    /// Returns the current (highest applied) schema version, or 0 if none.
    public func currentVersion() throws -> Int {
        try db.scalar("SELECT MAX(version) FROM _migrations").map { Int($0) } ?? 0
    }

    /// Returns a list of pending migrations that haven't been applied yet.
    public func pendingMigrations(_ migrations: [Migration]) throws -> [Migration] {
        let applied = try appliedVersions()
        return migrations
            .filter { !applied.contains($0.version) }
            .sorted(by: { $0.version < $1.version })
    }

    // MARK: - Private

    private func ensureMigrationsTable() throws {
        try db.execute("""
            CREATE TABLE IF NOT EXISTS _migrations (
                version INTEGER PRIMARY KEY,
                name TEXT NOT NULL,
                applied_at REAL NOT NULL
            )
        """)
    }
}
