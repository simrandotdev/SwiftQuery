import Foundation
import SQLite3

// MARK: - Statement

/// A prepared SQLite statement with safe parameter binding.
/// Always use parameterized queries (`?` placeholders) instead of string interpolation.
final class Statement {
    private let handle: OpaquePointer
    private let db: OpaquePointer

    init(db: OpaquePointer, sql: String) throws {
        var stmt: OpaquePointer?
        let result = sqlite3_prepare_v2(db, sql, -1, &stmt, nil)
        guard result == SQLITE_OK, let prepared = stmt else {
            let message = String(cString: sqlite3_errmsg(db))
            throw SQLiteError.prepare(message: message, sql: sql)
        }
        self.handle = prepared
        self.db = db
    }

    deinit {
        sqlite3_finalize(handle)
    }

    // MARK: - Binding

    /// Binds an array of `SQLiteValue` parameters to the statement's `?` placeholders.
    func bind(_ parameters: [SQLiteValue]) throws {
        sqlite3_reset(handle)
        sqlite3_clear_bindings(handle)

        for (index, param) in parameters.enumerated() {
            let position = Int32(index + 1) // SQLite bindings are 1-indexed
            let result: Int32

            switch param {
            case .null:
                result = sqlite3_bind_null(handle, position)
            case .integer(let value):
                result = sqlite3_bind_int64(handle, position, value)
            case .real(let value):
                result = sqlite3_bind_double(handle, position, value)
            case .text(let value):
                result = sqlite3_bind_text(handle, position, value, -1, Self.sqliteTransient)
            case .blob(let value):
                result = value.withUnsafeBytes { ptr in
                    sqlite3_bind_blob(handle, position, ptr.baseAddress, Int32(value.count), Self.sqliteTransient)
                }
            }

            guard result == SQLITE_OK else {
                let message = String(cString: sqlite3_errmsg(db))
                throw SQLiteError.bind(message: message, parameterIndex: index)
            }
        }
    }

    // MARK: - Execution

    /// Executes a non-returning statement (INSERT, UPDATE, DELETE, CREATE, etc.).
    @discardableResult
    func execute() throws -> StatementResult {
        let result = sqlite3_step(handle)
        guard result == SQLITE_DONE else {
            let message = String(cString: sqlite3_errmsg(db))
            throw SQLiteError.execute(message: message)
        }
        let changes = Int(sqlite3_changes(db))
        let lastInsertId = sqlite3_last_insert_rowid(db)
        return StatementResult(changedRows: changes, lastInsertRowId: lastInsertId)
    }

    /// Executes a query and returns all result rows.
    func query() throws -> [Row] {
        let columnCount = Int(sqlite3_column_count(handle))

        // Build column names
        var columns = [String]()
        columns.reserveCapacity(columnCount)
        for i in 0..<columnCount {
            let name = String(cString: sqlite3_column_name(handle, Int32(i)))
            columns.append(name)
        }

        // Step through rows
        var rows = [Row]()
        while true {
            let stepResult = sqlite3_step(handle)

            if stepResult == SQLITE_ROW {
                var values = [SQLiteValue]()
                values.reserveCapacity(columnCount)

                for i in 0..<Int32(columnCount) {
                    let colType = sqlite3_column_type(handle, i)
                    let value: SQLiteValue

                    switch colType {
                    case SQLITE_NULL:
                        value = .null
                    case SQLITE_INTEGER:
                        value = .integer(sqlite3_column_int64(handle, i))
                    case SQLITE_FLOAT:
                        value = .real(sqlite3_column_double(handle, i))
                    case SQLITE_TEXT:
                        value = .text(String(cString: sqlite3_column_text(handle, i)))
                    case SQLITE_BLOB:
                        let byteCount = Int(sqlite3_column_bytes(handle, i))
                        if byteCount > 0, let ptr = sqlite3_column_blob(handle, i) {
                            value = .blob(Data(bytes: ptr, count: byteCount))
                        } else {
                            value = .blob(Data())
                        }
                    default:
                        value = .null
                    }

                    values.append(value)
                }

                rows.append(Row(columns: columns, values: values))
            } else if stepResult == SQLITE_DONE {
                break
            } else {
                let message = String(cString: sqlite3_errmsg(db))
                throw SQLiteError.execute(message: message)
            }
        }

        return rows
    }

    // MARK: - Helpers

    /// SQLITE_TRANSIENT tells SQLite to copy the data immediately
    private static let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
}

// MARK: - Statement Result

public struct StatementResult: Sendable {
    /// Number of rows changed by the statement.
    public let changedRows: Int
    /// The rowid of the last inserted row (for INSERT statements).
    public let lastInsertRowId: Int64
}
