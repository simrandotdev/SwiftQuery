import Foundation

// MARK: - SQLite Value Types

/// Represents a type-safe SQLite value used for parameterized query bindings.
/// Always use these instead of string interpolation to prevent SQL injection.
public enum SQLiteValue: Sendable {
    case null
    case integer(Int64)
    case real(Double)
    case text(String)
    case blob(Data)

    // MARK: - Convenience Initializers

    public static func int(_ value: Int) -> SQLiteValue { .integer(Int64(value)) }
    public static func bool(_ value: Bool) -> SQLiteValue { .integer(value ? 1 : 0) }
    public static func string(_ value: String) -> SQLiteValue { .text(value) }
    public static func double(_ value: Double) -> SQLiteValue { .real(value) }
    public static func data(_ value: Data) -> SQLiteValue { .blob(value) }
    public static func date(_ value: Date) -> SQLiteValue { .real(value.timeIntervalSince1970) }
    public static func uuid(_ value: UUID) -> SQLiteValue { .text(value.uuidString) }
    public static func optionalString(_ value: String?) -> SQLiteValue { value.map { .text($0) } ?? .null }
    public static func optionalInt(_ value: Int?) -> SQLiteValue { value.map { .integer(Int64($0)) } ?? .null }
    public static func optionalDouble(_ value: Double?) -> SQLiteValue { value.map { .real($0) } ?? .null }
}

// MARK: - ExpressibleBy Conformances

extension SQLiteValue: ExpressibleByStringLiteral {
    public init(stringLiteral value: String) { self = .text(value) }
}

extension SQLiteValue: ExpressibleByIntegerLiteral {
    public init(integerLiteral value: Int64) { self = .integer(value) }
}

extension SQLiteValue: ExpressibleByFloatLiteral {
    public init(floatLiteral value: Double) { self = .real(value) }
}

extension SQLiteValue: ExpressibleByBooleanLiteral {
    public init(booleanLiteral value: Bool) { self = .integer(value ? 1 : 0) }
}

extension SQLiteValue: ExpressibleByNilLiteral {
    public init(nilLiteral: ()) { self = .null }
}
