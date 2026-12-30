import CoreLocation

/// A point of interest or address result, coming from the packaged search index.
public struct Place: Identifiable, Hashable, Codable {
    public var id: Int64          // rowid in search.sqlite
    public var osmType: String    // "node" | "way" | "relation"
    public var osmID: Int64
    public var name: String
    public var category: String   // e.g. "cafe", "library", "peak"
    public var latitude: Double
    public var longitude: Double
    public var address: String?
    /// Free-text semantic summary built at index time (e.g. "laptop-friendly · quiet corners").
    public var semanticHints: String?

    public var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }

    public init(id: Int64, osmType: String, osmID: Int64, name: String, category: String,
                latitude: Double, longitude: Double, address: String? = nil,
                semanticHints: String? = nil) {
        self.id = id
        self.osmType = osmType
        self.osmID = osmID
        self.name = name
        self.category = category
        self.latitude = latitude
        self.longitude = longitude
        self.address = address
        self.semanticHints = semanticHints
    }
}

/// A hit from the hybrid search, carrying where it came from so the UI can badge it.
public struct SearchHit: Identifiable, Hashable {
    public enum Origin: String { case keyword, semantic, fused }
    public var place: Place
    public var origin: Origin
    public var score: Double
    public var id: Int64 { place.id }

    public init(place: Place, origin: Origin, score: Double) {
        self.place = place
        self.origin = origin
        self.score = score
    }
}
