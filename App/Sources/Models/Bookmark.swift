import Foundation

/// A saved place. Local-first: stored in the app database, optionally synced via CloudKit.
public struct Bookmark: Codable, Identifiable, Hashable {
    public var id: UUID
    public var osmType: String?
    public var osmID: Int64?
    public var name: String
    public var latitude: Double
    public var longitude: Double
    public var folder: String?      // user-defined folder, nil = default
    public var note: String?
    public var tags: [String]
    public var createdAt: Date

    public init(id: UUID = UUID(), osmType: String? = nil, osmID: Int64? = nil,
                name: String, latitude: Double, longitude: Double,
                folder: String? = nil, note: String? = nil, tags: [String] = [],
                createdAt: Date = Date()) {
        self.id = id
        self.osmType = osmType
        self.osmID = osmID
        self.name = name
        self.latitude = latitude
        self.longitude = longitude
        self.folder = folder
        self.note = note
        self.tags = tags
        self.createdAt = createdAt
    }
}

/// Bookmark folders are just named groups; keep them lightweight.
public struct BookmarkFolder: Codable, Identifiable, Hashable {
    public var id: UUID
    public var name: String
    public var symbol: String?

    public init(id: UUID = UUID(), name: String, symbol: String? = nil) {
        self.id = id
        self.name = name
        self.symbol = symbol
    }
}
