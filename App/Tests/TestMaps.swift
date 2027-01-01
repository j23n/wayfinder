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

    /// Two halves of Bologna, west and east of a point where a street goes from one into the other. Each has all of its roads and
    /// timetables, as neighboring maps have some of each other's.
    static func halves(at c: Coordinate, in folder: URL) throws -> (west: URL, east: URL) {
        let source = self.folder.appending(path: "bologna"), files = FileManager.default, whole = try Pack(folder: source).info
        func half(_ id: String, other: String, _ box: [Double]) throws -> URL {
            let place = folder.appending(path: id)
            var info = whole
            (info.id, info.name, info.bbox) = (id, id.capitalized, box)
            info.crossings = Crossings(points: [Crossing(map: other, road: 4, way: .both, coordinate: c)], minutes: Data([0]))
            try files.createDirectory(at: place, withIntermediateDirectories: true)
            for file in try files.contentsOfDirectory(atPath: source.path) where file != "manifest.json" {
                try files.copyItem(at: source.appending(path: file), to: place.appending(path: file))
            }
            try JSONEncoder().encode(info).write(to: place.appending(path: "manifest.json"))
            return place
        }
        let b = whole.bbox
        return (try half("west", other: "east", [b[0], b[1], c.lon, b[3]]), try half("east", other: "west", [c.lon, b[1], b[2], b[3]]))
    }
}
