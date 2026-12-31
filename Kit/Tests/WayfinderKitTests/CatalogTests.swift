import Foundation
import Testing
@testable import WayfinderKit

@Suite struct CatalogTests {
    private func map(_ id: String = "bologna", format: Int = Pack.format, date: String = "2026-12-21", path: String = "map.mbtiles") throws -> Catalog.Map {
        var info = try Packs.bologna.get().info
        (info.id, info.format, info.date) = (id, format, date)
        let url = try #require(URL(string: "https://example.org/a.gz")), sha = String(repeating: "a", count: 64)
        return Catalog.Map(info: info, files: ["manifest.json", path].map { Catalog.File(path: $0, url: url, download: 5, sha256: sha) })
    }

    private func read(_ maps: Catalog.Map...) throws -> [Catalog.Map] { try Catalog(json: JSONEncoder().encode(Catalog(maps: maps))).maps }

    @Test func takesTheNewestMapThatTheAppCanRead() throws {
        let found = try read(map(format: Pack.format - 1), map(), map(format: Pack.format + 1), map("new", format: Pack.format + 1))
        #expect(found == [try map()])
    }

    @Test(arguments: ["../map.mbtiles", "/map.mbtiles", "timetable//tt.bin", "timetable/..", ".hidden", ""])
    func leavesOutNamesThatLeadElsewhere(_ path: String) throws {
        #expect(try read(map(path: path)).isEmpty)
        #expect(try read(map("a/b")).isEmpty && read(map("..")).isEmpty)
    }

    @Test func oneStrangeMapDoesNotHideTheOthers() throws {
        let good = String(decoding: try JSONEncoder().encode(map()), as: UTF8.self)
        #expect(try Catalog(json: Data(#"{"maps":[{"info":{"id":4}},\#(good)],"more":1}"#.utf8)).maps.count == 1)
        #expect(throws: (any Error).self) { try Catalog(json: Data("<html>".utf8)) }
    }

    @Test func aNewTimetableIsAnUpdateAndAnOlderMapIsNot() throws {
        let here = try map().info
        var sameDay = try map()
        #expect(!sameDay.isNewer(than: here))
        sameDay.info.timetables[0].last = "2028-01-01"
        #expect(sameDay.isNewer(than: here))
        #expect(try map(date: "2027-01-01").isNewer(than: here) && !map(date: "2026-01-01").isNewer(than: here))
    }

    @Test func groupsMapsByCountry() throws {
        let made = { (name: String, country: String) in
            var map = try self.map(name)
            (map.info.name, map.info.country) = (name, country)
            return map
        }
        let here = [try made("Tuscany", "Italy").info, try made("Lazio", "Italy").info]
        let others = [try made("Vienna", "Austria"), try made("Umbria", "Italy"), try made("Provence", "France"), try made("Île-de-France", "France"), try made("Abruzzo", "Italy")]
        let countries = MapCountry.all(here: here, others: others)
        #expect(countries.map(\.name) == ["Austria", "France", "Italy"])
        #expect(countries.map { $0.here.map(\.name) } == [[], [], ["Lazio", "Tuscany"]])
        #expect(countries.map { $0.others.map(\.info.name) } == [["Vienna"], ["Île-de-France", "Provence"], ["Abruzzo", "Umbria"]])
        #expect(countries[0].bytes == 0 && countries[2].bytes == 2 * here[0].bytes)
        #expect(MapCountry.all(here: [], others: []).isEmpty)
    }

    @Test func unpacksAndNoticesDamage() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let packed = folder.appendingPathComponent("a.gz"), out = folder.appendingPathComponent("a")
        // "Wayfinder " 200 times
        let gz = try #require(Data(base64Encoded: "H4sIAAAAAAAC/wtPrEzLzEtJLVIIH2WNskZZo6xR1ihrlDVEWQBV8aeI0AcAAA=="))
        try gz.write(to: packed)
        try unpack(packed, to: out)
        #expect(try Data(contentsOf: out) == Data(String(repeating: "Wayfinder ", count: 200).utf8))
        try gz.dropLast(12).write(to: packed)
        #expect(throws: (any Error).self) { try unpack(packed, to: out) }
    }
}
