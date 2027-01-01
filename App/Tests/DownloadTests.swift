import CoreLocation
import CryptoKit
import Foundation
import Testing
import WayfinderKit
@testable import Wayfinder

/// Downloads from a folder on this device, which has a list like the one on GitHub.
@MainActor @Suite struct DownloadTests {
    private let folder = URL.temporaryDirectory.appending(path: "downloads-" + UUID().uuidString)
    private var list: URL { folder.appending(path: "maps.json") }

    private func model(hasMaps: Bool = true, location: LocationService = LocationService()) throws -> AppModel {
        let support = folder.appending(path: "Support")
        if hasMaps { try TestMaps.put(in: support) }
        return AppModel(support: support, defaults: try #require(UserDefaults(suiteName: folder.lastPathComponent)), location: location, maps: list)
    }

    /// Offers Bologna's map under another name or date. The files aren't packed, which unpacking lets through.
    private func offer(_ id: String, date: String, box: [Double]? = nil, damaged: String? = nil) throws {
        let source = TestMaps.folder.appending(path: "bologna")
        var info = try Pack(folder: source).info
        (info.id, info.name, info.date) = (id, id.capitalized, date)
        if let box { info.bbox = box }
        let map = try TestMaps.entry(info, in: source, web: folder.appending(path: "Web"), damaged: damaged)
        try JSONEncoder().encode(Catalog(maps: [map])).write(to: list)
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
        #expect(old.timetable != nil && m.downloads.update(of: old.info) == nil)

        // It is still there the next time, and an update only takes what's new
        m = try model()
        try offer("elsewhere", date: "2027-01-21")
        await m.downloads.load()
        let kept = try #require(m.library.pack("elsewhere"))
        m.look(at: kept)
        let update = try #require(m.downloads.update(of: kept.info))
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

    @Test func offersTheMapOfTheAreaOnScreen() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try offer("florence", date: "2026-12-21", box: [11.1, 43.7, 11.4, 43.9])
        let m = try model(), area = Coordinate(lat: 43.7698, lon: 11.2556), bologna = try #require(m.library.pack("bologna"))
        m.look(at: bologna)
        m.mapStopped(at: bologna.info.start.coordinate, zoom: 14)
        #expect(m.areaWithoutMap == nil)
        // From far away, there is still a lot to see
        m.mapStopped(at: area, zoom: 6)
        #expect(m.areaWithoutMap == nil)
        #expect(!m.downloads.isLoading && m.downloads.maps == nil)
        // Close enough, the offer comes by itself
        m.mapStopped(at: area, zoom: 9)
        #expect(m.areaWithoutMap == area)
        while m.downloads.maps == nil { try await Task.sleep(for: .milliseconds(20)) }
        m.downloads.start(try #require(m.downloads.map(at: area)))
        try await wait(for: m, "florence")
        // The map stays there, and search is about what's on screen
        #expect(m.areaWithoutMap == nil && m.area?.id == "florence" && m.origin == area)
    }

    /// The app asks for the list at most once a day by itself. The page with the maps always gets the newest.
    @Test func keepsTheListForADay() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try offer("florence", date: "2026-12-21", box: [11.1, 43.7, 11.4, 43.9])
        await (try model()).downloads.loadIfNeeded()
        try offer("prato", date: "2026-12-21", box: [11.1, 43.7, 11.4, 43.9])
        var m = try model()
        await m.downloads.loadIfNeeded()
        #expect(m.downloads.maps?.map(\.id) == ["florence"])
        await m.downloads.load()
        #expect(m.downloads.maps?.map(\.id) == ["prato"])
        try offer("pistoia", date: "2026-12-21", box: [11.1, 43.7, 11.4, 43.9])
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-90000)], ofItemAtPath: folder.appending(path: "Support/Downloads/maps.json").path)
        m = try model()
        await m.downloads.loadIfNeeded()
        #expect(m.downloads.maps?.map(\.id) == ["pistoia"])
    }

    @Test func offersTheFirstMapForThePerson() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try offer("florence", date: "2026-12-21", box: [11.1, 43.7, 11.4, 43.9])
        let location = LocationService(isLive: false), m = try model(hasMaps: false, location: location), before = m.camera.id
        m.goToMyLocation()
        #expect(m.camera.id == before)
        location.received(CLLocation(latitude: 43.7698, longitude: 11.2556))
        let c = try #require(location.coordinate)
        #expect(m.camera.kind == .go(c, zoom: 8))
        m.mapStopped(at: c, zoom: 7.9999)
        while m.downloads.maps == nil { try await Task.sleep(for: .milliseconds(20)) }
        #expect(m.areaWithoutMap == c && m.downloads.map(at: c)?.id == "florence")
    }

    /// A map can be of several provinces, and then the town is far from where it starts.
    @Test func searchesInTheTownThatWasOpen() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let m = try model(), pack = try #require(m.library.pack("bologna")), c = pack.info.start.coordinate.moved(6000, bearing: 250)
        m.look(at: try #require(m.library.pack("gordes")))
        m.open(Place(id: "node/1", name: "Casalecchio di Reno", kind: "place:town", coordinate: c))
        m.back()
        #expect(m.area?.id == "bologna" && m.origin == c)
        // A shop isn't where the next search is about
        m.open(Place(id: "node/2", name: "Zarri", kind: "pharmacy", coordinate: pack.info.start.coordinate))
        #expect(m.origin == c)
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
        await m.downloads.load()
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
        m.downloads.start(try #require(m.downloads.update(of: old.info)))
        try await wait(for: m, "bologna")
        #expect(m.downloads.states["bologna"] == .failed(.damaged) && m.library.pack("bologna")?.info.date == old.info.date)

        // The next try only needs the damaged file
        try offer("bologna", date: "2027-01-21")
        await m.downloads.load()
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
        try m.downloads.delete("bologna")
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
        // Only the list of maps stays
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.appending(path: "Support/Downloads").path) == ["maps.json"])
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

    // MARK: In parts

    /// Downloads from `Host`, which has the files of `offer`, in parts of 1 MB.
    private func downloads(linkAge: TimeInterval = 60) throws -> (Downloads, Library) {
        let support = folder.appending(path: "Parts"), library = Library(added: support.appending(path: "Maps"))
        let settings = Settings(try #require(UserDefaults(suiteName: folder.lastPathComponent)))
        return (Downloads(library: library, settings: settings, folder: support.appending(path: "Downloads"), list: list, partSize: 1_000_000, linkAge: linkAge, protocols: [Host.self]), library)
    }

    private func offerInParts(_ id: String = "elsewhere", date: String = "2026-12-21") throws -> Catalog.Map {
        try offer(id, date: date)
        var map = try #require(try Catalog(json: Data(contentsOf: list)).maps.first)
        for i in map.files.indices {
            var address = try #require(URLComponents(string: "https://maps.test"))
            address.path = map.files[i].url.path
            map.files[i].url = try #require(address.url)
        }
        return map
    }

    private func wait(_ what: String, until isSo: () -> Bool) async throws {
        let end = Date().addingTimeInterval(30)
        while !isSo() {
            try #require(Date() < end, "took too long: \(what)")
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    private func isStill(_ d: Downloads) -> Bool {
        switch d.states["elsewhere"] {
        case nil, .failed: true
        default: false
        }
    }

    @Test func aDownloadThatBrokeOffOnlyTakesTheMissingParts() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let map = try offerInParts(), parts = map.files.reduce(0) { $0 + $1.parts(of: 1_000_000).count }
        #expect(parts > 20)
        let host = Host.Plan(folder)
        // The connection breaks after 10 parts
        host.answer = { $0 <= 10 ? .part : .broken }
        let (first, _) = try downloads()
        first.start(map)
        try await wait("the break") { first.states["elsewhere"] == .failed(.connection) }
        // Parts that arrived after it asked for the broken ones again
        try await Task.sleep(for: .milliseconds(300))
        #expect(host.sent == 10 && first.states["elsewhere"] == .failed(.connection))

        // The app starts again and goes on by itself
        host.answer = { _ in .part }
        let (again, library) = try downloads()
        try await wait("the rest") { isStill(again) }
        #expect(again.states.isEmpty && library.pack("elsewhere") != nil && host.sent == parts)
    }

    @Test func aPartWhoseLinkRanOutIsAskedForAgain() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let map = try offerInParts(), host = Host.Plan(folder)
        host.answer = { $0 % 3 == 0 ? .refused : .part }
        let (d, library) = try downloads(linkAge: 0)
        d.start(map)
        try await wait("the map") { isStill(d) }
        #expect(d.states.isEmpty && library.pack("elsewhere") != nil)
    }

    @Test func aMapThatTheHostDoesNotHaveIsMissing() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let map = try offerInParts(), host = Host.Plan(folder)
        host.answer = { _ in .refused }
        let (d, _) = try downloads()
        d.start(map)
        try await wait("the answer") { isStill(d) }
        #expect(d.states["elsewhere"] == .failed(.missing))
    }

    @Test func aNewerListKeepsWhatItStillNames() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let old = try offerInParts(), host = Host.Plan(folder), parts = old.files.reduce(0) { $0 + $1.parts(of: 1_000_000).count }
        let manifest = try #require(old.files.first { $0.path == "manifest.json" })
        host.answer = { _ in .part }
        host.missing = [manifest.sha256]
        let (d, library) = try downloads()
        d.start(old)
        try await wait("all but the manifest") { host.sent == parts - 1 && d.states["elsewhere"] == .failed(.missing) }
        try await Task.sleep(for: .milliseconds(300))
        d.start(try offerInParts(date: "2027-01-21"))
        try await wait("the newer map") { isStill(d) }
        #expect(d.states.isEmpty && library.pack("elsewhere")?.info.date == "2027-01-21" && host.sent == parts)
    }

    @Test func downloadsSeveralMapsInLine() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let maps = try ["one", "three", "two"].map { try offerInParts($0) }, host = Host.Plan(folder)
        host.answer = { _ in .silent }
        let (stuck, _) = try downloads()
        for map in maps { stuck.start(map) }
        try await wait("the first parts") { host.count == 4 }
        #expect(!stuck.isInLine("one") && stuck.isInLine("two") && stuck.isInLine("three"))
        // The next map takes the room of one that is stopped
        stuck.stop("one")
        try await wait("the next map") { host.count == 8 }
        #expect(!stuck.isInLine("three") && stuck.isInLine("two") && stuck.states["one"] == nil)

        host.answer = { _ in .part }
        let (again, library) = try downloads()
        again.start(maps[0])
        try await wait("all maps") { again.states.isEmpty }
        #expect(Set(library.packs.map(\.id)) == ["one", "two", "three"])
    }

    @Test func asksForEverythingWhenThePersonLeaves() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let map = try offerInParts(), host = Host.Plan(folder)
        host.answer = { _ in .silent }
        let (d, _) = try downloads()
        // An app that is starting isn't active yet
        d.setActive(false)
        d.start(map)
        d.setActive(true)
        try await wait("the first parts") { host.count == 4 }
        try await Task.sleep(for: .milliseconds(300))
        #expect(host.count == 4)
        d.setActive(false)
        try await wait("more parts") { host.count > 4 }
        d.stop("elsewhere")
    }

    @Test func saysWhenThereIsNoList() async throws {
        let m = try model()
        await m.downloads.load()
        #expect(m.downloads.couldNotLoad && m.downloads.maps == nil && m.library.packs.count == 2)
    }
}

