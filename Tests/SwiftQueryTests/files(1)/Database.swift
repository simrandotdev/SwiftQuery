import Foundation
import SQLite3

// MARK: - Database

/// The primary interface to a SQLite database. Thread-safe via a serial dispatch queue.
///
/// All queries use parameterized bindings (`?` placeholders) to prevent SQL injection.
///
/// ```swift
/// let db = try Database(path: "myapp.db")
///
/// // Safe parameterized query
/// let users: [User] = try db.query("SELECT * FROM users WHERE age > ?", [.int(18)])
///
/// // Insert
/// try db.execute("INSERT INTO users (name, age) VALUES (?, ?)", [.string("Simran"), .int(28)])
/// ```
public final class Database: @unchecked Sendable {

    private var handle: OpaquePointer?
    private let queue = DispatchQueue(label: "com.sqliteswift.db", qos: .userInitiated)
    public let path: String

    // MARK: - Lifecycle

    /// Opens (or creates) a database at the given file path.
    /// Pass `:memory:` for an in-memory database.
    public init(path: String) throws {
        self.path = path
        let result = sqlite3_open_v2(
            path, &handle,
            SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX,
            nil
        )
        guard result == SQLITE_OK, handle != nil else {
            let msg = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "unknown"
            throw SQLiteError.open(message: msg, path: path)
        }

        // Enable WAL mode for better concurrent read performance
        try executeRaw("PRAGMA journal_mode = WAL")
        try executeRaw("PRAGMA foreign_keys = ON")
    }

    /// Opens an in-memory database.
    public convenience init() throws {
        try self.init(path: ":memory:")
    }

    deinit {
        if let handle { sqlite3_close_v2(handle) }
    }

    // MARK: - Default Database Path

    /// Returns a path in the app's Documents directory.
    public static func defaultPath(named name: String) -> String {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        return docs.appendingPathComponent("\(name).sqlite").path
    }

    // MARK: - Raw Execute (no return)

    /// Executes raw SQL without bindings. Use only for DDL / PRAGMA statements.
    @discardableResult
    private func executeRaw(_ sql: String) throws -> Int32 {
        var errMsg: UnsafeMutablePointer<CChar>?
        let result = sqlite3_exec(handle, sql, nil, nil, &errMsg)
        if let errMsg {
            let msg = String(cString: errMsg)
            sqlite3_free(errMsg)
            throw SQLiteError.execute(message: msg)
        }
        return result
    }

    // MARK: - Execute (INSERT, UPDATE, DELETE)

    /// Executes a parameterized statement that does not return rows.
    ///
    /// ```swift
    /// let result = try db.execute(
    ///     "INSERT INTO users (name, email) VALUES (?, ?)",
    ///     [.string("Alice"), .string("alice@example.com")]
    /// )
    /// print("Inserted row id: \(result.lastInsertRowId)")
    /// ```
    @discardableResult
    public func execute(_ sql: String, _ params: [SQLiteValue] = []) throws -> StatementResult {
        try queue.sync {
            let stmt = try Statement(db: handle!, sql: sql)
            try stmt.bind(params)
            return try stmt.execute()
        }
    }

    // MARK: - Query (SELECT) → Rows

    /// Executes a parameterized query and returns raw `Row` results.
    ///
    /// ```swift
    /// let rows = try db.queryRows("SELECT * FROM users WHERE active = ?", [.bool(true)])
    /// for row in rows {
    ///     print(row.string("name"), row.int("age"))
    /// }
    /// ```
    public func queryRows(_ sql: String, _ params: [SQLiteValue] = []) throws -> [Row] {
        try queue.sync {
            let stmt = try Statement(db: handle!, sql: sql)
            try stmt.bind(params)
            return try stmt.query()
        }
    }

    // MARK: - Query → Decodable Models

    /// Executes a parameterized query and decodes each row into a `Decodable` model.
    ///
    /// ```swift
    /// struct User: Codable {
    ///     let id: Int
    ///     let name: String
    ///     let email: String?
    /// }
    ///
    /// let users: [User] = try db.query("SELECT * FROM users WHERE age > ?", [.int(18)])
    /// ```
    public func query<T: Decodable>(_ sql: String, _ params: [SQLiteValue] = []) throws -> [T] {
        let rows = try queryRows(sql, params)
        return try rows.map { row in
            try RowDecoder.decode(T.self, from: row)
        }
    }

    /// Executes a query and returns the first result decoded, or nil.
    public func queryOne<T: Decodable>(_ sql: String, _ params: [SQLiteValue] = []) throws -> T? {
        let results: [T] = try query(sql, params)
        return results.first
    }

    /// Executes a query and returns the first result, or throws `.notFound`.
    public func queryFirst<T: Decodable>(_ sql: String, _ params: [SQLiteValue] = [], table: String = "unknown") throws -> T {
        guard let result: T = try queryOne(sql, params) else {
            throw SQLiteError.notFound(table: table, id: "query returned no results")
        }
        return result
    }

    // MARK: - Scalar Queries

    /// Returns a single integer value (e.g., COUNT, MAX, etc.).
    public func scalar(_ sql: String, _ params: [SQLiteValue] = []) throws -> Int64? {
        let rows = try queryRows(sql, params)
        return rows.first?.int64(rows.first?.columns.first ?? "")
    }

    /// Returns a single boolean value.
    public func scalarBool(_ sql: String, _ params: [SQLiteValue] = []) throws -> Bool {
        (try scalar(sql, params) ?? 0) != 0
    }

    // MARK: - Transactions

    /// Executes a block within a SAVEPOINT transaction.
    /// Automatically commits on success, rolls back on error.
    ///
    /// ```swift
    /// try db.transaction {
    ///     try db.execute("INSERT INTO orders (user_id) VALUES (?)", [.int(1)])
    ///     try db.execute("UPDATE inventory SET stock = stock - 1 WHERE item_id = ?", [.int(42)])
    /// }
    /// ```
    public func transaction(_ block: () throws -> Void) throws {
        let savepointName = "sp_\(UUID().uuidString.prefix(8))"
        try execute("SAVEPOINT \(savepointName)")
        do {
            try block()
            try execute("RELEASE SAVEPOINT \(savepointName)")
        } catch {
            try execute("ROLLBACK TO SAVEPOINT \(savepointName)")
            throw SQLiteError.transaction(message: error.localizedDescription)
        }
    }

    // MARK: - Batch Insert

    /// Efficiently inserts multiple rows in a single transaction.
    ///
    /// ```swift
    /// try db.batchInsert(
    ///     "INSERT INTO tags (name) VALUES (?)",
    ///     parameterSets: [
    ///         [.string("swift")],
    ///         [.string("ios")],
    ///         [.string("sqlite")]
    ///     ]
    /// )
    /// ```
    public func batchInsert(_ sql: String, parameterSets: [[SQLiteValue]]) throws {
        try transaction {
            for params in parameterSets {
                try execute(sql, params)
            }
        }
    }

    // MARK: - Upsert Helper

    /// Convenience for INSERT OR REPLACE.
    @discardableResult
    public func upsert(_ sql: String, _ params: [SQLiteValue] = []) throws -> StatementResult {
        try execute(sql, params)
    }

    // MARK: - Table Exists

    public func tableExists(_ name: String) throws -> Bool {
        try scalarBool(
            "SELECT COUNT(*) FROM sqlite_master WHERE type='table' AND name=?",
            [.string(name)]
        )
    }
}
