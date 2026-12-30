import Foundation

/// Mirrors schemas/region-manifest.schema.json — the manifest inside every .wayfinderpack.
public struct RegionManifest: Codable, Identifiable, Hashable {
    public struct Layer: Codable, Hashable {
        public var file: String          // e.g. "map.mbtiles"
        public var version: String
        public var sha256: String
        public var bytes: Int64

        public init(file: String, version: String, sha256: String, bytes: Int64) {
            self.file = file
            self.version = version
            self.sha256 = sha256
            self.bytes = bytes
        }
    }

    public var id: String                 // "berlin"
    public var name: String               // "Berlin"
    public var schemaVersion: Int         // manifest schema version, currently 1
    public var osmDataTimestamp: Date     // when the source extract was generated
    public var boundingBox: [Double]      // [minLon, minLat, maxLon, maxLat]
    public var layers: [String: Layer]    // keys: "map", "routing", "search", "transit", "reviews"

    public init(id: String, name: String, schemaVersion: Int = 1, osmDataTimestamp: Date,
                boundingBox: [Double], layers: [String: Layer]) {
        self.id = id
        self.name = name
        self.schemaVersion = schemaVersion
        self.osmDataTimestamp = osmDataTimestamp
        self.boundingBox = boundingBox
        self.layers = layers
    }
}

/// A region as the app sees it: manifest + where it lives on disk.
public struct InstalledRegion: Identifiable, Hashable {
    public var id: String { manifest.id }
    public var manifest: RegionManifest
    public var directoryURL: URL
    public var totalBytes: Int64 {
        manifest.layers.values.reduce(0) { $0 + $1.bytes }
    }
}