/// A host at maps.test that gives out parts of files on this device, as its plan for the test's folder says.
private final class Host: URLProtocol {
    enum Answer { case part, refused, broken, silent }

    final class Plan: @unchecked Sendable {
        private let lock = NSLock()
        private var asked = 0, given = 0, gone: Set<String> = [], plan: @Sendable (Int) -> Answer = { _ in .part }

        init(_ folder: URL) { Host.lock.withLock { Host.plans[folder.lastPathComponent] = self } }

        /// What the first, second and so on request gets.
        var answer: @Sendable (Int) -> Answer {
            get { lock.withLock { plan } }
            set { lock.withLock { plan = newValue } }
        }
        var missing: Set<String> {
            get { lock.withLock { gone } }
            set { lock.withLock { gone = newValue } }
        }
        var count: Int { lock.withLock { asked } }
        /// How many parts it gave out.
        var sent: Int { lock.withLock { given } }

        func next(_ file: String) -> Answer {
            lock.withLock {
                asked += 1
                let answer = gone.contains(file) ? .refused : plan(asked)
                if case .part = answer { given += 1 }
                return answer
            }
        }
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var plans: [String: Plan] = [:]

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host() == "maps.test" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url, let plan = Self.lock.withLock({ Self.plans.first { url.path.contains($0.key) }?.value }) else { return fail(.badURL) }
        switch plan.next(url.lastPathComponent) {
        case .broken: fail(.networkConnectionLost)
        case .silent: break
        case .refused: answer(403, Data(), url)
        case .part:
            guard let data = try? Data(contentsOf: URL(filePath: url.path)) else { return answer(404, Data(), url) }
            guard let range = request.value(forHTTPHeaderField: "Range") else { return answer(200, data, url) }
            let ends = range.dropFirst("bytes=".count).split(separator: "-").compactMap { Int($0) }
            guard ends.count == 2, ends[1] < data.count else { return answer(416, Data(), url) }
            answer(206, data.subdata(in: ends[0] ..< ends[1] + 1), url)
        }
    }

    private func fail(_ code: URLError.Code) { client?.urlProtocol(self, didFailWithError: URLError(code)) }

    private func answer(_ status: Int, _ data: Data, _ url: URL) {
        guard let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Content-Length": "\(data.count)"]) else { return fail(.unknown) }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
}
