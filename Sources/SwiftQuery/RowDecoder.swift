import Foundation

// MARK: - Row Decoder

/// Decodes a `Row` into any `Decodable` type by bridging through JSON serialization.
///
/// This approach handles all standard Codable patterns including:
/// - Optional properties (missing columns → nil)
/// - Nested Codable types (via JSON columns)
/// - Date decoding (unix timestamps by default)
/// - UUID decoding (string format)
/// - Custom CodingKeys
///
/// Column names must match CodingKey string values.
public enum RowDecoder {

    /// Decodes a single `Row` into the specified `Decodable` type.
    public static func decode<T: Decodable>(_ type: T.Type, from row: Row) throws -> T {
        let dict = row.toDictionary()

        let jsonData: Data
        do {
            jsonData = try JSONSerialization.data(withJSONObject: dict, options: [])
        } catch {
            throw SQLiteError.decode(
                message: "Failed to serialize row to JSON: \(error.localizedDescription)",
                type: String(describing: T.self)
            )
        }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970

        do {
            return try decoder.decode(T.self, from: jsonData)
        } catch {
            throw SQLiteError.decode(
                message: "Failed to decode: \(error.localizedDescription)",
                type: String(describing: T.self)
            )
        }
    }

    /// Decodes an array of `Row` objects into an array of the specified `Decodable` type.
    public static func decodeAll<T: Decodable>(_ type: T.Type, from rows: [Row]) throws -> [T] {
        try rows.map { try decode(type, from: $0) }
    }
}

// MARK: - Encodable → SQLiteValue Helpers

/// Helpers for converting Encodable models into parameter arrays for INSERT/UPDATE.
public enum SQLiteEncoder {

    /// Encodes a `Codable` model into a dictionary of column names → SQLiteValue.
    /// Useful for building dynamic INSERT/UPDATE statements.
    ///
    /// ```swift
    /// let user = User(id: nil, name: "Alice", email: "alice@test.com", age: 30)
    /// let columns = try SQLiteEncoder.encode(user)
    /// // ["name": .text("Alice"), "email": .text("alice@test.com"), "age": .integer(30)]
    /// ```
    public static func encode<T: Encodable>(_ value: T, excluding: Set<String> = []) throws -> [(column: String, value: SQLiteValue)] {
        let data = try JSONEncoder().encode(value)
        guard let dict = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw SQLiteError.decode(message: "Encoding did not produce a dictionary", type: String(describing: T.self))
        }

        return dict.compactMap { key, val in
            guard !excluding.contains(key) else { return nil }
            let sqlVal = anyToSQLiteValue(val)
            return (column: key, value: sqlVal)
        }.sorted(by: { $0.column < $1.column }) // Deterministic ordering
    }

    /// Generates an INSERT statement and parameters from an Encodable model.
    ///
    /// ```swift
    /// let (sql, params) = try SQLiteEncoder.insertSQL(for: user, into: "users", excluding: ["id"])
    /// try db.execute(sql, params)
    /// ```
    public static func insertSQL<T: Encodable>(
        for value: T,
        into table: String,
        excluding: Set<String> = []
    ) throws -> (sql: String, params: [SQLiteValue]) {
        let pairs = try encode(value, excluding: excluding)
        let columns = pairs.map(\.column).joined(separator: ", ")
        let placeholders = pairs.map { _ in "?" }.joined(separator: ", ")
        let sql = "INSERT INTO \(table) (\(columns)) VALUES (\(placeholders))"
        return (sql, pairs.map(\.value))
    }

    /// Generates an UPDATE statement and parameters from an Encodable model.
    ///
    /// ```swift
    /// let (sql, params) = try SQLiteEncoder.updateSQL(for: user, table: "users", whereClause: "id = ?", whereParams: [.int(1)])
    /// try db.execute(sql, params)
    /// ```
    public static func updateSQL<T: Encodable>(
        for value: T,
        table: String,
        excluding: Set<String> = ["id"],
        whereClause: String,
        whereParams: [SQLiteValue]
    ) throws -> (sql: String, params: [SQLiteValue]) {
        let pairs = try encode(value, excluding: excluding)
        let setClause = pairs.map { "\($0.column) = ?" }.joined(separator: ", ")
        let sql = "UPDATE \(table) SET \(setClause) WHERE \(whereClause)"
        return (sql, pairs.map(\.value) + whereParams)
    }

    // MARK: - Private

    private static func anyToSQLiteValue(_ value: Any) -> SQLiteValue {
        switch value {
        case let v as String:       return .text(v)
        case let v as Int:          return .integer(Int64(v))
        case let v as Int64:        return .integer(v)
        case let v as Double:       return .real(v)
        case let v as Float:        return .real(Double(v))
        case let v as Bool:         return .integer(v ? 1 : 0)
        case is NSNull:             return .null
        default:
            // For nested objects, serialize to JSON string
            if let data = try? JSONSerialization.data(withJSONObject: value),
               let str = String(data: data, encoding: .utf8) {
                return .text(str)
            }
            return .text(String(describing: value))
        }
    }
}
