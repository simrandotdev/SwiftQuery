import XCTest
@testable import SQLiteSwift

// MARK: - Test Models

struct TestUser: Codable, SQLiteIdentifiable {
    let id: Int
    let name: String
    let email: String?
    let age: Int

    enum CodingKeys: String, CodingKey {
        case id, name, email, age
    }
}

struct TestPost: Codable, SQLiteIdentifiable {
    let id: Int
    let userId: Int
    let title: String

    enum CodingKeys: String, CodingKey {
        case id, title
        case userId = "user_id"
    }
}

struct TestProfile: Codable {
    let id: Int
    let userId: Int
    let bio: String

    enum CodingKeys: String, CodingKey {
        case id, bio
        case userId = "user_id"
    }
}

struct TestTag: Codable, SQLiteIdentifiable {
    let id: Int
    let name: String
}

// MARK: - Test Migrations

struct TestCreateUsersTable: Migration {
    let version = 1
    func up(db: Database) throws {
        try db.execute("""
            CREATE TABLE users (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                name TEXT NOT NULL,
                email TEXT,
                age INTEGER NOT NULL DEFAULT 0
            )
        """)
    }
    func down(db: Database) throws {
        try db.execute("DROP TABLE IF EXISTS users")
    }
}

struct TestCreatePostsTable: Migration {
    let version = 2
    func up(db: Database) throws {
        try db.execute("""
            CREATE TABLE posts (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                user_id INTEGER NOT NULL REFERENCES users(id),
                title TEXT NOT NULL
            )
        """)
    }
    func down(db: Database) throws {
        try db.execute("DROP TABLE IF EXISTS posts")
    }
}

struct TestCreateProfilesTable: Migration {
    let version = 3
    func up(db: Database) throws {
        try db.execute("""
            CREATE TABLE profiles (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                user_id INTEGER UNIQUE NOT NULL REFERENCES users(id),
                bio TEXT NOT NULL DEFAULT ''
            )
        """)
    }
    func down(db: Database) throws {
        try db.execute("DROP TABLE IF EXISTS profiles")
    }
}

struct TestCreateTagsTables: Migration {
    let version = 4
    func up(db: Database) throws {
        try db.execute("CREATE TABLE tags (id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT UNIQUE NOT NULL)")
        try db.execute("""
            CREATE TABLE post_tags (
                post_id INTEGER NOT NULL REFERENCES posts(id),
                tag_id INTEGER NOT NULL REFERENCES tags(id),
                PRIMARY KEY (post_id, tag_id)
            )
        """)
    }
    func down(db: Database) throws {
        try db.execute("DROP TABLE IF EXISTS post_tags")
        try db.execute("DROP TABLE IF EXISTS tags")
    }
}

// MARK: - Tests

final class SQLiteSwiftTests: XCTestCase {

    var db: Database!

    let allMigrations: [Migration] = [
        TestCreateUsersTable(),
        TestCreatePostsTable(),
        TestCreateProfilesTable(),
        TestCreateTagsTables(),
    ]

    override func setUpWithError() throws {
        db = try Database() // In-memory
        let migrator = MigrationRunner(db: db)
        try migrator.run(allMigrations)
    }

    // MARK: - Basic CRUD

    func testInsertAndQuery() throws {
        let result = try db.execute(
            "INSERT INTO users (name, email, age) VALUES (?, ?, ?)",
            [.string("Alice"), .string("alice@test.com"), .int(28)]
        )
        XCTAssertEqual(result.lastInsertRowId, 1)

        let users: [TestUser] = try db.query("SELECT * FROM users")
        XCTAssertEqual(users.count, 1)
        XCTAssertEqual(users[0].name, "Alice")
        XCTAssertEqual(users[0].email, "alice@test.com")
        XCTAssertEqual(users[0].age, 28)
    }

    func testQueryOne() throws {
        try db.execute("INSERT INTO users (name, age) VALUES (?, ?)", [.string("Bob"), .int(30)])

        let user: TestUser? = try db.queryOne("SELECT * FROM users WHERE name = ?", [.string("Bob")])
        XCTAssertNotNil(user)
        XCTAssertEqual(user?.name, "Bob")

        let nobody: TestUser? = try db.queryOne("SELECT * FROM users WHERE name = ?", [.string("Nobody")])
        XCTAssertNil(nobody)
    }

