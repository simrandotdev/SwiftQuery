import Foundation

// MARK: - Errors

public enum SQLiteError: LocalizedError, Sendable {
    case open(message: String, path: String)
    case prepare(message: String, sql: String)
    case bind(message: String, parameterIndex: Int)
    case execute(message: String)
    case decode(message: String, type: String)
    case migration(message: String, version: Int)
    case transaction(message: String)
    case cloudKit(message: String)
    case notFound(table: String, id: String)

    public var errorDescription: String? {
        switch self {
        case .open(let msg, let path):
            return "Failed to open database at '\(path)': \(msg)"
        case .prepare(let msg, let sql):
            return "Failed to prepare statement '\(sql)': \(msg)"
        case .bind(let msg, let index):
            return "Failed to bind parameter at index \(index): \(msg)"
        case .execute(let msg):
            return "Execution failed: \(msg)"
        case .decode(let msg, let type):
            return "Failed to decode '\(type)': \(msg)"
        case .migration(let msg, let version):
            return "Migration v\(version) failed: \(msg)"
        case .transaction(let msg):
            return "Transaction failed: \(msg)"
        case .cloudKit(let msg):
            return "CloudKit sync error: \(msg)"
        case .notFound(let table, let id):
            return "Record not found in '\(table)' with id '\(id)'"
        }
    }
}
