# SQLiteSwift

A lightweight, raw-SQL-first SQLite library for iOS and macOS. Write real SQL queries with safe parameterized bindings, get results back as `Codable` models, load relations, run migrations, and sync to CloudKit.

**Philosophy**: You know SQL. This library doesn't try to hide it behind an ORM. Instead, it makes raw SQL *safe* and *ergonomic* by handling parameter binding, result decoding, schema migrations, and CloudKit sync — while keeping you in full control of every query.

---

## Table of Contents

- [Installation](#installation)
- [Quick Start](#quick-start)
- [Core Concepts](#core-concepts)
- [CRUD Operations](#crud-operations)
- [Relations (1-1, 1-M, M-M)](#relations)
- [Migrations](#migrations)
- [CloudKit Sync](#cloudkit-sync)
- [Architecture](#architecture)

---

## Installation

### Swift Package Manager

Add to your `Package.swift`:

```swift
dependencies: [
    .package(url: "https://github.com/yourorg/SQLiteSwift.git", from: "1.0.0")
]
```

Or in Xcode: File → Add Package Dependencies → paste the repo URL.

---

## Quick Start

```swift
import SQLiteSwift

// 1. Open a database
let db = try Database(path: Database.defaultPath(named: "myapp"))

// 2. Run migrations
let migrator = MigrationRunner(db: db)
try migrator.run([
    CreateUsersTable(),
    CreatePostsTable(),
    CreateTagsTable(),
])

// 3. Insert with safe parameterized bindings
try db.execute(
    "INSERT INTO users (name, email, age) VALUES (?, ?, ?)",
    [.string("Alice"), .string("alice@example.com"), .int(28)]
)

// 4. Query into Codable models
struct User: Codable {
    let id: Int
    let name: String
    let email: String
    let age: Int
}

let users: [User] = try db.query(
    "SELECT * FROM users WHERE age >= ?",
    [.int(18)]
)
```

---

## Core Concepts

### SQL Injection Safety

**Every query parameter goes through `?` placeholder binding.** The library uses SQLite's `sqlite3_bind_*` functions under the hood, which means user input is never interpolated into SQL strings.

```swift
// ✅ SAFE — parameterized binding
let users: [User] = try db.query(
    "SELECT * FROM users WHERE name = ? AND age > ?",
    [.string(searchName), .int(minAge)]
)

// ❌ NEVER DO THIS — string interpolation
// let users = try db.query("SELECT * FROM users WHERE name = '\(searchName)'")
```

### SQLiteValue Types

The `SQLiteValue` enum wraps all supported SQLite types and provides convenient constructors:

```swift
.string("hello")           // TEXT
.int(42)                   // INTEGER
.double(3.14)              // REAL
.bool(true)                // INTEGER (1/0)
.data(imageData)           // BLOB
.date(Date())              // REAL (unix timestamp)
.uuid(UUID())              // TEXT (uuid string)
.null                      // NULL
.optionalString(name)      // TEXT or NULL
.optionalInt(age)          // INTEGER or NULL
```

Literals also work thanks to `ExpressibleBy*Literal` conformances:

```swift
try db.execute("INSERT INTO users (name, active) VALUES (?, ?)", ["Alice", true])
```

### Codable Model Mapping

Query results automatically decode into any `Decodable` type. Column names must match your `CodingKey` values:

```swift
struct User: Codable {
    let id: Int
    let name: String
    let email: String?          // Optional columns → nil if NULL
    let createdAt: Date         // Decoded from unix timestamp
    let metadata: UserMeta?     // Nested Codable from JSON text column

    enum CodingKeys: String, CodingKey {
        case id, name, email
        case createdAt = "created_at"    // Map snake_case columns
        case metadata
    }
}

// Returns [User] — fully decoded
let users: [User] = try db.query("SELECT * FROM users")

// Single result
let user: User? = try db.queryOne("SELECT * FROM users WHERE id = ?", [.int(1)])

// Required single result (throws .notFound if missing)
let user: User = try db.queryFirst("SELECT * FROM users WHERE id = ?", [.int(1)], table: "users")
```

### Raw Row Access

When you don't need model mapping:

```swift
let rows = try db.queryRows("SELECT name, COUNT(*) as cnt FROM users GROUP BY name")
for row in rows {
    print(row.string("name")!, row.int("cnt")!)
}
```

---

## CRUD Operations

### Create

```swift
// Manual parameter binding
let result = try db.execute(
    "INSERT INTO users (name, email, age) VALUES (?, ?, ?)",
    [.string("Bob"), .string("bob@test.com"), .int(32)]
)
print("Inserted row ID: \(result.lastInsertRowId)")

// From a Codable model (auto-generates INSERT SQL)
let user = NewUser(name: "Bob", email: "bob@test.com", age: 32)
let (sql, params) = try SQLiteEncoder.insertSQL(for: user, into: "users", excluding: ["id"])
try db.execute(sql, params)

// Batch insert (single transaction, very fast)
try db.batchInsert(
    "INSERT INTO tags (name) VALUES (?)",
    parameterSets: [
        [.string("swift")],
        [.string("ios")],
        [.string("sqlite")],
    ]
)
```

### Read

```swift
// All rows → models
let allUsers: [User] = try db.query("SELECT * FROM users")

// Filtered
let active: [User] = try db.query(
    "SELECT * FROM users WHERE active = ? ORDER BY name",
    [.bool(true)]
)

// Single scalar
let count = try db.scalar("SELECT COUNT(*) FROM users") // Int64?
let exists = try db.scalarBool("SELECT EXISTS(SELECT 1 FROM users WHERE email = ?)", [.string(email)])
```

### Update

```swift
// Manual
try db.execute(
    "UPDATE users SET name = ?, age = ? WHERE id = ?",
    [.string("Alice Smith"), .int(29), .int(1)]
)

// From model
let (sql, params) = try SQLiteEncoder.updateSQL(
    for: updatedUser,
    table: "users",
    excluding: ["id"],
    whereClause: "id = ?",
    whereParams: [.int(updatedUser.id)]
)
try db.execute(sql, params)
```

### Delete

```swift
try db.execute("DELETE FROM users WHERE id = ?", [.int(1)])
```

### Upsert

```swift
try db.execute("""
    INSERT INTO users (id, name, email) VALUES (?, ?, ?)
    ON CONFLICT(id) DO UPDATE SET name = excluded.name, email = excluded.email
""", [.int(1), .string("Alice"), .string("new@email.com")])
```

### Transactions

```swift
try db.transaction {
    try db.execute("INSERT INTO orders (user_id, total) VALUES (?, ?)", [.int(1), .double(99.99)])
    let orderId = try db.scalar("SELECT last_insert_rowid()")!
    try db.execute("INSERT INTO order_items (order_id, product_id) VALUES (?, ?)", [.integer(orderId), .int(42)])
    // If anything throws, the entire transaction rolls back
}
```

---

## Relations

The `RelationLoader` provides batch loading for all relation types, avoiding N+1 query problems.

### Setup

Your models need to conform to `SQLiteIdentifiable`:

```swift
struct User: Codable, SQLiteIdentifiable {
    let id: Int
    let name: String
}

struct Post: Codable, SQLiteIdentifiable {
    let id: Int
    let userId: Int      // FK → users.id
    let title: String

    enum CodingKeys: String, CodingKey {
        case id, title
        case userId = "user_id"
    }
}

struct Profile: Codable {
    let id: Int
    let userId: Int
    let bio: String

    enum CodingKeys: String, CodingKey {
        case id, bio
        case userId = "user_id"
    }
}

struct Tag: Codable, SQLiteIdentifiable {
    let id: Int
    let name: String
}
```

### One-to-One

```swift
let users: [User] = try db.query("SELECT * FROM users")

let profiles: [Int: Profile] = try RelationLoader.loadOne(
    db: db,
    relation: .oneToOne(relatedTable: "profiles", foreignKey: "user_id"),
    parents: users
)

// Access: profiles[user.id]?.bio
```

### One-to-Many

```swift
let users: [User] = try db.query("SELECT * FROM users")

let posts: [Int: [Post]] = try RelationLoader.loadMany(
    db: db,
    relation: .oneToMany(relatedTable: "posts", foreignKey: "user_id", orderBy: "created_at DESC"),
    parents: users
)

// Access: posts[user.id] ?? []
```

### Many-to-Many

```swift
let posts: [Post] = try db.query("SELECT * FROM posts")

let tags: [Int: [Tag]] = try RelationLoader.loadManyToMany(
    db: db,
    relation: .manyToMany(
        relatedTable: "tags",
        joinTable: "post_tags",
        parentJoinKey: "post_id",
        relatedJoinKey: "tag_id"
    ),
    parents: posts
)

// Access: tags[post.id] ?? []
```

### Nested Loading (e.g., Users → Posts → Tags)

```swift
let users: [User] = try db.query("SELECT * FROM users")
let allPosts: [Int: [Post]] = try RelationLoader.loadMany(
    db: db,
    relation: .oneToMany(relatedTable: "posts", foreignKey: "user_id"),
    parents: users
)

let flatPosts = allPosts.values.flatMap { $0 }
    .map { $0 as Post }  // already typed

// If you need Post to be SQLiteIdentifiable for tag loading:
let postTags: [Int: [Tag]] = try RelationLoader.loadManyToMany(
    db: db,
    relation: .manyToMany(
        relatedTable: "tags",
        joinTable: "post_tags",
        parentJoinKey: "post_id",
        relatedJoinKey: "tag_id"
    ),
    parents: Array(allPosts.values.joined()) as [Post]
)
```

---

## Migrations

### Defining Migrations

```swift
struct CreateUsersTable: Migration {
    let version = 1

    func up(db: Database) throws {
        try db.execute("""
            CREATE TABLE users (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                name TEXT NOT NULL,
                email TEXT UNIQUE NOT NULL,
                age INTEGER,
                active INTEGER NOT NULL DEFAULT 1,
                created_at REAL NOT NULL DEFAULT (strftime('%s', 'now'))
            )
        """)
        try db.execute("CREATE INDEX idx_users_email ON users(email)")
    }

    func down(db: Database) throws {
        try db.execute("DROP TABLE IF EXISTS users")
    }
}

struct CreatePostsTable: Migration {
    let version = 2

    func up(db: Database) throws {
        try db.execute("""
            CREATE TABLE posts (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
                title TEXT NOT NULL,
                body TEXT,
                created_at REAL NOT NULL DEFAULT (strftime('%s', 'now'))
            )
        """)
        try db.execute("CREATE INDEX idx_posts_user_id ON posts(user_id)")
    }

    func down(db: Database) throws {
        try db.execute("DROP TABLE IF EXISTS posts")
    }
}

struct AddUserAvatarURL: Migration {
    let version = 3

    func up(db: Database) throws {
        try db.execute("ALTER TABLE users ADD COLUMN avatar_url TEXT")
    }

    func down(db: Database) throws {
        // SQLite doesn't support DROP COLUMN before 3.35.0
        // For older versions, recreate the table without the column
        try db.execute("""
            CREATE TABLE users_backup AS SELECT id, name, email, age, active, created_at FROM users
        """)
        try db.execute("DROP TABLE users")
        try db.execute("ALTER TABLE users_backup RENAME TO users")
    }
}

struct CreateTagsAndJoinTable: Migration {
    let version = 4

    func up(db: Database) throws {
        try db.execute("""
            CREATE TABLE tags (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                name TEXT UNIQUE NOT NULL
            )
        """)
        try db.execute("""
            CREATE TABLE post_tags (
                post_id INTEGER NOT NULL REFERENCES posts(id) ON DELETE CASCADE,
                tag_id INTEGER NOT NULL REFERENCES tags(id) ON DELETE CASCADE,
                PRIMARY KEY (post_id, tag_id)
            )
        """)
    }

    func down(db: Database) throws {
        try db.execute("DROP TABLE IF EXISTS post_tags")
        try db.execute("DROP TABLE IF EXISTS tags")
    }
}
```

### Running Migrations

```swift
let migrator = MigrationRunner(db: db)

// Apply all pending migrations
try migrator.run([
    CreateUsersTable(),
    CreatePostsTable(),
    AddUserAvatarURL(),
    CreateTagsAndJoinTable(),
])

// Check status
let current = try migrator.currentVersion()          // 4
let applied = try migrator.appliedVersions()          // {1, 2, 3, 4}
let pending = try migrator.pendingMigrations(allMigrations)  // []

// Rollback last migration
try migrator.rollbackLast(allMigrations)

// Rollback to a specific version
try migrator.rollbackTo(version: 2, migrations: allMigrations)
```

---

## CloudKit Sync

### Setup

1. Enable CloudKit in your Xcode project capabilities
2. Create a CloudKit container in the Apple Developer portal
3. Add the `CloudKit` framework to your target

### Model Conformance

```swift
struct Note: Codable, CloudKitSyncable {
    let id: String                // Use String IDs for CloudKit compatibility
    var title: String
    var body: String
    var updatedAt: Date

    static var recordType: String { "Note" }
    static var tableName: String { "notes" }
    static var primaryKey: String { "id" }

    func toCKRecord(zoneID: CKRecordZone.ID) -> CKRecord {
        let recordID = CKRecord.ID(recordName: id, zoneID: zoneID)
        let record = CKRecord(recordType: Self.recordType, recordID: recordID)
        record["title"] = title as CKRecordValue
        record["body"] = body as CKRecordValue
        record["updatedAt"] = updatedAt as CKRecordValue
        return record
    }

    static func fromCKRecord(_ record: CKRecord) -> Note? {
        guard let title = record["title"] as? String,
              let body = record["body"] as? String,
              let updatedAt = record["updatedAt"] as? Date else { return nil }
        return Note(
            id: record.recordID.recordName,
            title: title,
            body: body,
            updatedAt: updatedAt
        )
    }
}
```

### Sync Engine Usage

```swift
// Initialize
let config = CloudKitSyncConfig(containerIdentifier: "iCloud.com.yourapp.myapp")
let syncEngine = CloudKitSyncEngine(db: db, config: config)

// Setup (once on app launch)
try await syncEngine.setup()

// Subscribe to push notifications (once)
try await syncEngine.subscribeToChanges(recordType: "Note")

// Track local changes after every write
let noteId = UUID().uuidString
try db.execute(
    "INSERT INTO notes (id, title, body, updated_at) VALUES (?, ?, ?, ?)",
    [.string(noteId), .string("Hello"), .string("World"), .date(Date())]
)
try syncEngine.trackChange(table: "notes", recordId: noteId, operation: .insert)

// Sync (push then pull)
try await syncEngine.sync(for: Note.self)
```

### Responding to Push Notifications

```swift
// In your AppDelegate or App struct
func application(_ application: UIApplication,
                 didReceiveRemoteNotification userInfo: [AnyHashable: Any]) async -> UIBackgroundFetchResult {
    // Check if this is a CloudKit notification
    let notification = CKNotification(fromRemoteNotificationDictionary: userInfo)
    if notification?.subscriptionID?.hasPrefix("sync_") == true {
        do {
            try await syncEngine.pullChanges(for: Note.self)
            return .newData
        } catch {
            return .failed
        }
    }
    return .noData
}
```

---

## Architecture

```
SQLiteSwift/
├── Core/
│   ├── Database.swift          # Main entry point: execute, query, transactions
│   ├── Statement.swift         # Prepared statement wrapper with safe binding
│   ├── Row.swift               # Result row with typed column access
│   ├── Value.swift             # SQLiteValue enum for type-safe parameters
│   └── SQLiteError.swift       # Error types
├── Mapping/
│   └── RowDecoder.swift        # Row → Codable via JSON bridge + SQLiteEncoder
├── Relations/
│   └── RelationLoader.swift    # Batch loading for 1-1, 1-M, M-M relations
├── Migration/
│   └── Migration.swift         # Migration protocol + MigrationRunner
└── CloudKit/
    └── CloudKitSyncEngine.swift  # Change tracking + push/pull sync
```

### Thread Safety

All database operations are serialized on an internal `DispatchQueue`. The `Database` class is marked `@unchecked Sendable` and safe to use from any thread/actor context. WAL journal mode is enabled by default for concurrent read performance.

### Performance Tips

- Use `batchInsert` for bulk writes (wraps in a single transaction)
- Use `RelationLoader` for batch loading relations (avoids N+1)
- Use `CREATE INDEX` in migrations for frequently queried columns
- Use `scalar()` / `scalarBool()` for COUNT/EXISTS queries
- Use transactions to group related writes

---

## License

MIT
