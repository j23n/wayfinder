import Foundation
import GRDB

/// Offline-first review storage: a read cache of the region's review snapshot
/// plus an outbox of locally written reviews waiting to sync to ATProto.
///
/// Tables:
///   review(id, osm_type, osm_id, rating, text, author_did, author_handle, created_at, synced_at)
///   outbox(id, review_json, queued_at, attempts, last_error)
public final class ReviewStore: ObservableObject {
    /// The shared store; falls back to an in-memory database when the on-disk
    /// one cannot be opened, so the app keeps running.
    public static let shared: ReviewStore = {
        guard let store = try? ReviewStore() else {
            guard let memory = try? ReviewStore(inMemory: true) else {
                fatalError("ReviewStore could not be opened even in memory")
            }
            return memory
        }
        return store
    }()

    @Published public private(set) var outboxCount = 0

    private let db: DatabaseQueue
    private let client: ATProtoReviewClient

    public init(inMemory: Bool = false, client: ATProtoReviewClient = ATProtoReviewClient()) throws {
        if inMemory {
            db = try DatabaseQueue()
        } else {
            let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            db = try DatabaseQueue(path: docs.appendingPathComponent("reviews.sqlite").path)
        }
        self.client = client
        try migrate()
        refreshOutboxCount()
    }

    private func migrate() throws {
        var migrator = DatabaseMigrator()
        migrator.registerMigration("v1") { db in
            try db.create(table: "review") { t in
                t.column("id", .text).primaryKey()
                t.column("osmType", .text).notNull()
                t.column("osmID", .integer).notNull()
                t.column("rating", .integer).notNull()
                t.column("text", .text).notNull()
                t.column("authorDID", .text)
                t.column("authorHandle", .text)
                t.column("createdAt", .datetime).notNull()
                t.column("syncedAt", .datetime)
            }
            try db.create(table: "outbox") { t in
                t.column("id", .text).primaryKey()
                t.column("reviewJSON", .text).notNull()
                t.column("queuedAt", .datetime).notNull()
                t.column("attempts", .integer).notNull().defaults(to: 0)
                t.column("lastError", .text)
            }
            try db.create(indexOn: "review", columns: ["osmType", "osmID"])
        }
        try migrator.migrate(db)
    }

    // MARK: - Read

    public func summary(osmType: String, osmID: Int64) -> RatingSummary {
        let rows = (try? db.read { db in
            try Row.fetchAll(db, sql: "SELECT rating FROM review WHERE osm_type = ? AND osm_id = ?",
                             arguments: [osmType, osmID])
        }) ?? []
        guard !rows.isEmpty else { return RatingSummary(average: 0, count: 0) }
        let sum = rows.reduce(0) { $0 + (Int($1["rating"] ?? 0) ) }
        return RatingSummary(average: Double(sum) / Double(rows.count), count: rows.count)
    }

    public func reviews(osmType: String, osmID: Int64) -> [Review] {
        (try? db.read { db in
            try Row.fetchAll(db, sql: """
                SELECT * FROM review WHERE osm_type = ? AND osm_id = ?
                ORDER BY created_at DESC LIMIT 50
                """, arguments: [osmType, osmID]).map { row in
                Review(id: UUID(uuidString: row["id"]) ?? UUID(),
                       osmType: row["osmType"], osmID: row["osmID"],
                       rating: row["rating"], text: row["text"],
                       authorDID: row["authorDID"], authorHandle: row["authorHandle"],
                       createdAt: row["createdAt"], syncedAt: row["syncedAt"])
            }
        }) ?? []
    }

    // MARK: - Write (offline queue)

    /// Writes a review locally and queues it for sync. Never blocks on network.
    public func submit(_ review: Review) throws {
        try db.write { db in
            try review.insert(db)
            let pending = PendingReview(review: review)
            try pending.insert(db)
        }
        refreshOutboxCount()
    }

    /// Called when connectivity returns (NWPathMonitor, scenePhase .active).
    public func syncOutbox() async {
        let pending = (try? await db.read { db in try PendingReview.order(Column("queuedAt")).fetchAll(db) }) ?? []
        for item in pending {
            do {
                try await client.publish(item.review)
                _ = try? await db.write { db in
                    try PendingReview.deleteOne(db, key: item.review.id.uuidString)
                    try db.execute(sql: "UPDATE review SET synced_at = ? WHERE id = ?",
                                   arguments: [Date(), item.review.id.uuidString])
                }
            } catch {
                _ = try? await db.write { db in
                    try db.execute(sql: "UPDATE outbox SET attempts = attempts + 1, last_error = ? WHERE id = ?",
                                   arguments: [error.localizedDescription, item.review.id.uuidString])
                }
            }
        }
        refreshOutboxCount()
    }

    /// Replaces the local cache with a fresh region snapshot (reviews.sqlite from the pack,
    /// or fetched from the place index when online).
    public func importSnapshot(from region: InstalledRegion) throws {
        let path = region.directoryURL.appendingPathComponent("reviews.sqlite").path
        guard FileManager.default.fileExists(atPath: path) else { return }
        var config = Configuration()
        config.readonly = true
        let source = try DatabaseQueue(path: path, configuration: config)
        let rows = try source.read { db in
            try Row.fetchAll(db, sql: "SELECT * FROM review")
        }
        try db.write { db in
            try db.execute(sql: "DELETE FROM review WHERE synced_at IS NULL = 0 AND id NOT IN (SELECT id FROM outbox)")
            for row in rows {
                try db.execute(sql: """
                    INSERT OR REPLACE INTO review (id, osm_type, osm_id, rating, text, author_did, author_handle, created_at, synced_at)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """, arguments: [row["id"], row["osm_type"], row["osm_id"], row["rating"],
                                     row["text"], row["author_did"], row["author_handle"],
                                     row["created_at"], row["synced_at"]])
            }
        }
    }

    private func refreshOutboxCount() {
        outboxCount = ((try? db.read { db in try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM outbox") }) ?? 0)
    }
}

extension PendingReview: FetchableRecord, PersistableRecord {
    public static let databaseTableName = "outbox"

    public init(row: Row) {
        review = (try? JSONDecoder.dateAware.decode(Review.self, from: Data((row["reviewJSON"] as String).utf8)))!
        queuedAt = row["queuedAt"]
        attempts = row["attempts"]
        lastError = row["lastError"]
    }

    public func encode(to container: inout PersistenceContainer) {
        container["id"] = review.id.uuidString
        container["reviewJSON"] = String(data: try! JSONEncoder.dateAware.encode(review), encoding: .utf8)
        container["queuedAt"] = queuedAt
        container["attempts"] = attempts
        container["lastError"] = lastError
    }
}

extension Review: FetchableRecord, PersistableRecord {
    public static let databaseTableName = "review"

    public init(row: Row) {
        id = UUID(uuidString: row["id"]) ?? UUID()
        osmType = row["osmType"]
        osmID = row["osmID"]
        rating = row["rating"]
        text = row["text"]
        authorDID = row["authorDID"]
        authorHandle = row["authorHandle"]
        createdAt = row["createdAt"]
        syncedAt = row["syncedAt"]
    }

    public func encode(to container: inout PersistenceContainer) {
        container["id"] = id.uuidString
        container["osmType"] = osmType
        container["osmID"] = osmID
        container["rating"] = rating
        container["text"] = text
        container["authorDID"] = authorDID
        container["authorHandle"] = authorHandle
        container["createdAt"] = createdAt
        container["syncedAt"] = syncedAt
    }
}
