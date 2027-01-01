import CWayfinderZlib
import Foundation

/// The list of maps that can be downloaded. pipeline/publish.py writes it.
public struct Catalog: Codable, Hashable, Sendable {
    public var maps: [Map]
    /// Countries' main roads and trains (`Network`).
    public var networks: [Map] = []

    /// One file of a map. It's compressed with gzip on the way.
    public struct File: Codable, Hashable, Sendable {
        /// Its place in the map's folder, such as places.sqlite.
        public var path: String
        public var url: URL
        /// How much there is to download, in bytes.
        public var download: Int
        /// The SHA-256 of what's downloaded, in hex. Files with the same one are the same.
        public var sha256: String
        /// Whether it's a tar file with a whole folder, because a host has room for so many files only.
        public var isFolder: Bool?

        public init(path: String, url: URL, download: Int, sha256: String, isFolder: Bool? = nil) {
            (self.path, self.url, self.download, self.sha256, self.isFolder) = (path, url, download, sha256, isFolder)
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
        public func isNewer(than other: PackInfo) -> Bool {
            // A network's regions are in its own manifest, and the list only has those without a map
            var (new, old) = (info, other)
            (new.regions, old.regions) = (nil, nil)
            return new != old && !old.isNewer(than: new)
        }

        /// Names become folders and files, so they can't lead anywhere else.
        var isSafe: Bool {
            isPlain(info.id[...]) && info.bbox.count == 4 && files.contains { $0.path == "manifest.json" }
                && files.allSatisfy { isPlainPath($0.path) && $0.sha256.count == 64 && isPlain($0.sha256[...]) }
        }
    }

    public init(maps: [Map], networks: [Map] = []) { (self.maps, self.networks) = (maps, networks) }

    /// The maps that this version of the app can read. The list may hold a map in several formats, for older apps.
    public init(json: Data, format: Int = Pack.format) throws {
        struct Entry: Decodable {
            let map: Map?
            init(from decoder: Decoder) throws { map = try? Map(from: decoder) }
        }
        struct List: Decodable { let maps: [Entry], networks: [Entry]? }
        func newest(_ all: [Entry]) -> [Map] {
            var best: [String: Map] = [:]
            for map in all.compactMap(\.map) where map.isSafe && map.info.format <= format {
                if let other = best[map.id], !map.isNewer(than: other.info) { continue }
                best[map.id] = map
            }
            // The first maps were of single cities, in an older format. The maps of whole regions take their place
            let current = best.values.filter { $0.info.format == format }
            best = best.filter { _, map in map.info.format == format || !current.contains { $0.info.contains(map.info.start.coordinate) } }
            return best.values.sorted { ($0.info.country, $0.info.name) < ($1.info.country, $1.info.name) }
        }
        let list = try JSONDecoder().decode(List.self, from: json)
        (maps, networks) = (newest(list.maps), newest(list.networks ?? []))
    }
}

/// A file comes in parts, so that a download that broke off only takes the missing ones.
extension Catalog.File {
    /// How many bytes a part has, except the last one.
    public static let partSize = 16 << 20

    /// The bytes of each part. A file on this device, which only tests have, comes whole.
    public func parts(of size: Int = partSize) -> [Range<Int>] {
        guard download > 0, size > 0 else { return [] }
        let size = url.isFileURL ? download : min(size, download)
        return stride(from: 0, to: download, by: size).map { $0 ..< min($0 + size, download) }
    }

    /// What a part is called in the map's folder until the file is put together. It says which bytes it has, so that the size of the parts can change.
    public func partName(_ range: Range<Int>) -> String { "\(sha256)-\(range.lowerBound)-\(range.upperBound)" }

    /// Where the file is once it's put together.
    public func whole(in folder: URL) -> URL { folder.appendingPathComponent(sha256 + ".gz") }

    /// Puts the parts together and deletes them on the way, so that it takes the space of one more part only. It can go on after it was interrupted.
    public func join(_ parts: [Range<Int>], in folder: URL) throws -> URL {
        let files = FileManager.default, whole = whole(in: folder), place = { (part: Range<Int>) in folder.appendingPathComponent(partName(part)) }
        if let first = parts.first, !files.fileExists(atPath: whole.path) { try files.moveItem(at: place(first), to: whole) }
        let here = fileSize(whole), out = try FileHandle(forUpdating: whole)
        defer { try? out.close() }
        for part in parts where part.upperBound > here {
            // Drops what an interrupted try wrote of this part
            try out.truncate(atOffset: UInt64(part.lowerBound))
            let source = try FileHandle(forReadingFrom: place(part))
            defer { try? source.close() }
            while let piece = try source.read(upToCount: 1 << 20), !piece.isEmpty { try out.write(contentsOf: piece) }
            try out.synchronize()
            try files.removeItem(at: place(part))
        }
        return whole
    }
}

/// A file's size in bytes, 0 when there is none.
public func fileSize(_ url: URL) -> Int { ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.intValue ?? 0 }

/// A region that has one map or several parts.
public struct MapRegion: Hashable, Sendable, Identifiable {
    public var name: String
    public var maps: [Catalog.Map]

