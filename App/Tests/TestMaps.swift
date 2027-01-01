import CryptoKit
import Foundation
import WayfinderKit

/// Gordes and Bologna, which come with the tests and not with the app.
enum TestMaps {
    private final class Here {}

    static var folder: URL { (Bundle(for: Here.self).resourceURL ?? .temporaryDirectory).appending(path: "TestMaps") }

    /// Puts them where the app keeps its maps, as links, so that nothing is copied and deleting a map only deletes its link.
    static func put(in support: URL) throws {
        let maps = support.appending(path: "Maps")
        try FileManager.default.createDirectory(at: maps, withIntermediateDirectories: true)
        for id in ["bologna", "gordes"] {
            let link = maps.appending(path: id)
            if !FileManager.default.fileExists(atPath: link.path) { try FileManager.default.createSymbolicLink(at: link, withDestinationURL: folder.appending(path: id)) }
        }
    }

    /// Two halves of Bologna, west and east of a point where a street goes from one into the other.
    static func halves(at c: Coordinate, in folder: URL) throws -> (west: URL, east: URL) {
        let b = try Pack(folder: self.folder.appending(path: "bologna")).info.bbox
        return (try part("west", [b[0], b[1], c.lon, b[3]], [Crossing(map: "east", road: 4, way: .both, coordinate: c)], in: folder),
                try part("east", [c.lon, b[1], b[2], b[3]], [Crossing(map: "west", road: 4, way: .both, coordinate: c)], in: folder))
    }

    /// A map of a part of Bologna. It has all of the city's roads and timetables, as neighboring maps have some of each other's.
    static func part(_ id: String, _ box: [Double], _ crossings: [Crossing], minutes: Data = Data([0]), in folder: URL) throws -> URL {
        var info = try Pack(folder: self.folder.appending(path: "bologna")).info
        (info.id, info.name, info.bbox, info.crossings) = (id, id.capitalized, box, Crossings(points: crossings, minutes: minutes))
        return try copy(info, in: folder) { $0 != "manifest.json" }
    }

    /// The main roads and trains of a country with some maps. They are Bologna's whole roads and timetable.
    static func network(_ id: String, of regions: [PackInfo], in folder: URL) throws -> URL {
        var info = try Pack(folder: self.folder.appending(path: "bologna")).info
        info.country = regions.first?.country ?? info.country
        (info.id, info.name, info.regions) = (id, info.country, regions)
        info.sizes = info.sizes.filter { ["directions", "timetable"].contains($0.key) }
        return try copy(info, in: folder) { ["routing.tar", "timetable"].contains($0) }
    }

    private static func copy(_ info: PackInfo, in folder: URL, _ isWanted: (String) -> Bool) throws -> URL {
        let source = self.folder.appending(path: "bologna"), place = folder.appending(path: info.id)
        try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
        for file in try FileManager.default.contentsOfDirectory(atPath: source.path) where isWanted(file) {
            try FileManager.default.copyItem(at: source.appending(path: file), to: place.appending(path: file))
        }
        try JSONEncoder().encode(info).write(to: place.appending(path: "manifest.json"))
        return place
    }

    /// A map's entry in the list of maps, and its files in `web`. They aren't packed, which unpacking lets through.
    static func entry(_ info: PackInfo, in source: URL, web: URL, damaged: String? = nil) throws -> Catalog.Map {
        try FileManager.default.createDirectory(at: web, withIntermediateDirectories: true)
        var files: [Catalog.File] = []
        for path in try FileManager.default.contentsOfDirectory(atPath: source.path) {
            let isFolder = path == "timetable"
            var data = path == "manifest.json" ? try JSONEncoder().encode(info) : isFolder ? try tar(source.appending(path: path)) : try Data(contentsOf: source.appending(path: path))
            let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined(), url = web.appending(path: hash)
            if path == damaged { data = data.dropLast(1) }
            try data.write(to: url)
            files.append(Catalog.File(path: path, url: url, download: data.count, sha256: hash, isFolder: isFolder ? true : nil))
        }
        return Catalog.Map(info: info, files: files)
    }

    /// A tar file with everything in a folder, as pipeline/publish.py makes it.
    private static func tar(_ folder: URL) throws -> Data {
        var out = Data()
        for path in try FileManager.default.subpathsOfDirectory(atPath: folder.path) {
            guard let data = try? Data(contentsOf: folder.appending(path: path)) else { continue }
            var head = [UInt8](repeating: 0, count: 512)
            func put(_ text: String, at place: Int) { head.replaceSubrange(place ..< place + text.utf8.count, with: Array(text.utf8)) }
            put(path, at: 0)
            put(String(format: "%011o", data.count), at: 124)
            put("0", at: 156)
            out += head + data + [UInt8](repeating: 0, count: (512 - data.count % 512) % 512)
        }
        return out + [UInt8](repeating: 0, count: 1024)
    }
}
