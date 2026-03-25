import Foundation

// MARK: - Relation Definitions

/// Describes a relationship between two tables for eager loading.
public enum Relation {

    /// One-to-One: e.g., User has one Profile
    /// `foreignKey` is the column on the related table pointing back to the parent.
    case oneToOne(
        relatedTable: String,
        foreignKey: String,
        parentKey: String = "id"
    )

    /// One-to-Many: e.g., User has many Posts
    case oneToMany(
        relatedTable: String,
        foreignKey: String,
        parentKey: String = "id",
        orderBy: String? = nil
    )

    /// Many-to-Many: e.g., Post has many Tags via post_tags join table
    case manyToMany(
        relatedTable: String,
        joinTable: String,
        parentJoinKey: String,
        relatedJoinKey: String,
        parentKey: String = "id",
        relatedKey: String = "id",
        orderBy: String? = nil
    )
}

// MARK: - Relation Loader

/// Loads related models using separate queries (avoids N+1 via batch loading).
///
/// ```swift
/// // Load users with their posts (1-M)
/// let users: [User] = try db.query("SELECT * FROM users")
/// let userIds = users.compactMap { $0.id }
///
/// let posts: [Int: [Post]] = try RelationLoader.loadMany(
///     db: db,
///     relation: .oneToMany(relatedTable: "posts", foreignKey: "user_id"),
///     parentIds: userIds
/// )
///
/// // posts[userId] gives you [Post] for that user
/// ```
public enum RelationLoader {

    // MARK: - One-to-One

    /// Loads a single related model for each parent ID.
    /// Returns a dictionary keyed by parent ID.
    public static func loadOne<Parent: SQLiteIdentifiable, Related: Decodable>(
        db: Database,
        relation: Relation,
        parents: [Parent]
    ) throws -> [Parent.ID: Related] {
        guard case .oneToOne(let table, let fk, let pk) = relation else {
            fatalError("loadOne requires a .oneToOne relation")
        }

        let ids = parents.map { $0.sqliteId }
        guard !ids.isEmpty else { return [:] }

        let placeholders = ids.map { _ in "?" }.joined(separator: ", ")
        let sql = "SELECT * FROM \(table) WHERE \(fk) IN (\(placeholders))"
        let params = ids.map { $0 }

        let rows = try db.queryRows(sql, params)
        var result = [Parent.ID: Related]()

        for row in rows {
            guard let fkValue = row[fk] else { continue }
            let related: Related = try RowDecoder.decode(Related.self, from: row)

            // Map back to parent ID type
            if let parentId = sqliteValueToId(fkValue, type: Parent.ID.self) {
                result[parentId] = related
            }
        }

        return result
    }

    // MARK: - One-to-Many

    /// Loads multiple related models for each parent ID.
    /// Returns a dictionary keyed by parent ID → array of related models.
    public static func loadMany<Parent: SQLiteIdentifiable, Related: Decodable>(
        db: Database,
        relation: Relation,
        parents: [Parent]
    ) throws -> [Parent.ID: [Related]] {
        guard case .oneToMany(let table, let fk, _, let orderBy) = relation else {
            fatalError("loadMany requires a .oneToMany relation")
        }

        let ids = parents.map { $0.sqliteId }
        guard !ids.isEmpty else { return [:] }

        let placeholders = ids.map { _ in "?" }.joined(separator: ", ")
        var sql = "SELECT * FROM \(table) WHERE \(fk) IN (\(placeholders))"
        if let orderBy { sql += " ORDER BY \(orderBy)" }
        let params = ids.map { $0 }

        let rows = try db.queryRows(sql, params)
        var result = [Parent.ID: [Related]]()

        for row in rows {
            guard let fkValue = row[fk] else { continue }
            let related: Related = try RowDecoder.decode(Related.self, from: row)

            if let parentId = sqliteValueToId(fkValue, type: Parent.ID.self) {
                result[parentId, default: []].append(related)
            }
        }

        return result
    }

    // MARK: - Many-to-Many

    /// Loads related models through a join table.
    /// Returns a dictionary keyed by parent ID → array of related models.
    ///
    /// ```swift
    /// let tags: [Int: [Tag]] = try RelationLoader.loadManyToMany(
    ///     db: db,
    ///     relation: .manyToMany(
    ///         relatedTable: "tags",
    ///         joinTable: "post_tags",
    ///         parentJoinKey: "post_id",
    ///         relatedJoinKey: "tag_id"
    ///     ),
    ///     parents: posts
    /// )
    /// ```
    public static func loadManyToMany<Parent: SQLiteIdentifiable, Related: Decodable>(
        db: Database,
        relation: Relation,
        parents: [Parent]
    ) throws -> [Parent.ID: [Related]] {
        guard case .manyToMany(
            let relatedTable, let joinTable,
            let parentJoinKey, let relatedJoinKey,
            _, let relatedKey, let orderBy
        ) = relation else {
            fatalError("loadManyToMany requires a .manyToMany relation")
        }

        let ids = parents.map { $0.sqliteId }
        guard !ids.isEmpty else { return [:] }

        let placeholders = ids.map { _ in "?" }.joined(separator: ", ")
        var sql = """
            SELECT r.*, j.\(parentJoinKey) AS __parent_id
            FROM \(relatedTable) r
            INNER JOIN \(joinTable) j ON j.\(relatedJoinKey) = r.\(relatedKey)
            WHERE j.\(parentJoinKey) IN (\(placeholders))
            """
        if let orderBy { sql += " ORDER BY \(orderBy)" }
        let params = ids.map { $0 }

        let rows = try db.queryRows(sql, params)
        var result = [Parent.ID: [Related]]()

        for row in rows {
            guard let parentIdValue = row["__parent_id"] else { continue }
            let related: Related = try RowDecoder.decode(Related.self, from: row)

            if let parentId = sqliteValueToId(parentIdValue, type: Parent.ID.self) {
                result[parentId, default: []].append(related)
            }
        }

        return result
    }

    // MARK: - Helpers

    private static func sqliteValueToId<ID: Hashable>(_ value: SQLiteValue, type: ID.Type) -> ID? {
        switch value {
        case .integer(let v):
            if ID.self == Int.self { return Int(v) as? ID }
            if ID.self == Int64.self { return v as? ID }
            return nil
        case .text(let v):
            if ID.self == String.self { return v as? ID }
            if ID.self == UUID.self { return UUID(uuidString: v) as? ID }
            return nil
        default:
            return nil
        }
    }
}

// MARK: - SQLiteIdentifiable Protocol

/// Conform your model to this protocol to enable relation loading.
/// The `sqliteId` provides the primary key value as a `SQLiteValue`.
public protocol SQLiteIdentifiable {
    associatedtype ID: Hashable
    var sqliteId: SQLiteValue { get }
    var id: ID { get }
}

// Default implementations for common ID types
extension SQLiteIdentifiable where ID == Int {
    public var sqliteId: SQLiteValue { .integer(Int64(id)) }
}

extension SQLiteIdentifiable where ID == Int64 {
    public var sqliteId: SQLiteValue { .integer(id) }
}

extension SQLiteIdentifiable where ID == String {
    public var sqliteId: SQLiteValue { .text(id) }
}

extension SQLiteIdentifiable where ID == UUID {
    public var sqliteId: SQLiteValue { .text(id.uuidString) }
}
