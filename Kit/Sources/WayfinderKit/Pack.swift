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
    public var bbox: [Double]
    /// Where directions start from when the person is somewhere else.
    public var start: Start
    public var timezone: String
    /// The day the map's data is from, such as 2026-12-21.
    public var date: String
    public var sizes: [String: Int]
    public var timetables: [Timetable.Feed]

    public var box: Box { Box(west: bbox[0], south: bbox[1], east: bbox[2], north: bbox[3]) }
    public var bytes: Int { sizes.values.reduce(0, +) }
}

/// One area's offline map: a folder with the drawn map, the places, the directions and the timetable.
public final class Pack: Sendable, Identifiable {
    public static let format = 3

    public enum Problem: Error, Equatable {
        case notAMap
        case needsNewerApp
        case damaged(String)
    }

    public let info: PackInfo
    public let folder: URL
    /// Came inside the app, so it can't be deleted.
    public let isBuiltIn: Bool
    public let places: PlaceIndex
    public let timetable: Timetable?
    private let tiles: Database

    public var id: String { info.id }
    public var directionsFile: URL { folder.appendingPathComponent("routing.tar") }

    public init(folder: URL, isBuiltIn: Bool = false) throws {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent("manifest.json")),
              let head = try? JSONDecoder().decode([String: Lenient].self, from: data), let format = head["format"]?.int else { throw Problem.notAMap }
        guard format <= Self.format else { throw Problem.needsNewerApp }
        guard let info = try? JSONDecoder().decode(PackInfo.self, from: data), info.bbox.count == 4 else { throw Problem.notAMap }
        for (part, size) in info.sizes {
            guard let file = Self.files[part] else { continue }
            guard Self.bytes(folder.appendingPathComponent(file)) == size else { throw Problem.damaged(file) }
        }
        self.info = info
        self.folder = folder
        self.isBuiltIn = isBuiltIn
        do {
            tiles = try Database(readOnly: folder.appendingPathComponent("map.mbtiles"))
            places = try PlaceIndex(file: folder.appendingPathComponent("places.sqlite"), home: info.box)
        } catch { throw Problem.damaged("\(error)") }
        timetable = info.sizes["timetable"] == nil ? nil
            : try? Timetable(folder: folder.appendingPathComponent("timetable"), feeds: info.timetables, timezone: TimeZone(identifier: info.timezone) ?? .current)
    }

    /// The size of a file, or of all files in a folder.
    private static func bytes(_ url: URL) -> Int {
        let files = FileManager.default
        return ([""] + (files.subpaths(atPath: url.path) ?? [])).reduce(0) { sum, name in
            let found = try? files.attributesOfItem(atPath: name.isEmpty ? url.path : url.appendingPathComponent(name).path)
            return found?[.type] as? FileAttributeType == .typeRegular ? sum + ((found?[.size] as? NSNumber)?.intValue ?? 0) : sum
        }
    }

    static let files = ["map": "map.mbtiles", "directions": "routing.tar", "places": "places.sqlite", "timetable": "timetable"]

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
