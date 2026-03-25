import Foundation

// MARK: - Row

/// Represents a single row returned from a SQLite query.
/// Provides typed accessors and dictionary conversion for Codable mapping.
public struct Row: Sendable {
    public let columns: [String]
    public let values: [SQLiteValue]

    private let columnIndex: [String: Int]

    public init(columns: [String], values: [SQLiteValue]) {
        self.columns = columns
        self.values = values
        var index = [String: Int]()
        for (i, col) in columns.enumerated() {
            index[col] = i
        }
        self.columnIndex = index
    }

    // MARK: - Subscript Access

    public subscript(column: String) -> SQLiteValue? {
        guard let idx = columnIndex[column] else { return nil }
        return values[idx]
    }

    public subscript(index: Int) -> SQLiteValue {
        values[index]
    }

    // MARK: - Typed Getters

    public func int(_ column: String) -> Int? {
        guard let val = self[column] else { return nil }
        if case .integer(let v) = val { return Int(v) }
        return nil
    }

    public func int64(_ column: String) -> Int64? {
        guard let val = self[column] else { return nil }
        if case .integer(let v) = val { return v }
        return nil
    }

    public func string(_ column: String) -> String? {
        guard let val = self[column] else { return nil }
        if case .text(let v) = val { return v }
        return nil
    }

    public func double(_ column: String) -> Double? {
        guard let val = self[column] else { return nil }
        switch val {
        case .real(let v): return v
        case .integer(let v): return Double(v)
        default: return nil
        }
    }

    public func bool(_ column: String) -> Bool? {
        guard let intVal = int(column) else { return nil }
        return intVal != 0
    }

    public func data(_ column: String) -> Data? {
        guard let val = self[column] else { return nil }
        if case .blob(let v) = val { return v }
        return nil
    }

    public func date(_ column: String) -> Date? {
        guard let interval = double(column) else { return nil }
        return Date(timeIntervalSince1970: interval)
    }

    public func uuid(_ column: String) -> UUID? {
        guard let str = string(column) else { return nil }
        return UUID(uuidString: str)
    }

    public func isNull(_ column: String) -> Bool {
        guard let val = self[column] else { return true }
        if case .null = val { return true }
        return false
    }

    // MARK: - Dictionary Conversion (for Codable decoding)

    /// Converts the row to a `[String: Any]` dictionary suitable for JSON serialization.
    public func toDictionary() -> [String: Any] {
        var dict = [String: Any]()
        for (col, val) in zip(columns, values) {
            switch val {
            case .null:
                // Explicitly skip nulls so JSONDecoder treats missing keys as nil
                break
            case .integer(let v):
                dict[col] = v
            case .real(let v):
                dict[col] = v
            case .text(let v):
                dict[col] = v
            case .blob(let v):
                dict[col] = v.base64EncodedString()
            }
        }
        return dict
    }
}

// MARK: - CustomStringConvertible

extension Row: CustomStringConvertible {
    public var description: String {
        let pairs = zip(columns, values).map { "\($0): \($1)" }
        return "Row(\(pairs.joined(separator: ", ")))"
    }
}
