import Foundation
import GRDB
import CoreLocation

/// Local-first bookmark storage (GRDB) with KML/GeoJSON export.
///
/// Sync: v1 keeps everything in the local database. v2 adds CloudKit mirroring
/// (or ATProto Spaces, which entered beta Dec 2026 and syncs private app data
/// across ATmosphere apps). The store is intentionally sync-agnostic: sync layers
/// read the same tables.
public final class BookmarkStore: ObservableObject {
    /// The shared store; falls back to an in-memory database when the on-disk
    /// one cannot be opened, so the app keeps running.
    public static let shared: BookmarkStore = {
        guard let store = try? BookmarkStore() else {
            guard let memory = try? BookmarkStore(inMemory: true) else {
                fatalError("BookmarkStore could not be opened even in memory")
            }
            return memory
        }
        return store
    }()

    @Published public private(set) var bookmarks: [Bookmark] = []

    private let db: DatabaseQueue

    public init(inMemory: Bool = false) throws {
        if inMemory {
            db = try DatabaseQueue()
        } else {
            let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            try FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)
            db = try DatabaseQueue(path: docs.appendingPathComponent("bookmarks.sqlite").path)
        }
        try migrage()
        refresh()
    }

    private func migrage() throws {
        var migrator = DatabaseMigrator()
        migrator.registerMigration("v1") { db in
            try db.create(table: "bookmark") { t in
                t.column("id", .text).primaryKey()
                t.column("osmType", .text)
                t.column("osmID", .integer)
                t.column("name", .text).notNull()
                t.column("latitude", .double).notNull()
                t.column("longitude", .double).notNull()
                t.column("folder", .text)
                t.column("note", .text)
                t.column("tagsJSON", .text).notNull()
                t.column("createdAt", .datetime).notNull()
            }
        }
        try migrator.migrate(db)
    }

    // MARK: - CRUD

    public func add(_ bookmark: Bookmark) {
        _ = try? db.write { db in
            try bookmark.insert(db)
        }
        refresh()
    }

    public func remove(id: UUID) {
        _ = try? db.write { db in
            try Bookmark.deleteOne(db, key: id.uuidString)
        }
        refresh()
    }

    public func isSaved(osmType: String, osmID: Int64) -> Bool {
        let b = bookmarks.first { $0.osmType == osmType && $0.osmID == osmID }
        return b != nil
    }

    public func refresh() {
        bookmarks = (try? db.read { db in try Bookmark.order(Column("createdAt").desc).fetchAll(db) }) ?? []
        objectWillChange.send()
    }

    // MARK: - Export

    /// KML export, compatible with Organic Maps / OsmAnd / Google Earth.
    public func exportKML() throws -> String {
        var kml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <kml xmlns="http://www.opengis.net/kml/2.2">
        <Document>
        """
        for b in bookmarks {
            kml += """
            <Placemark>
              <name>\(escapeXML(b.name))</name>
              \(b.note.map { "<description>\(escapeXML($0))</description>" } ?? "")
              <Point><coordinates>\(b.longitude),\(b.latitude),0</coordinates></Point>
            </Placemark>
            """
        }
        kml += "</Document>\n</kml>"
        return kml
    }

    public func exportGeoJSON() throws -> String {
        let features = bookmarks.map { b in
            """
            {"type":"Feature","geometry":{"type":"Point","coordinates":[\(b.longitude),\(b.latitude)]},\
            "properties":{"name":\(jsonString(b.name)),"osm_type":\(jsonString(b.osmType ?? "")),\
            "osm_id":\(b.osmID.map(String.init) ?? "null"),"tags":\(jsonString(b.tags.joined(separator: ",")))}}
            """
        }
        let joined = features.joined(separator: ",")
        return "{\"type\":\"FeatureCollection\",\"features\":[\(joined)]}"
    }

    private func escapeXML(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    private func jsonString(_ s: String) -> String {
        let data = try! JSONEncoder().encode(s)
        return String(data: data, encoding: .utf8) ?? "\"\""
    }
}

// GRDB persistence for Bookmark. (Bookmark itself is already Codable.)
extension Bookmark: FetchableRecord, PersistableRecord {
    public static let databaseTableName = "bookmark"

    public init(row: Row) {
        id = UUID(uuidString: row["id"] ?? UUID().uuidString) ?? UUID()
        osmType = row["osmType"]
        osmID = row["osmID"]
        name = row["name"]
        latitude = row["latitude"]
        longitude = row["longitude"]
        folder = row["folder"]
        note = row["note"]
        tags = (row["tagsJSON"] as String?)
            .flatMap { try? JSONDecoder().decode([String].self, from: Data($0.utf8)) } ?? []
        createdAt = row["createdAt"]
    }

    public func encode(to container: inout PersistenceContainer) {
        container["id"] = id.uuidString
        container["osmType"] = osmType
        container["osmID"] = osmID
        container["name"] = name
        container["latitude"] = latitude
        container["longitude"] = longitude
        container["folder"] = folder
        container["note"] = note
        container["tagsJSON"] = String(data: try! JSONEncoder().encode(tags), encoding: .utf8)
        container["createdAt"] = createdAt
    }
}