    func testUpdate() throws {
        try db.execute("INSERT INTO users (name, age) VALUES (?, ?)", [.string("Charlie"), .int(25)])

        let result = try db.execute(
            "UPDATE users SET age = ? WHERE name = ?",
            [.int(26), .string("Charlie")]
        )
        XCTAssertEqual(result.changedRows, 1)

        let user: TestUser = try db.queryFirst("SELECT * FROM users WHERE name = ?", [.string("Charlie")])
        XCTAssertEqual(user.age, 26)
    }

    func testDelete() throws {
        try db.execute("INSERT INTO users (name, age) VALUES (?, ?)", [.string("Dave"), .int(40)])
        try db.execute("DELETE FROM users WHERE name = ?", [.string("Dave")])

        let count = try db.scalar("SELECT COUNT(*) FROM users")
        XCTAssertEqual(count, 0)
    }

    func testNullableColumns() throws {
        try db.execute("INSERT INTO users (name, email, age) VALUES (?, ?, ?)", [.string("Eve"), .null, .int(22)])

        let user: TestUser = try db.queryFirst("SELECT * FROM users WHERE name = ?", [.string("Eve")])
        XCTAssertNil(user.email)
    }

    // MARK: - SQL Injection Safety

    func testParameterBindingPreventsInjection() throws {
        try db.execute("INSERT INTO users (name, age) VALUES (?, ?)", [.string("Safe"), .int(20)])

        // This malicious input should be treated as a literal string, not SQL
        let malicious = "'; DROP TABLE users; --"
        let users: [TestUser] = try db.query(
            "SELECT * FROM users WHERE name = ?",
            [.string(malicious)]
        )
        XCTAssertTrue(users.isEmpty) // No match, but table still exists

        // Verify the table wasn't dropped
        let exists = try db.tableExists("users")
        XCTAssertTrue(exists)
    }

    // MARK: - Transactions

    func testTransactionCommit() throws {
        try db.transaction {
            try db.execute("INSERT INTO users (name, age) VALUES (?, ?)", [.string("T1"), .int(1)])
            try db.execute("INSERT INTO users (name, age) VALUES (?, ?)", [.string("T2"), .int(2)])
        }
        let count = try db.scalar("SELECT COUNT(*) FROM users")
        XCTAssertEqual(count, 2)
    }

    func testTransactionRollback() throws {
        try db.execute("INSERT INTO users (name, age) VALUES (?, ?)", [.string("Before"), .int(1)])

        do {
            try db.transaction {
                try db.execute("INSERT INTO users (name, age) VALUES (?, ?)", [.string("Inside"), .int(2)])
                throw SQLiteError.execute(message: "Simulated error")
            }
        } catch {}

        let count = try db.scalar("SELECT COUNT(*) FROM users")
        XCTAssertEqual(count, 1) // Only "Before" should exist
    }

    // MARK: - Batch Insert

    func testBatchInsert() throws {
        try db.batchInsert(
            "INSERT INTO users (name, age) VALUES (?, ?)",
            parameterSets: (1...100).map { [.string("User\($0)"), .int($0)] }
        )
        let count = try db.scalar("SELECT COUNT(*) FROM users")
        XCTAssertEqual(count, 100)
    }

    // MARK: - Scalar

    func testScalarBool() throws {
        try db.execute("INSERT INTO users (name, age) VALUES (?, ?)", [.string("Check"), .int(1)])

        let exists = try db.scalarBool(
            "SELECT EXISTS(SELECT 1 FROM users WHERE name = ?)",
            [.string("Check")]
        )
        XCTAssertTrue(exists)

        let missing = try db.scalarBool(
            "SELECT EXISTS(SELECT 1 FROM users WHERE name = ?)",
            [.string("Nobody")]
        )
        XCTAssertFalse(missing)
    }

    // MARK: - Migrations

    func testMigrationVersionTracking() throws {
        let migrator = MigrationRunner(db: db)
        let version = try migrator.currentVersion()
        XCTAssertEqual(version, 4)

        let applied = try migrator.appliedVersions()
        XCTAssertEqual(applied, [1, 2, 3, 4])
    }

