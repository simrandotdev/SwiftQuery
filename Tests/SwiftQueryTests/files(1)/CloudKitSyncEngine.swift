import Foundation
import CloudKit

// MARK: - CloudKit Syncable Protocol

/// Conform your models to this protocol to enable CloudKit synchronization.
///
/// ```swift
/// struct Note: Codable, CloudKitSyncable {
///     let id: String
///     var title: String
///     var body: String
///     var updatedAt: Date
///
///     static var recordType: String { "Note" }
///     static var tableName: String { "notes" }
///     static var primaryKey: String { "id" }
///
///     func toCKRecord(zoneID: CKRecordZone.ID) -> CKRecord {
///         let recordID = CKRecord.ID(recordName: id, zoneID: zoneID)
///         let record = CKRecord(recordType: Self.recordType, recordID: recordID)
///         record["title"] = title as CKRecordValue
///         record["body"] = body as CKRecordValue
///         record["updatedAt"] = updatedAt as CKRecordValue
///         return record
///     }
///
///     static func fromCKRecord(_ record: CKRecord) -> Note? {
///         guard let title = record["title"] as? String,
///               let body = record["body"] as? String,
///               let updatedAt = record["updatedAt"] as? Date else { return nil }
///         return Note(id: record.recordID.recordName, title: title, body: body, updatedAt: updatedAt)
///     }
/// }
/// ```
public protocol CloudKitSyncable: Codable {
    static var recordType: String { get }
    static var tableName: String { get }
    static var primaryKey: String { get }

    func toCKRecord(zoneID: CKRecordZone.ID) -> CKRecord
    static func fromCKRecord(_ record: CKRecord) -> Self?
}

// MARK: - Sync Configuration

public struct CloudKitSyncConfig {
    public let containerIdentifier: String
    public let zoneName: String
    public let zoneOwner: String

    public var zoneID: CKRecordZone.ID {
        CKRecordZone.ID(zoneName: zoneName, ownerName: zoneOwner)
    }

    public var container: CKContainer {
        CKContainer(identifier: containerIdentifier)
    }

    public var privateDatabase: CKDatabase {
        container.privateCloudDatabase
    }

    public init(
        containerIdentifier: String,
        zoneName: String = "SQLiteSwiftZone",
        zoneOwner: String = CKCurrentUserDefaultName
    ) {
        self.containerIdentifier = containerIdentifier
        self.zoneName = zoneName
        self.zoneOwner = zoneOwner
    }
}

// MARK: - Change Operation

public enum ChangeOperation: Int, Codable {
    case insert = 1
    case update = 2
    case delete = 3
}

// MARK: - CloudKit Sync Engine

/// Manages bidirectional sync between your local SQLite database and CloudKit.
///
/// ```swift
/// let config = CloudKitSyncConfig(containerIdentifier: "iCloud.com.yourapp")
/// let syncEngine = CloudKitSyncEngine(db: db, config: config)
///
/// // Setup (call once on app launch)
/// try await syncEngine.setup()
///
/// // Push local changes to CloudKit
/// try await syncEngine.pushChanges(for: Note.self)
///
/// // Pull remote changes from CloudKit
/// try await syncEngine.pullChanges(for: Note.self)
///
/// // Full bidirectional sync
/// try await syncEngine.sync(for: Note.self)
/// ```
public final class CloudKitSyncEngine {

    private let db: Database
    private let config: CloudKitSyncConfig

    // UserDefaults key for storing the server change token
    private var changeTokenKey: String { "CloudKitSyncToken_\(config.zoneName)" }

    public init(db: Database, config: CloudKitSyncConfig) {
        self.db = db
        self.config = config
    }

    // MARK: - Setup

    /// Creates the custom zone and the local change tracking table.
    /// Call this once on app launch.
    public func setup() async throws {
        try ensureChangeTrackingTable()
        try await createCustomZoneIfNeeded()
    }

    // MARK: - Change Tracking (Local)

    /// Records a local change for later syncing to CloudKit.
    /// Call this after every INSERT, UPDATE, or DELETE on synced tables.
    ///
    /// ```swift
    /// try db.execute("INSERT INTO notes (id, title) VALUES (?, ?)", [.string(id), .string(title)])
    /// try syncEngine.trackChange(table: "notes", recordId: id, operation: .insert)
    /// ```
    public func trackChange(table: String, recordId: String, operation: ChangeOperation) throws {
        try db.execute("""
            INSERT OR REPLACE INTO _sync_changes (table_name, record_id, operation, changed_at)
            VALUES (?, ?, ?, ?)
        """, [
            .string(table),
            .string(recordId),
            .int(operation.rawValue),
            .date(Date())
        ])
    }

