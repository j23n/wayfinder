import CWayfinderZlib
import Foundation

/// What manifest.json says about an area's offline map.
public struct PackInfo: Codable, Hashable, Sendable, Identifiable {
    public struct Start: Codable, Hashable, Sendable {
        public var name: String
        public var lat: Double
        public var lon: Double
        public var coordinate: Coordinate { Coordinate(lat: lat, lon: lon) }
    }

    public var format: Int
    public var id: String
    public var name: String
    public var country: String
    /// The state or region that this is a part of, such as Lombardy for Milan. Nil for a whole one.
    public var region: String?
    public var bbox: [Double]
    /// The edge of the area, when it isn't the box.
    public var border: Border?
    /// Where directions start from when the person is somewhere else.
    public var start: Start
    public var timezone: String
    /// The day the map's data is from, such as 2026-12-21.
    public var date: String
    public var sizes: [String: Int]
    public var timetables: [Timetable.Feed]
    /// The day the timetable was built, which is the first one it has.
    public var timetablesFrom: String?
    /// Where main roads go on in the next maps. Older maps don't say.
    public var crossings: Crossings?
    /// A country's regions. Only a `Network` has them, and in the list of maps only those without a map of their own.
    public var regions: [PackInfo]?

    enum CodingKeys: String, CodingKey {
        case format, id, name, country, region, bbox, border, start, timezone, date, sizes, timetables, timetablesFrom = "timetables_from", crossings, regions
    }

    public var box: Box { Box(west: bbox[0], south: bbox[1], east: bbox[2], north: bbox[3]) }
    public var bytes: Int { sizes.values.reduce(0, +) }

    /// Whether the area has a point in it.
    public func contains(_ p: Coordinate) -> Bool { box.contains(p) && border?.contains(p) != false }

    /// The shape of the area. Each polygon is its closed outer line, and then those of its holes.
    public var polygons: [[[Coordinate]]] {
        border?.polygons ?? [[[(bbox[0], bbox[1]), (bbox[2], bbox[1]), (bbox[2], bbox[3]), (bbox[0], bbox[3]), (bbox[0], bbox[1])].map { Coordinate(lat: $0.1, lon: $0.0) }]]
    }
}

/// The edge of an area that follows a region's borders. The manifest has each line as a polyline.
public struct Border: Codable, Hashable, Sendable {
    /// Each polygon is its closed outer line, and then those of its holes.
    public let polygons: [[[Coordinate]]]

    public init(polygons: [[[Coordinate]]]) { self.polygons = polygons }

    public init(from decoder: Decoder) throws {
        polygons = try decoder.singleValueContainer().decode([[String]].self).map { $0.map(Polyline.decode) }
    }

    public func encode(to encoder: Encoder) throws {
        var values = encoder.singleValueContainer()
        try values.encode(polygons.map { $0.map(Polyline.encode) })
    }

    public func contains(_ p: Coordinate) -> Bool {
        var isInside = false
        for line in polygons.joined() {
            for (a, b) in zip(line, line.dropFirst()) where (a.lat > p.lat) != (b.lat > p.lat) {
                if p.lon < a.lon + (p.lat - a.lat) / (b.lat - a.lat) * (b.lon - a.lon) { isInside.toggle() }
            }
        }
        return isInside
    }
}

/// One area's offline map: a folder with the drawn map, the places, the lines, the directions, the timetable and the articles.
public final class Pack: Sendable, Identifiable {
    public static let format = 4

    public enum Problem: Error, Equatable {
        case notAMap
        case needsNewerApp
        case damaged(String)
    }

    public let info: PackInfo
    public let folder: URL
    public let places: PlaceIndex
    private let opening: Later<Timetable?>
    public var timetable: Timetable? { opening.value }
    /// Nil in a map from before there were trails.
    public let trails: TrailIndex?
    /// Nil in a map from before there were lines.
    public let railways: RailwayIndex?
    /// Older maps have none.
    public let articles: ArticleIndex?
    private let tiles: Database

    public var id: String { info.id }
    public var directionsFile: URL { folder.appendingPathComponent("routing.tar") }

    /// - Parameter isKnown: whether the map was opened before, so that its files are whole. To look at each of them takes the longest
    ///   part of opening a map.
    public init(folder: URL, isKnown: Bool = false) throws {
        info = try Self.info(in: folder, isKnown: isKnown)
        self.folder = folder
        do {
            tiles = try Database(readOnly: folder.appendingPathComponent("map.mbtiles"))
            places = try PlaceIndex(file: folder.appendingPathComponent("places.sqlite"), home: info.box, isKnown: isKnown)
            trails = info.sizes["trails"] == nil ? nil : try TrailIndex(file: folder.appendingPathComponent("trails.sqlite"), isKnown: isKnown)
            railways = info.sizes["railways"] == nil ? nil : try RailwayIndex(file: folder.appendingPathComponent("railways.sqlite"), isKnown: isKnown)
        } catch { throw Problem.damaged("\(error)") }
        articles = info.sizes["articles"] == nil ? nil : try? ArticleIndex(file: folder.appendingPathComponent("articles.sqlite"), isKnown: isKnown)
        opening = Self.timetable(info, in: folder)
    }

