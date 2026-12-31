import CWayfinderZlib
import Foundation

/// The list of maps that can be downloaded. pipeline/publish.py writes it.
public struct Catalog: Codable, Hashable, Sendable {
    public var maps: [Map]

    /// One file of a map. It's compressed with gzip on the way.
    public struct File: Codable, Hashable, Sendable {
        /// Its place in the map's folder, such as timetable/tt.bin.
        public var path: String
        public var url: URL
        /// How much there is to download, in bytes.
        public var download: Int
        /// The SHA-256 of what's downloaded, in hex. Files with the same one are the same.
        public var sha256: String

        public init(path: String, url: URL, download: Int, sha256: String) {
            (self.path, self.url, self.download, self.sha256) = (path, url, download, sha256)
        }
    }

    public struct Map: Codable, Hashable, Sendable, Identifiable {
        public var info: PackInfo
        public var files: [File]

        public var id: String { info.id }
        public var download: Int { files.reduce(0) { $0 + $1.download } }

        public init(info: PackInfo, files: [File]) {
            self.info = info
            self.files = files
        }

        /// Whether it should replace a map on the device: its data or only its timetables are newer.
        public func isNewer(than other: PackInfo) -> Bool { info != other && !other.isNewer(than: info) }

        /// Names become folders and files, so they can't lead anywhere else.
        var isSafe: Bool {
            let isPlain = { (text: Substring) in !text.isEmpty && !text.hasPrefix(".") && text.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "-_.".contains($0)) } }
            return isPlain(info.id[...]) && info.bbox.count == 4 && files.contains { $0.path == "manifest.json" } && files.allSatisfy { file in
                file.path.split(separator: "/", omittingEmptySubsequences: false).allSatisfy(isPlain) && file.sha256.count == 64 && isPlain(file.sha256[...])
            }
        }
    }

    public init(maps: [Map]) { self.maps = maps }

    /// The maps that this version of the app can read. The list may hold a map in several formats, for older apps.
    public init(json: Data, format: Int = Pack.format) throws {
        struct Entry: Decodable {
            let map: Map?
            init(from decoder: Decoder) throws { map = try? Map(from: decoder) }
        }
        struct List: Decodable { let maps: [Entry] }
        var best: [String: Map] = [:]
        for map in try JSONDecoder().decode(List.self, from: json).maps.compactMap(\.map) where map.isSafe && map.info.format <= format {
            if let other = best[map.id], !map.isNewer(than: other.info) { continue }
            best[map.id] = map
        }
        maps = best.values.sorted { ($0.info.country, $0.info.name) < ($1.info.country, $1.info.name) }
    }
}

/// A country's maps, each group by name.
public struct MapCountry: Hashable, Sendable, Identifiable {
    public var name: String
    /// The maps on the device.
    public var here: [PackInfo]
    /// The maps that can be downloaded.
    public var others: [Catalog.Map]

    public var id: String { name }
    public var bytes: Int { here.reduce(0) { $0 + $1.bytes } }

    public init(name: String, here: [PackInfo] = [], others: [Catalog.Map] = []) { (self.name, self.here, self.others) = (name, here, others) }

    /// The countries of all these maps, by name.
    public static func all(here: [PackInfo], others: [Catalog.Map]) -> [MapCountry] {
        var countries: [String: MapCountry] = [:]
        for info in here { countries[info.country, default: MapCountry(name: info.country)].here.append(info) }
        for map in others { countries[map.info.country, default: MapCountry(name: map.info.country)].others.append(map) }
        let isBefore = { (a: String, b: String) in a.localizedStandardCompare(b) == .orderedAscending }
        return countries.values.map { country in
            var country = country
            country.here.sort { isBefore($0.name, $1.name) }
            country.others.sort { isBefore($0.info.name, $1.info.name) }
            return country
        }
        .sorted { isBefore($0.name, $1.name) }
    }
}

extension PackInfo {
    /// Whether its format or its data is newer.
    public func isNewer(than other: PackInfo) -> Bool { (format, date) > (other.format, other.date) }
}

/// Unpacks a gzip file into another file, a piece at a time.
public func unpack(_ source: URL, to target: URL) throws {
    guard let file = gzopen(source.path, "rb") else { throw Pack.Problem.damaged(source.lastPathComponent) }
    defer { gzclose(file) }
    guard FileManager.default.createFile(atPath: target.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
    let out = try FileHandle(forWritingTo: target)
    defer { try? out.close() }
    var piece = [UInt8](repeating: 0, count: 1 << 20)
    while true {
        let count = gzread(file, &piece, UInt32(piece.count))
        guard count >= 0 else { throw Pack.Problem.damaged(source.lastPathComponent) }
        if count == 0 { break }
        try out.write(contentsOf: piece[0 ..< Int(count)])
    }
    // A file that ends too early only says so here
    var status: Int32 = 0
    _ = gzerror(file, &status)
    guard status == Z_OK || status == Z_STREAM_END else { throw Pack.Problem.damaged(source.lastPathComponent) }
}