    // MARK: - Push (Local → CloudKit)

    /// Pushes all pending local changes to CloudKit for a given model type.
    public func pushChanges<T: CloudKitSyncable>(for type: T.Type) async throws {
        let changes = try db.queryRows(
            "SELECT * FROM _sync_changes WHERE table_name = ? ORDER BY changed_at",
            [.string(T.tableName)]
        )

        guard !changes.isEmpty else { return }

        var recordsToSave = [CKRecord]()
        var recordIDsToDelete = [CKRecord.ID]()
        var processedChangeIds = [Int64]()

        for change in changes {
            guard let recordId = change.string("record_id"),
                  let opRaw = change.int("operation"),
                  let op = ChangeOperation(rawValue: opRaw),
                  let changeId = change.int64("id") else { continue }

            processedChangeIds.append(changeId)

            switch op {
            case .insert, .update:
                // Fetch the current row from the local table
                let row: T? = try db.queryOne(
                    "SELECT * FROM \(T.tableName) WHERE \(T.primaryKey) = ?",
                    [.string(recordId)]
                )
                if let model = row {
                    recordsToSave.append(model.toCKRecord(zoneID: config.zoneID))
                }

            case .delete:
                let ckRecordID = CKRecord.ID(recordName: recordId, zoneID: config.zoneID)
                recordIDsToDelete.append(ckRecordID)
            }
        }

        // Execute CloudKit operation
        if !recordsToSave.isEmpty || !recordIDsToDelete.isEmpty {
            let operation = CKModifyRecordsOperation(
                recordsToSave: recordsToSave.isEmpty ? nil : recordsToSave,
                recordIDsToDelete: recordIDsToDelete.isEmpty ? nil : recordIDsToDelete
            )
            operation.savePolicy = .changedKeys
            operation.isAtomic = false // Allow partial success

            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                operation.modifyRecordsResultBlock = { result in
                    switch result {
                    case .success:
                        continuation.resume()
                    case .failure(let error):
                        continuation.resume(throwing: SQLiteError.cloudKit(message: error.localizedDescription))
                    }
                }
                config.privateDatabase.add(operation)
            }
        }

