import CryptoKit
import Foundation
import Testing
import WayfinderKit
@testable import Wayfinder

/// Downloads from a folder on this device, which has a list like the one on GitHub.
@MainActor @Suite struct DownloadTests {
    private let folder = URL.temporaryDirectory.appending(path: "downloads-" + UUID().uuidString)
    private var list: URL { folder.appending(path: "maps.json") }

    private func model(hasMaps: Bool = true) throws -> AppModel {
        let support = folder.appending(path: "Support")
        if hasMaps { try TestMaps.put(in: support) }
        return AppModel(support: support, defaults: try #require(UserDefaults(suiteName: folder.lastPathComponent)), maps: list)
    }

    /// Offers Bologna's map under another name or date. The files aren't packed, which unpacking lets through.
    private func offer(_ id: String, date: String, box: [Double]? = nil, damaged: String? = nil) throws {
        let source = TestMaps.folder.appending(path: "bologna"), web = folder.appending(path: "Web")
        try FileManager.default.createDirectory(at: web, withIntermediateDirectories: true)
        var info = try Pack(folder: source).info
        (info.id, info.name, info.date) = (id, id.capitalized, date)
        if let box { info.bbox = box }
        var files: [Catalog.File] = []
        for path in try FileManager.default.contentsOfDirectory(atPath: source.path) {
            let isFolder = path == "timetable"
            var data = path == "manifest.json" ? try JSONEncoder().encode(info) : isFolder ? try tar(source.appending(path: path)) : try Data(contentsOf: source.appending(path: path))
            let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined(), url = web.appending(path: hash)
            if path == damaged { data = data.dropLast(1) }
            try data.write(to: url)
            files.append(Catalog.File(path: path, url: url, download: data.count, sha256: hash, isFolder: isFolder ? true : nil))
        }
        try JSONEncoder().encode(Catalog(maps: [Catalog.Map(info: info, files: files)])).write(to: list)
    }

    /// A tar file with everything in a folder, as pipeline/publish.py makes it.
    private func tar(_ folder: URL) throws -> Data {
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

    private func wait(for m: AppModel, _ id: String) async throws {
        let end = Date().addingTimeInterval(30)
        while true {
            switch m.downloads.states[id] {
            case nil, .failed: return
            default: break
            }
            try #require(Date() < end, "took too long")
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    @Test func downloadsUpdatesAndDeletesAMap() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try offer("elsewhere", date: "2026-12-21")
        var m = try model()
        await m.downloads.load()
        let first = try #require(m.downloads.others.first)
        m.downloads.start(first)
        try await wait(for: m, "elsewhere")
        #expect(m.downloads.states.isEmpty && m.downloads.others.isEmpty)
        let old = try #require(m.library.pack("elsewhere"))
        #expect(old.timetable != nil && m.downloads.update(of: old) == nil)

        // It is still there the next time, and an update only takes what's new
        m = try model()
        try offer("elsewhere", date: "2027-01-21")
        await m.downloads.load()
        let kept = try #require(m.library.pack("elsewhere"))
        m.look(at: kept)
        let update = try #require(m.downloads.update(of: kept))
        #expect(m.downloads.size(of: update) < 2000)
        m.downloads.start(update)
        try await wait(for: m, "elsewhere")
        #expect(m.library.pack("elsewhere")?.info.date == "2027-01-21" && m.area?.info.date == "2027-01-21")
        #expect(!FileManager.default.fileExists(atPath: old.folder.path))

        try m.library.delete(try #require(m.library.pack("elsewhere")))
        #expect(m.library.packs.count == 2 && m.area != nil && m.downloads.others.count == 1)
    }

    @Test func theFirstMapShows() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try offer("elsewhere", date: "2026-12-21")
        let m = try model(hasMaps: false)
        await m.downloads.load()
        #expect(m.downloads.onTheWay.isEmpty)
        m.downloads.start(try #require(m.downloads.others.first))
        #expect(m.downloads.onTheWay.map(\.id) == ["elsewhere"] && m.size == .middle)
        try await wait(for: m, "elsewhere")
        #expect(m.area?.id == "elsewhere" && m.size == .bar && m.downloads.onTheWay.isEmpty)
    }

    @Test func offersTheMapOfATownWithoutOne() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try offer("florence", date: "2026-12-21", box: [11.1, 43.7, 11.4, 43.9])
        let m = try model(), town = Place.point(Coordinate(lat: 43.7698, lon: 11.2556), name: "Firenze"), far = Coordinate(lat: 48.86, lon: 2.35)
        m.look(at: try #require(m.library.pack("bologna")))
        m.open(town)
        #expect(m.downloads.map(at: town.coordinate) == nil && m.area?.id == "bologna")
        await m.downloads.load()
        #expect(m.downloads.map(at: far) == nil)
        m.downloads.start(try #require(m.downloads.map(at: town.coordinate)))
        try await wait(for: m, "florence")
        // The place is still open, and now has directions
        #expect(m.screen == .place(town) && m.hasMap(at: town.coordinate) && m.area?.id == "florence")
        #expect(m.downloads.map(at: town.coordinate) == nil)
    }

    /// Directions to places without a map look again once it's there.
    @Test func offersTheMapThatATripNeeds() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try offer("florence", date: "2026-12-21", box: [11.1, 43.7, 11.4, 43.9])
        let m = try model(), town = Place.point(Coordinate(lat: 43.7698, lon: 11.2556), name: "Firenze"), hill = Place.point(Coordinate(lat: 43.8060, lon: 11.2920), name: "Fiesole")
        m.look(at: try #require(m.library.pack("bologna")))
        m.directions(from: town)
        m.set(.to, to: .place(hill))
        while m.ways[.walk] != .failed(.outside) { try await Task.sleep(for: .milliseconds(50)) }
        #expect(m.unmapped.map(\.name) == ["Firenze", "Fiesole"] && m.downloads.maps == nil)
        // Both are on the same map, so it's offered once, for each way to go
        await m.lookForMaps()
        while m.ways[.walk] == .looking || m.ways[.transit] == .looking { try await Task.sleep(for: .milliseconds(50)) }
        let map = try #require(m.downloads.map(at: town.coordinate))
        #expect(m.ways[.walk] == .needs([map], without: []) && m.ways[.transit] == .needs([map], without: []))
        m.goWithoutMoreMaps()
        #expect(m.ways[.walk] == .needs([map], without: []))
        m.downloads.start(map)
        try await wait(for: m, "florence")
        #expect(m.unmapped.isEmpty && m.screen == .directions && m.ways[.walk] != .needs([map], without: []))
    }

    @Test func aDamagedMapChangesNothing() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try offer("bologna", date: "2027-01-21", damaged: "places.sqlite")
        let m = try model()
        await m.downloads.load()
        let old = try #require(m.library.pack("bologna"))
        m.downloads.start(try #require(m.downloads.update(of: old)))
        try await wait(for: m, "bologna")
        #expect(m.downloads.states["bologna"] == .failed(.damaged) && m.library.pack("bologna")?.info.date == old.info.date)

        // The next try only needs the damaged file
        try offer("bologna", date: "2027-01-21")
        m.downloads.start(try #require(m.downloads.maps?.first))
        try await wait(for: m, "bologna")
        #expect(m.downloads.states.isEmpty && m.library.pack("bologna")?.info.date == "2027-01-21")
    }

    @Test func deletingAMapStopsItsUpdate() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try offer("bologna", date: "2027-01-21")
        let m = try model()
        await m.downloads.load()
        #expect(m.downloads.countries.map(\.name) == ["France", "Italy"] && m.downloads.updates.map(\.id) == ["bologna"])
        m.downloads.start(try #require(m.downloads.updates.first))
        try m.downloads.delete(try #require(m.library.pack("bologna")))
        try await Task.sleep(for: .seconds(1))
        #expect(m.downloads.states.isEmpty && m.library.pack("bologna") == nil && m.downloads.updates.isEmpty)
        // It can be downloaded again, under the same country
        let italy = try #require(m.downloads.countries.last)
        #expect(italy.here.isEmpty && italy.others.map(\.id) == ["bologna"])
    }

    @Test func aStoppedDownloadLeavesNothing() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try offer("elsewhere", date: "2026-12-21")
        let m = try model()
        await m.downloads.load()
        m.downloads.start(try #require(m.downloads.others.first))
        m.downloads.stop("elsewhere")
        try await Task.sleep(for: .seconds(1))
        #expect(m.downloads.states.isEmpty && m.library.pack("elsewhere") == nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.appending(path: "Support/Downloads").path).isEmpty)
    }

    @Test func aDownloadGoesOnAfterARestartWithoutTheList() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try offer("elsewhere", date: "2026-12-21")
        let map = try #require(try Catalog(json: Data(contentsOf: list)).maps.first), place = folder.appending(path: "Support/Downloads/elsewhere")
        try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
        try JSONEncoder().encode(map).write(to: place.appending(path: "map.json"))
        let m = try model()
        #expect(m.downloads.maps == nil && m.downloads.others == [map])
        try await wait(for: m, "elsewhere")
        #expect(m.downloads.states.isEmpty && m.downloads.others.isEmpty && m.library.pack("elsewhere") != nil)
    }

    @Test func saysWhenThereIsNoList() async throws {
        let m = try model()
        await m.downloads.load()
        #expect(m.downloads.couldNotLoad && m.downloads.maps == nil && m.library.packs.count == 2)
    }
}