    /// The manifest in a folder. Unless the map is known, all files that it names have to be whole.
    static func info(in folder: URL, isKnown: Bool) throws -> PackInfo {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent("manifest.json")),
              let head = try? JSONDecoder().decode([String: Lenient].self, from: data), let format = head["format"]?.int else { throw Problem.notAMap }
        guard format <= Self.format else { throw Problem.needsNewerApp }
        guard let info = try? JSONDecoder().decode(PackInfo.self, from: data), info.bbox.count == 4 else { throw Problem.notAMap }
        for (part, size) in info.sizes where !isKnown {
            guard let file = Self.files[part] else { continue }
            guard Self.bytes(folder.appendingPathComponent(file)) == size else { throw Problem.damaged(file) }
        }
        return info
    }

    static func timetable(_ info: PackInfo, in folder: URL) -> Later<Timetable?> {
        Later {
            info.sizes["timetable"] == nil ? nil
                : try? Timetable(folder: folder.appendingPathComponent("timetable"), feeds: info.timetables, from: info.timetablesFrom, timezone: TimeZone(identifier: info.timezone) ?? .current)
        }
    }

    /// The size of a file, or of all files in a folder.
    private static func bytes(_ url: URL) -> Int {
        let files = FileManager.default
        return ([""] + (files.subpaths(atPath: url.path) ?? [])).reduce(0) { sum, name in
            let found = try? files.attributesOfItem(atPath: name.isEmpty ? url.path : url.appendingPathComponent(name).path)
            return found?[.type] as? FileAttributeType == .typeRegular ? sum + ((found?[.size] as? NSNumber)?.intValue ?? 0) : sum
        }
    }

    static let files = ["map": "map.mbtiles", "directions": "routing.tar", "places": "places.sqlite", "trails": "trails.sqlite", "railways": "railways.sqlite", "timetable": "timetable", "articles": "articles.sqlite"]

    /// A map tile, unpacked, or nil when the area has nothing there.
    public func tile(z: Int, x: Int, y: Int) -> Data? {
        let row = (1 << z) - 1 - y
        let found = try? tiles.rows("SELECT tile_data FROM tiles WHERE zoom_level=? AND tile_column=? AND tile_row=?", [.int(z), .int(x), .int(row)]) { $0.bytes(0) }
        return found?.first.flatMap { Data($0).unpacked() }
    }

    /// Whether a tile touches the area.
    public func covers(z: Int, x: Int, y: Int) -> Bool {
        let n = Double(1 << z)
        let west = Double(x) / n * 360 - 180, east = Double(x + 1) / n * 360 - 180
        let lat = { (v: Double) in atan(sinh(.pi * (1 - 2 * v / n))) * 180 / .pi }
        let north = lat(Double(y)), south = lat(Double(y + 1))
        let b = info.box
        return west < b.east && east > b.west && south < b.north && north > b.south
    }
}

/// A country's main roads and its trains, for long trips through regions whose maps aren't on the device. Its streets, its buses
/// and its places are only in those maps.
public final class Network: Sendable, Identifiable {
    public let info: PackInfo
    public let folder: URL
    private let opening: Later<Timetable?>
    public var timetable: Timetable? { opening.value }

    public var id: String { info.id }
    public var directionsFile: URL { folder.appendingPathComponent("routing.tar") }

    /// - Parameter isKnown: as for a `Pack`.
    public init(folder: URL, isKnown: Bool = false) throws {
        info = try Pack.info(in: folder, isKnown: isKnown)
        guard info.regions != nil else { throw Pack.Problem.notAMap }
        self.folder = folder
        opening = Pack.timetable(info, in: folder)
    }
}

/// Reads a manifest's numbers whatever else it holds, so a newer format says so instead of failing.
private struct Lenient: Decodable {
    let int: Int?
    init(from decoder: Decoder) throws {
        int = try? decoder.singleValueContainer().decode(Int.self)
    }
}

extension Data {
    /// The content of a gzip file, or the data itself when it isn't one.
    public func unpacked() -> Data? {
        guard count > 2, self[startIndex] == 0x1F, self[startIndex + 1] == 0x8B else { return self }
        var stream = z_stream()
        guard inflateInit2_(&stream, 15 + 32, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else { return nil }
        defer { inflateEnd(&stream) }
        var out = Data(), chunk = [UInt8](repeating: 0, count: 65536)
        var input = [UInt8](self)
        let finished = input.withUnsafeMutableBufferPointer { source -> Bool in
            stream.next_in = source.baseAddress
            stream.avail_in = UInt32(source.count)
            while true {
                let (status, written) = chunk.withUnsafeMutableBufferPointer { sink -> (Int32, Int) in
                    stream.next_out = sink.baseAddress
                    stream.avail_out = UInt32(sink.count)
                    let s = inflate(&stream, Z_NO_FLUSH)
                    return (s, sink.count - Int(stream.avail_out))
                }
                out.append(contentsOf: chunk[0 ..< written])
                if status == Z_STREAM_END { return true }
                if status != Z_OK || (written == 0 && stream.avail_in == 0) { return false }
            }
        }
        return finished ? out : nil
    }
}
