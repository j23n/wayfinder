import CryptoKit
import Foundation
import Testing
import WayfinderKit
@testable import Wayfinder

/// Ways through two maps: a west and an east half of Bologna.
@MainActor @Suite(.serialized) struct AcrossMapsTests {
    private let folder = URL.temporaryDirectory.appending(path: "across-" + UUID().uuidString)
    private let from = Coordinate(lat: 44.4938, lon: 11.3229), to = Coordinate(lat: 44.4949, lon: 11.3626)

    private func whole() throws -> Pack { try Pack(folder: TestMaps.folder.appending(path: "bologna")) }

    /// The halves meet on the way from one place to the other, so the best way is the same as in the whole map.
    private func halves(_ mode: TravelMode) async throws -> (west: Pack, east: Pack, way: Trip) {
        let way = try #require(try await DirectionsEngine().trips(question(mode), in: [whole()]).first)
        let maps = try TestMaps.halves(at: way.path.point(at: way.path.length * 0.4), in: folder)
        return (try Pack(folder: maps.west), try Pack(folder: maps.east), way)
    }

    private func question(_ mode: TravelMode) -> DirectionsEngine.Question { DirectionsEngine.Question(from: from, to: to, name: "There", mode: mode) }

    @Test(arguments: [TravelMode.walk, .bike, .car])
    func goesOnInTheNextMap(_ mode: TravelMode) async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let (west, east, way) = try await halves(mode)
        #expect(!west.info.contains(to) && !east.info.contains(from))
        let answer = try await DirectionsEngine().answer(question(mode), in: [east, west]), trip = try #require(answer.trips.first)
        #expect(answer.missing.isEmpty && answer.trips.count == 1)
        #expect(abs(trip.meters - way.meters) < way.meters * 0.05 + 60 && abs(trip.seconds - way.seconds) < way.seconds * 0.1 + 60, "\(trip.meters) and \(way.meters) m")
        // Nothing is said at the border
        #expect(trip.stops.isEmpty && trip.steps.filter { $0.sign == .start }.count == 1 && trip.steps.filter { $0.sign == .arrive }.count == 1)
        #expect(trip.steps.last?.text.hasSuffix("There") == true && trip.steps.allSatisfy { !$0.text.isEmpty })
        #expect(zip(trip.path.points, trip.path.points.dropFirst()).allSatisfy { $0.distance(to: $1) < 1500 })
    }

    @Test func goesThroughAStopOnEachSide() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let (west, east, way) = try await halves(.walk)
        var q = question(.walk)
        q.stops = [DirectionsEngine.Stop(coordinate: way.path.point(at: way.path.length * 0.8), name: "Shop")]
        let trip = try #require(try await DirectionsEngine().trips(q, in: [west, east]).first)
        #expect(trip.stops.map(\.step.text) == ["Shop"] && trip.steps.filter { $0.sign == .arrive }.count == 1)
    }

    @Test func ridesInBothMaps() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let (west, east, _) = try await halves(.walk)
        var q = question(.transit)
        (q.from, q.to) = (Coordinate(lat: 44.4910, lon: 11.2950), Coordinate(lat: 44.4880, lon: 11.3900))
        // The timetable has a few weeks, and repeats them later
        q.leaving = try #require(Calendar.current.nextDate(after: Date(), matching: DateComponents(hour: 9, weekday: 4), matchingPolicy: .nextTime))
        let trips = try await DirectionsEngine().trips(q, in: [west, east]), one = try await DirectionsEngine().trips(q, in: [whole()])
        let first = try #require(trips.first?.arrive), best = try #require(one.first?.arrive)
        #expect(trips.count > 1 && abs(first.timeIntervalSince(best)) <= 300, "\(first) and \(best)")
        #expect(trips.allSatisfy { !$0.rides.isEmpty && ($0.leave ?? .distantPast) >= q.leaving.addingTimeInterval(-60) })
    }

    /// One map has both ends, and the other one no faster road.
    @Test(arguments: [TravelMode.walk, .bike, .car, .transit])
    func staysInAMapThatHasTheBestWay(_ mode: TravelMode) async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let (west, east, way) = try await halves(mode == .transit ? .car : mode)
        var q = question(mode)
        q.to = way.path.point(at: way.path.length * 0.35)
        q.leaving = Date()
        try #require(west.info.contains(q.to))
        let answer = try await DirectionsEngine().answer(q, in: [west, east], others: [try whole().info])
        #expect(answer.missing.isEmpty && !answer.trips.isEmpty)
        #expect(try await DirectionsEngine().trips(q, in: [west]) == answer.trips)
    }

    @Test func namesTheMapsThatAreMissing() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let (west, east, _) = try await halves(.car), engine = DirectionsEngine()
        for mode in TravelMode.allCases {
            let answer = try await engine.answer(question(mode), in: [west], others: [east.info])
            #expect(answer.missing == ["east"] && answer.trips.isEmpty)
            // The list of maps isn't there yet, or has no map for it
            await #expect(throws: DirectionsProblem.outside) { try await engine.answer(question(mode), in: [west]) }
        }
        // An older map doesn't say where its roads go on, and still is the one that's missing
        var old = east.info
        old.crossings = nil
        #expect(try await engine.answer(question(.car), in: [west], others: [old]).missing == ["east"])
    }

    /// Looking for a walk through a whole country takes long, and holds up the ways that someone would take.
    @Test(arguments: [TravelMode.walk, .bike]) func saysWhenItsTooFar(_ mode: TravelMode) async throws {
        var q = question(mode)
        q.to = Coordinate(lat: 52.525, lon: 13.369)
        await #expect(throws: DirectionsProblem.tooFar) { try await DirectionsEngine().answer(q, in: [whole()]) }
        q.mode = .car
        await #expect(throws: DirectionsProblem.outside) { try await DirectionsEngine().answer(q, in: [whole()]) }
    }

    /// Only a long way around joins the two maps. A third one, which isn't here, has a short one.
    @Test func goesWithoutAFasterMap() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let (_, _, way) = try await halves(.car), around = Coordinate(lat: 44.5800, lon: 11.3400), maps = folder.appending(path: "Maps")
        let out = way.path.point(at: way.path.length * 0.3), back = way.path.point(at: way.path.length * 0.6), halves = try TestMaps.halves(at: around, in: maps)
        func add(_ other: Coordinate, to half: URL) throws {
            let file = half.appending(path: "manifest.json")
            var info = try JSONDecoder().decode(PackInfo.self, from: Data(contentsOf: file))
            info.crossings?.points.append(Crossing(map: "short", road: 2, way: .both, coordinate: other))
            info.crossings?.minutes = Data(repeating: 255, count: 4)
            try JSONEncoder().encode(info).write(to: file)
        }
        try add(out, to: halves.west)
        try add(back, to: halves.east)
        var short = try whole().info
        (short.id, short.name, short.bbox) = ("short", "Short", [11.0, 44.0, 11.1, 44.1])
        short.crossings = Crossings(points: [Crossing(map: "west", road: 2, way: .both, coordinate: out), Crossing(map: "east", road: 2, way: .both, coordinate: back)], minutes: Data([0, 1, 1, 0]))
        let file = try Catalog.File(path: "manifest.json", url: #require(URL(string: "https://example.com")), download: 1, sha256: String(repeating: "0", count: 64)), list = folder.appending(path: "maps.json")
        try JSONEncoder().encode(Catalog(maps: [Catalog.Map(info: short, files: [file])])).write(to: list)

        let m = AppModel(support: folder, defaults: try #require(UserDefaults(suiteName: folder.lastPathComponent)), location: LocationService(isLive: false), maps: list)
        m.settings.mode = .car
        m.directions(from: .point(from, name: "Here"))
        m.set(.to, to: .place(.point(to, name: "There")))
        func wait() async throws { while m.ways[.car] == nil || m.ways[.car] == .looking { try await Task.sleep(for: .milliseconds(50)) } }
        try await wait()
        // Without the list of maps, there's only the long way
        #expect(m.trip.map { $0.path.nearest(to: around)?.off ?? .infinity < 200 } == true)
        await m.downloads.load()
        try await wait()
        guard case .needs(let needed, let trips)? = m.ways[.car] else { Issue.record("\(String(describing: m.ways[.car]))"); return }
        #expect(needed.map(\.id) == ["short"] && trips.count == 1 && m.trip == nil)
        m.goWithoutMoreMaps()
        #expect(m.trip == trips.first && m.trip != nil)
    }

    /// The map in the middle is missing. The country's main roads are smaller, and do as well for a drive.
    @Test func takesACountrysMainRoads() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let way = try #require(try await DirectionsEngine().trips(question(.car), in: [whole()]).first), b = try whole().info.bbox
        let out = way.path.point(at: way.path.length * 0.35), back = way.path.point(at: way.path.length * 0.65), maps = folder.appending(path: "Maps"), web = folder.appending(path: "Web")
        try #require(out.lon < back.lon)
        func main(_ map: String, _ c: Coordinate) -> Crossing { Crossing(map: map, road: 2, way: .both, coordinate: c) }
        _ = try TestMaps.part("west", [b[0], b[1], out.lon, b[3]], [main("middle", out)], in: maps)
        _ = try TestMaps.part("east", [back.lon, b[1], b[2], b[3]], [main("middle", back)], in: maps)
        let there = folder.appending(path: "There")
        let middle = try TestMaps.part("middle", [out.lon, b[1], back.lon, b[3]], [main("west", out), main("east", back)], minutes: Data([0, 3, 3, 0]), in: there)
        let part = try Pack(folder: middle).info, roads = try TestMaps.network("main-roads", of: [part], in: there), list = folder.appending(path: "maps.json")
        var network = try TestMaps.entry(Network(folder: roads).info, in: roads, web: web)
        // The list doesn't repeat the regions, which are only in the network's own manifest
        let index = try #require(network.files.firstIndex { $0.path == "manifest.json" }), manifest = try Data(contentsOf: roads.appending(path: "manifest.json"))
        let hash = SHA256.hash(data: manifest).map { String(format: "%02x", $0) }.joined(), url = web.appending(path: hash)
        try manifest.write(to: url)
        network.files[index] = Catalog.File(path: "manifest.json", url: url, download: manifest.count, sha256: hash)
        network.info.regions = nil
        let map = try TestMaps.entry(part, in: middle, web: web)
        try JSONEncoder().encode(Catalog(maps: [map], networks: [network])).write(to: list)

        let m = AppModel(support: folder, defaults: try #require(UserDefaults(suiteName: folder.lastPathComponent)), location: LocationService(isLive: false), maps: list)
        #expect(m.library.packs.count == 2 && m.library.networks.isEmpty)
        func wait(_ done: () -> Bool) async throws {
            let end = Date().addingTimeInterval(30)
            while !done() { try #require(Date() < end, "took too long"); try await Task.sleep(for: .milliseconds(50)) }
        }
        await m.downloads.load()
        m.settings.mode = .car
        m.directions(from: .point(from, name: "Here"))
        m.set(.to, to: .place(.point(to, name: "There")))
        try await wait { TravelMode.allCases.allSatisfy { m.ways[$0] != nil && m.ways[$0] != .looking } }
        // A walk needs all the streets in between
        #expect(m.ways[.car] == .needs([network], without: []))
        #expect(m.ways[.walk] == .needs([map], without: []))
        m.downloads.start(network)
        try await wait { m.trip != nil && m.ways[.walk] != .looking }
        let trip = try #require(m.trip)
        #expect(abs(trip.meters - way.meters) < way.meters * 0.05 + 60 && trip.stops.isEmpty)
        // It isn't a map: nothing on screen changes, and the map in the middle can still be downloaded
        #expect(m.library.networks.map(\.id) == ["main-roads"] && m.library.packs.count == 2 && m.downloads.others == [map] && m.downloads.otherNetworks.isEmpty && m.downloads.updates.isEmpty)
        #expect(m.downloads.countries.flatMap(\.here).count == 2 && m.ways[.walk] == .needs([map], without: []))

        // It's there the next time too, until it's deleted
        let next = AppModel(support: folder, defaults: try #require(UserDefaults(suiteName: folder.lastPathComponent)), location: LocationService(isLive: false), maps: list)
        #expect(next.library.networks.count == 1)
        try next.downloads.delete("main-roads")
        #expect(next.library.networks.isEmpty && next.library.packs.count == 2)
    }

    /// A country in between has no maps, only main roads and trains.
    @Test func leadsThroughACountryWithoutMaps() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let way = try #require(try await DirectionsEngine().trips(question(.car), in: [whole()]).first), b = try whole().info.bbox
        let out = way.path.point(at: way.path.length * 0.35), back = way.path.point(at: way.path.length * 0.65), maps = folder.appending(path: "Maps"), web = folder.appending(path: "Web")
        func main(_ map: String, _ c: Coordinate) -> Crossing { Crossing(map: map, road: 2, way: .both, coordinate: c) }
        _ = try TestMaps.part("west", [b[0], b[1], out.lon, b[3]], [main("middle", out)], in: maps)
        _ = try TestMaps.part("east", [back.lon, b[1], b[2], b[3]], [main("middle", back)], in: maps)
        let there = folder.appending(path: "There")
        var middle = try Pack(folder: TestMaps.part("middle", [out.lon, b[1], back.lon, b[3]], [main("west", out), main("east", back)], minutes: Data([0, 3, 3, 0]), in: there)).info
        middle.country = "Austria"
        let roads = try TestMaps.network("network-austria", of: [middle], in: there), list = folder.appending(path: "maps.json")
        let network = try TestMaps.entry(Network(folder: roads).info, in: roads, web: web)
        try JSONEncoder().encode(Catalog(maps: [], networks: [network])).write(to: list)

        let m = AppModel(support: folder, defaults: try #require(UserDefaults(suiteName: folder.lastPathComponent)), location: LocationService(isLive: false), maps: list)
        func wait(_ done: () -> Bool) async throws {
            let end = Date().addingTimeInterval(30)
            while !done() { try #require(Date() < end, "took too long"); try await Task.sleep(for: .milliseconds(50)) }
        }
        await m.downloads.load()
        #expect(m.downloads.countries.map(\.name) == ["Austria", "Italy"] && m.downloads.trains(between: [from, to]).map(\.id) == ["network-austria"])
        m.settings.mode = .car
        m.directions(from: .point(from, name: "Here"))
        m.set(.to, to: .place(.point(to, name: "There")))
        try await wait { TravelMode.allCases.allSatisfy { m.ways[$0] != nil && m.ways[$0] != .looking } }
        #expect(m.ways[.car] == .needs([network], without: []))
        // Without its map, nobody can go to a place in it
        let inside = DirectionsEngine.Question(from: from, to: middle.box.center, name: "Inside", mode: .car)
        await #expect(throws: DirectionsProblem.outside) { try await DirectionsEngine().answer(inside, in: m.library.packs, beyond: [middle]) }
        m.downloads.start(network)
        try await wait { m.trip != nil }
        #expect(abs(try #require(m.trip).meters - way.meters) < way.meters * 0.05 + 60 && m.downloads.updates.isEmpty)
    }

    /// Each map has its own copy of the engine, and both are open at once.
    @Test func twoMapsAnswerInTurn() async throws {
        let bologna = try whole(), gordes = try Pack(folder: TestMaps.folder.appending(path: "gordes")), both = DirectionsEngine()
        let here = question(.walk), c = gordes.info.start.coordinate
        let there = DirectionsEngine.Question(from: c, to: c.moved(1500, bearing: 120), name: "There", mode: .walk)
        let alone = (try await DirectionsEngine().trips(here, in: [bologna]), try await DirectionsEngine().trips(there, in: [gordes]))
        for _ in 0 ..< 5 {
            #expect(try await both.trips(here, in: [bologna, gordes]) == alone.0)
            #expect(try await both.trips(there, in: [bologna, gordes]) == alone.1)
        }
    }

    /// Asks how long it takes from many places on a border to one, as a long drive does. An iPhone gives an app only a few GB of
    /// addresses, and Valhalla's own settings take more than that.
    @Test func takesLittleRoom() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let way = try #require(try await DirectionsEngine().trips(question(.car), in: [whole()]).first), b = try whole().info.bbox
        let border = way.path.point(at: way.path.length * 0.4)
        // Motorways, so that it asks about all of them
        let all = (0 ..< 30).map { Coordinate(lat: border.lat + Double($0 - 15) * 0.0015, lon: border.lon) } + [border]
        func crossings(_ map: String) -> [Crossing] { all.map { Crossing(map: map, road: 2, way: .both, coordinate: $0) } }
        let none = Data(repeating: 255, count: all.count * all.count)
        let west = try Pack(folder: TestMaps.part("west", [b[0], b[1], border.lon, b[3]], crossings("east"), minutes: none, in: folder))
        let east = try Pack(folder: TestMaps.part("east", [border.lon, b[1], b[2], b[3]], crossings("west"), minutes: none, in: folder))
        let engine = DirectionsEngine(), before = try addresses()
        let trip = try #require(try await engine.answer(question(.car), in: [west, east]).trips.first)
        #expect(abs(trip.meters - way.meters) < way.meters * 0.2 + 60)
        let taken = try addresses() - before
        #expect(taken < 1 << 30, "\(taken >> 20) MB")
    }

    /// Valhalla ends the app when a file has no room.
    @Test func knowsWhenAFileHasNoRoom() throws {
        let file = try whole().directionsFile
        #expect(DirectionsEngine.hasRoom(for: file))
        #expect(!DirectionsEngine.hasRoom(for: file, search: 1 << 50))
    }

    /// How many bytes of addresses the app has taken.
    private func addresses() throws -> Int {
        var info = mach_task_basic_info(), count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { info in
            info.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count) }
        }
        try #require(result == KERN_SUCCESS)
        return Int(info.virtual_size)
    }
}