        // Clear processed changes
        if !processedChangeIds.isEmpty {
            let placeholders = processedChangeIds.map { _ in "?" }.joined(separator: ", ")
            let params = processedChangeIds.map { SQLiteValue.integer($0) }
            try db.execute("DELETE FROM _sync_changes WHERE id IN (\(placeholders))", params)
        }
    }

    // MARK: - Pull (CloudKit → Local)

    /// Fetches remote changes from CloudKit and applies them locally.
    public func pullChanges<T: CloudKitSyncable>(for type: T.Type) async throws {
        let token = loadServerChangeToken()

        let (records, deletedIDs, newToken) = try await fetchChanges(
            recordType: T.recordType,
            changeToken: token
        )

        // Apply fetched records locally
        try db.transaction {
            for record in records {
                if let model = T.fromCKRecord(record) {
                    let (sql, params) = try SQLiteEncoder.insertSQL(for: model, into: T.tableName)
                    let upsertSQL = sql.replacingOccurrences(of: "INSERT INTO", with: "INSERT OR REPLACE INTO")
                    try db.execute(upsertSQL, params)
                }
            }

            for deletedID in deletedIDs {
                try db.execute(
                    "DELETE FROM \(T.tableName) WHERE \(T.primaryKey) = ?",
                    [.string(deletedID.recordName)]
                )
            }
        }

        // Save the new change token
        if let newToken {
            saveServerChangeToken(newToken)
        }
    }

    // MARK: - Full Sync

    /// Performs a full bidirectional sync: push local changes, then pull remote changes.
    public func sync<T: CloudKitSyncable>(for type: T.Type) async throws {
        try await pushChanges(for: type)
        try await pullChanges(for: type)
    }

    /// Syncs multiple model types in sequence.
    public func syncAll(_ syncables: [any CloudKitSyncable.Type]) async throws {
        for type in syncables {
            try await pushChangesGeneric(type)
            try await pullChangesGeneric(type)
        }
    }

    // MARK: - CloudKit Subscription

    /// Creates a subscription for push notifications on changes to a record type.
    /// Call this once during app setup to enable silent push-based sync.
    public func subscribeToChanges(recordType: String) async throws {
        let subscription = CKRecordZoneSubscription(
            zoneID: config.zoneID,
            subscriptionID: "sync_\(recordType)"
        )

        let notificationInfo = CKSubscription.NotificationInfo()
        notificationInfo.shouldSendContentAvailable = true // Silent push
        subscription.notificationInfo = notificationInfo

        try await config.privateDatabase.save(subscription)
    }

    // MARK: - Private: Zone Management

    private func createCustomZoneIfNeeded() async throws {
        let zone = CKRecordZone(zoneID: config.zoneID)
        do {
            _ = try await config.privateDatabase.save(zone)
        } catch let error as CKError where error.code == .serverRejectedRequest {
            // Zone likely already exists — that's fine
        } catch {
            throw SQLiteError.cloudKit(message: "Failed to create zone: \(error.localizedDescription)")
        }
    }

    // MARK: - Private: Fetch Changes

    private func fetchChanges(
        recordType: String,
        changeToken: CKServerChangeToken?
    ) async throws -> (changed: [CKRecord], deleted: [CKRecord.ID], token: CKServerChangeToken?) {

        var changedRecords = [CKRecord]()
        var deletedRecordIDs = [CKRecord.ID]()

        let configuration = CKFetchRecordZoneChangesOperation.ZoneConfiguration()
        configuration.previousServerChangeToken = changeToken

        let operation = CKFetchRecordZoneChangesOperation(
            recordZoneIDs: [config.zoneID],
            configurationsByRecordZoneID: [config.zoneID: configuration]
        )

        var newToken: CKServerChangeToken?

        return try await withCheckedThrowingContinuation { continuation in
            operation.recordWasChangedBlock = { _, result in
                if case .success(let record) = result, record.recordType == recordType {
                    changedRecords.append(record)
                }
            }

            operation.recordWithIDWasDeletedBlock = { recordID, recordType_ in
                if recordType_ == recordType {
                    deletedRecordIDs.append(recordID)
                }
            }

            operation.recordZoneChangeTokensUpdatedBlock = { _, token, _ in
                newToken = token
            }

            operation.recordZoneFetchResultBlock = { _, result in
                if case .success(let (serverChangeToken, _, _)) = result {
                    newToken = serverChangeToken
                }
            }

            operation.fetchRecordZoneChangesResultBlock = { result in
                switch result {
                case .success:
                    continuation.resume(returning: (changedRecords, deletedRecordIDs, newToken))
                case .failure(let error):
                    continuation.resume(throwing: SQLiteError.cloudKit(message: error.localizedDescription))
                }
            }

            config.privateDatabase.add(operation)
        }
    }

    // MARK: - Private: Change Tracking Table

    private func ensureChangeTrackingTable() throws {
        try db.execute("""
            CREATE TABLE IF NOT EXISTS _sync_changes (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                table_name TEXT NOT NULL,
                record_id TEXT NOT NULL,
                operation INTEGER NOT NULL,
                changed_at REAL NOT NULL,
                UNIQUE(table_name, record_id)
            )
        """)
    }

    // MARK: - Private: Token Persistence

    private func loadServerChangeToken() -> CKServerChangeToken? {
        guard let data = UserDefaults.standard.data(forKey: changeTokenKey) else { return nil }
        return try? NSKeyedUnarchiver.unarchivedObject(ofClass: CKServerChangeToken.self, from: data)
    }

    private func saveServerChangeToken(_ token: CKServerChangeToken) {
        let data = try? NSKeyedArchiver.archivedData(withRootObject: token, requiringSecureCoding: true)
        UserDefaults.standard.set(data, forKey: changeTokenKey)
    }

    // MARK: - Private: Generic Dispatch (for syncAll)

    private func pushChangesGeneric(_ type: any CloudKitSyncable.Type) async throws {
        func push<T: CloudKitSyncable>(_ t: T.Type) async throws { try await pushChanges(for: t) }
        try await _openExistential(type, do: push)
    }

    private func pullChangesGeneric(_ type: any CloudKitSyncable.Type) async throws {
        func pull<T: CloudKitSyncable>(_ t: T.Type) async throws { try await pullChanges(for: t) }
        try await _openExistential(type, do: pull)
    }
}