    func testMigrationRollback() throws {
        let migrator = MigrationRunner(db: db)
        try migrator.rollbackLast(allMigrations)

        let version = try migrator.currentVersion()
        XCTAssertEqual(version, 3)

        let tagsExist = try db.tableExists("tags")
        XCTAssertFalse(tagsExist)
    }

    func testPendingMigrations() throws {
        let freshDb = try Database()
        let migrator = MigrationRunner(db: freshDb)
        let pending = try migrator.pendingMigrations(allMigrations)
        XCTAssertEqual(pending.count, 4)
    }

    // MARK: - Relations: One-to-One

    func testOneToOneRelation() throws {
        try db.execute("INSERT INTO users (name, age) VALUES (?, ?)", [.string("Alice"), .int(28)])
        try db.execute("INSERT INTO profiles (user_id, bio) VALUES (?, ?)", [.int(1), .string("Swift developer")])

        let users: [TestUser] = try db.query("SELECT * FROM users")
        let profiles: [Int: TestProfile] = try RelationLoader.loadOne(
            db: db,
            relation: .oneToOne(relatedTable: "profiles", foreignKey: "user_id"),
            parents: users
        )

        XCTAssertEqual(profiles[1]?.bio, "Swift developer")
    }

    // MARK: - Relations: One-to-Many

    func testOneToManyRelation() throws {
        try db.execute("INSERT INTO users (name, age) VALUES (?, ?)", [.string("Alice"), .int(28)])
        try db.execute("INSERT INTO posts (user_id, title) VALUES (?, ?)", [.int(1), .string("Post 1")])
        try db.execute("INSERT INTO posts (user_id, title) VALUES (?, ?)", [.int(1), .string("Post 2")])

        let users: [TestUser] = try db.query("SELECT * FROM users")
        let posts: [Int: [TestPost]] = try RelationLoader.loadMany(
            db: db,
            relation: .oneToMany(relatedTable: "posts", foreignKey: "user_id"),
            parents: users
        )

        XCTAssertEqual(posts[1]?.count, 2)
    }

    // MARK: - Relations: Many-to-Many

    func testManyToManyRelation() throws {
        try db.execute("INSERT INTO users (name, age) VALUES (?, ?)", [.string("Alice"), .int(28)])
        try db.execute("INSERT INTO posts (user_id, title) VALUES (?, ?)", [.int(1), .string("My Post")])
        try db.execute("INSERT INTO tags (name) VALUES (?)", [.string("swift")])
        try db.execute("INSERT INTO tags (name) VALUES (?)", [.string("ios")])
        try db.execute("INSERT INTO post_tags (post_id, tag_id) VALUES (?, ?)", [.int(1), .int(1)])
        try db.execute("INSERT INTO post_tags (post_id, tag_id) VALUES (?, ?)", [.int(1), .int(2)])

        let posts: [TestPost] = try db.query("SELECT * FROM posts")
        let tags: [Int: [TestTag]] = try RelationLoader.loadManyToMany(
            db: db,
            relation: .manyToMany(
                relatedTable: "tags",
                joinTable: "post_tags",
                parentJoinKey: "post_id",
                relatedJoinKey: "tag_id"
            ),
            parents: posts
        )

        XCTAssertEqual(tags[1]?.count, 2)
        let tagNames = Set(tags[1]?.map(\.name) ?? [])
        XCTAssertEqual(tagNames, ["swift", "ios"])
    }

    // MARK: - SQLiteEncoder

    func testEncoderInsertSQL() throws {
        struct NewUser: Codable {
            let name: String
            let age: Int
        }

        let user = NewUser(name: "Encoded", age: 33)
        let (sql, params) = try SQLiteEncoder.insertSQL(for: user, into: "users")

        XCTAssertTrue(sql.contains("INSERT INTO users"))
        XCTAssertTrue(sql.contains("name"))
        XCTAssertTrue(sql.contains("age"))
        XCTAssertEqual(params.count, 2)

        try db.execute(sql, params)
        let fetched: TestUser = try db.queryFirst("SELECT * FROM users WHERE name = ?", [.string("Encoded")])
        XCTAssertEqual(fetched.age, 33)
    }
}
