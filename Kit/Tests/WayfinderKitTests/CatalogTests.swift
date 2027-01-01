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

    @Test func aRegionTakesThePlaceOfAnOldCity() throws {
        #expect(try read(map("bologna", format: Pack.format - 1), map("emilia")).map(\.id) == ["emilia"])
        var far = try map("sicily")
        far.info.bbox = [12, 36, 16, 39]
        #expect(try read(map("bologna", format: Pack.format - 1), far).count == 2)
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
        #expect(MapCountry.all(here: here, others: others, more: ["Spain", "Italy"]).map(\.name) == ["Austria", "France", "Italy", "Spain"])
    }

    @Test func listsARegionsPartsTogether() throws {
        let made = { (name: String, region: String?) in
            var map = try self.map(name)
            (map.info.name, map.info.region) = (name, region)
            return map
        }
        let maps = [try made("Milan", "Lombardy"), try made("Marche", nil), try made("Bergamo", "Lombardy"), try made("Liguria", nil)]
        let regions = try #require(MapCountry.all(here: [], others: maps).first).regions
        #expect(regions.map(\.name) == ["Liguria", "Lombardy", "Marche"] && regions.map(\.hasParts) == [false, true, false])
        #expect(regions[1].maps.map(\.info.name) == ["Bergamo", "Milan"] && regions[1].download == 2 * maps[0].download)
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

    /// What Python's tarfile and gzip make of a.txt, 600 bytes, and b/c.txt.
    @Test func unpacksAFolder() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let packed = folder.appendingPathComponent("a.gz"), out = folder.appendingPathComponent("out")
        let gz = try #require(Data(base64Encoded: "H4sIAAAAAAAC/+3VMQ7CMAwF0ByFE9AEovY8oTegQerxCQgxdGFKpYr3FltePPm7nOtaQ1+xGXN+12ZbU7p++898nC4pnGLYwWOp5d5Whv9UoIPAIdyGufsH+JH/rxewyf8p5Sj/9zA7AQAAAAAAAAA4vCfWTlhWACgAAA=="))
        try gz.write(to: packed)
        try unpackFolder(packed, to: out)
        #expect(try Data(contentsOf: out.appendingPathComponent("a.txt")) == Data(String(repeating: "a", count: 600).utf8))
        #expect(try Data(contentsOf: out.appendingPathComponent("b/c.txt")) == Data("c".utf8))
        try gz.dropLast(12).write(to: packed)
        #expect(throws: (any Error).self) { try unpackFolder(packed, to: folder.appendingPathComponent("again")) }
        let bad = try #require(Data(base64Encoded: "H4sIAAAAAAAC/+3NsQ2DMBQE0D9KJnBsxSLzeAVwJMbHpIroiYR4r7nTNZfSs6W+9jhRHqZavzkccyg/fd/f5ZXjkeMPPktv87iMe2oBAAAAAAAAAADAFW3K83YtACgAAA=="))
        try bad.write(to: packed)
        #expect(throws: (any Error).self) { try unpackFolder(packed, to: folder.appendingPathComponent("elsewhere")) }
    }

    private func file(_ bytes: Int, at url: String = "https://example.org/a.gz") throws -> Catalog.File {
        Catalog.File(path: "map.mbtiles", url: try #require(URL(string: url)), download: bytes, sha256: String(repeating: "a", count: 64))
    }

    @Test func partsCoverAFile() throws {
        #expect(try file(10).parts(of: 4) == [0 ..< 4, 4 ..< 8, 8 ..< 10])
        #expect(try file(8).parts(of: 4) == [0 ..< 4, 4 ..< 8])
        #expect(try file(3).parts(of: 4) == [0 ..< 3] && file(3).parts(of: .max) == [0 ..< 3])
        #expect(try file(10, at: "file:///a.gz").parts(of: 4) == [0 ..< 10])
        #expect(try file(0).parts(of: 4).isEmpty)
    }

    /// Whatever was there when the app was closed: nothing, a part, or a part and a piece of the next.
    @Test(arguments: [nil, 4, 6, 8, 9, 10])
    func joinsPartsAlsoAfterAnInterruption(_ done: Int?) throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let data = Data("0123456789".utf8), file = try file(data.count), parts = file.parts(of: 4)
        for part in parts where part.upperBound > done ?? 0 { try data[part].write(to: folder.appendingPathComponent(file.partName(part))) }
        // The piece of the part that was being added may be wrong
        if let done { try (data[..<(done / 4 * 4)] + Data(repeating: 0, count: done == 10 ? 0 : done % 4) + (done == 10 ? data[8...] : Data())).write(to: file.whole(in: folder)) }
        let whole = try file.join(parts, in: folder)
        #expect(try Data(contentsOf: whole) == data && fileSize(whole) == 10)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == [whole.lastPathComponent])
    }

    @Test func doesNotJoinWithAPartMissing() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = try file(10), parts = file.parts(of: 4)
        try Data("0123".utf8).write(to: folder.appendingPathComponent(file.partName(parts[0])))
        #expect(throws: (any Error).self) { try file.join(parts, in: folder) }
    }

    @Test func bordersHaveHoles() throws {
        var info = try map().info
        let line = { (points: [(Double, Double)]) in points.map { Coordinate(lat: $0.1, lon: $0.0) } }
        info.border = Border(polygons: [[line([(11, 44), (12, 44), (12, 45), (11, 44)]), line([(11.7, 44.3), (11.8, 44.3), (11.8, 44.4), (11.7, 44.3)])]])
        info.bbox = [11, 44, 12, 45]
        info = try JSONDecoder().decode(PackInfo.self, from: JSONEncoder().encode(info))
        #expect(info.contains(Coordinate(lat: 44.2, lon: 11.5)) && info.polygons[0].count == 2)
        #expect(!info.contains(Coordinate(lat: 44.33, lon: 11.77)) && !info.contains(Coordinate(lat: 44.8, lon: 11.2)))
        info.border = nil
        #expect(info.contains(Coordinate(lat: 44.8, lon: 11.2)) && info.polygons[0][0].count == 5)
    }
}