    public var id: String { name }
    public var hasParts: Bool { maps.contains { $0.info.region != nil } }
    public var download: Int { maps.reduce(0) { $0 + $1.download } }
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

    /// The maps that can be downloaded, with the parts of a region together.
    public var regions: [MapRegion] {
        others.reduce(into: []) { all, map in
            let name = map.info.region ?? map.info.name
            if all.last?.name == name { all[all.count - 1].maps.append(map) } else { all.append(MapRegion(name: name, maps: [map])) }
        }
    }

    public init(name: String, here: [PackInfo] = [], others: [Catalog.Map] = []) { (self.name, self.here, self.others) = (name, here, others) }

    /// The countries of all these maps, by name.
    /// - Parameter more: countries that are there also without a map, because they have a network.
    public static func all(here: [PackInfo], others: [Catalog.Map], more: [String] = []) -> [MapCountry] {
        var countries = Dictionary(more.map { ($0, MapCountry(name: $0)) }) { a, _ in a }
        for info in here { countries[info.country, default: MapCountry(name: info.country)].here.append(info) }
        for map in others { countries[map.info.country, default: MapCountry(name: map.info.country)].others.append(map) }
        let isBefore = { (a: String, b: String) in a.localizedStandardCompare(b) == .orderedAscending }
        return countries.values.map { country in
            var country = country
            // A region's parts are next to each other
            let isFirst = { (a: PackInfo, b: PackInfo) in
                let (x, y) = (a.region ?? a.name, b.region ?? b.name)
                return x == y ? isBefore(a.name, b.name) : isBefore(x, y)
            }
            country.here.sort(by: isFirst)
            country.others.sort { isFirst($0.info, $1.info) }
            return country
        }
        .sorted { isBefore($0.name, $1.name) }
    }
}

extension PackInfo {
    /// Whether its format or its data is newer.
    public func isNewer(than other: PackInfo) -> Bool { (format, date) > (other.format, other.date) }
}

private func isPlain(_ text: Substring) -> Bool {
    !text.isEmpty && !text.hasPrefix(".") && text.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "-_.".contains($0)) }
}

private func isPlainPath(_ text: String) -> Bool { text.split(separator: "/", omittingEmptySubsequences: false).allSatisfy(isPlain) }

/// A gzip file that is read a piece at a time.
private final class Packed {
    private let file: gzFile
    private let name: String
    private var piece = [UInt8](repeating: 0, count: 1 << 20)

    init(_ url: URL) throws {
        name = url.lastPathComponent
        guard let file = gzopen(url.path, "rb") else { throw Pack.Problem.damaged(name) }
        self.file = file
    }

    deinit { gzclose(file) }

    /// The next bytes, fewer than asked for only at the end.
    func read(_ most: Int) throws -> ArraySlice<UInt8> {
        let count = Int(gzread(file, &piece, UInt32(min(most, piece.count))))
        guard count >= 0 else { throw Pack.Problem.damaged(name) }
        if count < most, count < piece.count {
            // A file that ends too early only says so here
            var status: Int32 = 0
            _ = gzerror(file, &status)
            guard status == Z_OK || status == Z_STREAM_END else { throw Pack.Problem.damaged(name) }
        }
        return piece[0 ..< count]
    }

    /// Writes the next bytes into a new file, all when there is no count.
    func write(_ count: Int = .max, to target: URL) throws {
        guard FileManager.default.createFile(atPath: target.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
        let out = try FileHandle(forWritingTo: target)
        defer { try? out.close() }
        var left = count
        while left > 0 {
            let piece = try read(left)
            if piece.isEmpty {
                if count == .max { return }
                throw Pack.Problem.damaged(name)
            }
            try out.write(contentsOf: piece)
            left -= piece.count
        }
    }
}

/// Unpacks a gzip file into another file.
public func unpack(_ source: URL, to target: URL) throws { try Packed(source).write(to: target) }

/// Unpacks a tar file, packed with gzip, into a new folder. It has only files with short, plain names, as publish.py writes them.
public func unpackFolder(_ source: URL, to folder: URL) throws {
    let packed = try Packed(source), damaged = Pack.Problem.damaged(source.lastPathComponent)
    while true {
        let head = Array(try packed.read(512))
        guard head.count == 512 else { throw damaged }
        // Empty blocks end it. A file that ends too early says so behind them
        if head[0] == 0 {
            while try !packed.read(1 << 20).isEmpty {}
            return
        }
        let text = { (range: Range<Int>) in String(decoding: head[range].prefix { $0 != 0 && $0 != 32 }, as: UTF8.self) }
        let path = text(0 ..< 100)
        guard isPlainPath(path), let size = Int(text(124 ..< 136), radix: 8), size >= 0, head[156] == UInt8(ascii: "0") else { throw damaged }
        let target = folder.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try packed.write(size, to: target)
        _ = try packed.read((512 - size % 512) % 512)
    }
}
