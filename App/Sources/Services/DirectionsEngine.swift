import Foundation
import os
import Valhalla
import ValhallaConfigModels
import WayfinderKit

/// Finds ways from one place to another on this device: Valhalla for walking, bikes and cars, and nigiri
/// for public transport.
actor DirectionsEngine {
    /// By the map's ID, or "quick-" and its ID. A new copy of a map has another folder, and gets a new engine.
    private var engines: [String: (folder: URL, engine: Valhalla)] = [:]
    /// The names of the engines, the one that wasn't used for longest in front.
    private var used: [String] = []
    private static let log = Logger(subsystem: "com.j23n.wayfinder", category: "directions")

    struct Stop: Hashable, Sendable {
        var coordinate: Coordinate
        var name: String
    }

    struct Question: Hashable, Sendable {
        var from: Coordinate
        var to: Coordinate
        var name: String
        var stops: [Stop] = []
        /// The number of the first of the stops.
        var firstStop = 1
        var mode: TravelMode
        /// Whether it's a walk between rides, which takes no ferry.
        var staysOnLand = false
        var options = RouteOptions()
        var miles = false
        /// The direction of travel, when the person is on their way already.
        var heading: Double?
        var leaving = Date()

        var places: [Coordinate] { [from] + stops.map(\.coordinate) + [to] }
    }

    /// What answers a question.
    struct Answer: Sendable {
        /// One way for walking, bikes and cars; the next few departures for public transport, also when they are days away.
        var trips: [Trip]
        /// The IDs of the maps that the best way needs and that aren't on the device, in order. Then the trips do without them, and
        /// there are none when that doesn't work.
        var missing: [String] = []
    }

    /// Says that a walk or a bike ride is too far, without waiting for the questions before it.
    static func check(_ q: Question) throws {
        // Valhalla's own limits. Without them, looking for a way through many maps takes half a minute
        let limit = switch q.mode { case .walk: 250_000.0; case .bike: 500_000.0; case .car, .transit: Double.infinity }
        guard zip(q.places, q.places.dropFirst()).allSatisfy({ $0.distance(to: $1) < limit }) else { throw DirectionsProblem.tooFar }
    }

    /// Opens what a map needs for directions, so that the first way doesn't wait for it.
    func prepare(_ pack: Pack) {
        _ = try? engine(for: pack)
        _ = pack.timetable
    }

    /// Closes the engines that a long trip opened, which take a lot of memory. The one of the map around here opens anew, because
    /// Valhalla keeps the room of its largest search in it, whatever `takeLittle` says.
    func rest(keeping pack: Pack?) {
        (engines, used) = ([:], [])
        if let pack { _ = try? engine(for: pack) }
    }

    /// The trips with the maps on the device.
    func trips(_ q: Question, in packs: [Pack]) throws -> [Trip] { try answer(q, in: packs).trips }

    /// The map that has all the places finds the trips. Without one, they go through several maps.
    /// - Parameters:
    ///   - networks: countries' main roads and trains, for the regions in between.
    ///   - others: the maps that could be downloaded.
    ///   - beyond: regions without a map, whose main roads are in a network that could be downloaded.
    func answer(_ q: Question, in packs: [Pack], networks: [Network] = [], others: [PackInfo] = [], beyond: [PackInfo] = []) throws -> Answer {
        // The person may have closed the directions while this waited for the questions before it
        try Task.checkCancellation()
        try Self.check(q)
        let places = q.places
        if let pack = packs.first(where: { places.allSatisfy($0.info.contains) }) {
            // It needs no other map, but the fastest road may lead through one that is there
            return Answer(trips: try trips(q, through: q.mode == .transit ? Maps(packs: [pack]) : Maps(packs: packs, networks: networks)))
        }
        // Each of the places needs a map of its own, whatever there is in between
        let ends = try Maps(packs: packs, others: others).missing(at: places)
        var maps = Maps(packs: packs, networks: networks, others: others + beyond)
        let missing = q.mode == .transit ? ends : try missing(q, through: &maps)
        guard !missing.isEmpty else { return Answer(trips: try trips(q, through: maps)) }
        // Public transport needs the maps of all the places
        return Answer(trips: q.mode == .transit ? [] : (try? trips(q, through: Maps(packs: packs, networks: networks))) ?? [], missing: missing)
    }

    /// The maps that a question may use.
    private struct Maps {
        var packs: [Pack]
        var networks: [Network] = []
        var others: [PackInfo] = []
        /// The ways through these maps that are known already, by their ends. To find one takes most of a long trip's time.
        var known: [[Coordinate]: Itinerary] = [:]

        /// Whether a way could go through another map.
        var hasMore: Bool { packs.count + networks.count > 1 }

        func pack(_ id: String) -> Pack? { packs.first { $0.id == id } }

        /// The map that has both places.
        func pack(with a: Coordinate, _ b: Coordinate) -> Pack? { packs.first { $0.info.contains(a) && $0.info.contains(b) } }

        /// The maps to download for some places. Throws when there is none for one of them.
        func missing(at places: [Coordinate]) throws -> [String] {
            var out: [String] = []
            for c in places where !packs.contains(where: { $0.info.contains(c) }) {
                guard let map = others.first(where: { $0.contains(c) }) else { throw DirectionsProblem.outside }
                if !out.contains(map.id) { out.append(map.id) }
            }
            return out
        }
    }

    private func trips(_ q: Question, through maps: Maps) throws -> [Trip] {
        guard q.stops.isEmpty else { return try throughStops(q, through: maps) }
        return q.mode == .transit ? try rides(q, through: maps) : [try street(q, through: maps)]
    }

    /// How many ways with other lines to look for, and how many departures of each.
    private static let mostWays = 4, mostDepartures = 4

    /// The next departures, and for the next hour and a half, those of a few ways with other lines too.
    private func rides(_ q: Question, through maps: Maps) throws -> [Trip] {
        let home = maps.pack(with: q.from, q.to), packs = home.map { [$0] } ?? Timetables.packs(from: q.from, to: q.to, in: maps.packs)
        guard let first = packs.first, let last = packs.last else { throw DirectionsProblem.outside }
        let together = Timetables(packs, networks: maps.networks, from: q.from, to: q.to)
        guard let timetable = first.timetable else { throw DirectionsProblem.noWay }
        // They throw when the directions don't open
        let engines = (try engine(for: first), try engine(for: last))
        var asked: [[Coordinate]: [TimeInterval?]] = [:]  // Each search asks for the same walks again
        func walks(_ engine: Valhalla) -> Timetable.Walks {
            { place, others, back in
                let ends = back ? others + [place] : [place] + others
                if let known = asked[ends] { return known }
                var found: [TimeInterval?]?
                for meters in [nil] + Self.around where found?.contains(where: { $0 != nil }) != true {
                    guard let answer = try? engine.matrix(rawRequest: Directions.walksRequest(place, others, back: back, options: q.options, within: meters)),
                          let times = try? Directions.walks(from: answer), times.count == others.count else { continue }
                    found = times
                }
                let times = found ?? Timetable.estimate(place, others, back)
                asked[ends] = times
                return times
            }
        }
        var known: [[Coordinate]: Trip] = [:], found: [Trip] = [], leaving = q.leaving, times: [Ride: [Date]] = [:]
        func isWanted(_ j: Journey) -> Bool {
            if found.count < 5 { return true }
            guard let first = found.compactMap(\.leave).min(), j.leave < first.addingTimeInterval(5400) else { return false }
            let lines = j.legs.compactMap { if case .ride(let line, _, _, _) = $0 { line.sign } else { nil } }, ways = Trip.ways(of: found)
            guard let same = ways.first(where: { found[$0[0]].rides.map(\.value.sign) == lines }) else { return ways.count < Self.mostWays }
            return same.count < Self.mostDepartures
        }
        func later(than ride: Ride) -> [Date] {
            if let known = times[ride] { return known }
            let next = packs.lazy.compactMap { $0.timetable?.later(than: ride) }.first { !$0.isEmpty } ?? []
            times[ride] = next
            return next
        }
        // Operators think that people change faster than they do along the streets. When none works out or only a late one does, look for
        // those with more time to change, and then for the ones after them. Once without it, because it also counts where a train that
        // the timetable has in two parts goes on
        var missed = Date.distantFuture, tried: Set<Journey> = []
        for (i, changing) in [0, 4, 10, 0, 10, 10].enumerated() {
            if let first = found.compactMap(\.arrive).min(), i > 2 || first < missed.addingTimeInterval(1800) { break }
            try Task.checkCancellation()
            let journeys = together?.nextJourneys(from: q.from, to: q.to, leaving: leaving, walks: walks(engines.0), walksThere: walks(engines.1))
                ?? timetable.nextJourneys(from: q.from, to: q.to, leaving: leaving, changing: changing, walks: walks(engines.0))
            guard let last = journeys.map(\.leave).max() else { break }
            for j in journeys.prefix(60) where isWanted(j) {
                try Task.checkCancellation()
                var walks: [Int: Trip] = [:]
                for (i, leg) in j.legs.enumerated() {
                    guard case .walk(let a, let b, _, let meters, _) = leg, meters >= 25, let pack = home ?? maps.pack(with: a, b) else { continue }
                    walks[i] = known[[a, b]] ?? (try? street(Question(from: a, to: b, name: "", mode: .walk, staysOnLand: true, options: q.options), in: pack))
                    known[[a, b]] = walks[i]
                }
                guard let timed = j.timed(walks: walks.mapValues(\.seconds)) else { missed = min(missed, j.arrive); continue }
                guard tried.insert(timed).inserted else { continue }
                var next: [Int: [Date]] = [:]
                for (i, leg) in timed.legs.enumerated() {
                    if case .ride(let line, let sign, let stops, _) = leg { next[i] = later(than: Ride(line: line, headsign: sign, stops: stops)) }
                }
                found.append(Trip(timed, to: q.name, walks: walks, later: next))
            }
            if together != nil || changing == 10 { leaving = last.addingTimeInterval(60) }
        }
        guard !found.isEmpty else { throw DirectionsProblem.noWay }
        return found.sorted { ($0.arrive ?? .distantFuture, $1.leave ?? .distantPast) < ($1.arrive ?? .distantFuture, $0.leave ?? .distantPast) }
    }

    /// The seconds that the walks to some places take, the same as in directions. Nil where there is no way.
    func walks(from: Coordinate, to places: [Coordinate], options: RouteOptions, in pack: Pack) throws -> [TimeInterval?] {
        try Task.checkCancellation()
        let answer = try engine(for: pack).matrix(rawRequest: Directions.walksRequest(from, places, back: false, options: options))
        return try Directions.walks(from: answer)
    }

    /// The way to each stop, and to the end.
    private func legs(of q: Question) -> [Question] {
        let to = q.stops + [Stop(coordinate: q.to, name: q.name)]
        return to.indices.map { i in
            var leg = q
            (leg.from, leg.to, leg.name, leg.stops) = (i == 0 ? q.from : to[i - 1].coordinate, to[i].coordinate, to[i].name, [])
            if i > 0 { leg.heading = nil }
            return leg
        }
    }

    /// Finds the way to each stop, and joins them.
    private func throughStops(_ q: Question, through maps: Maps) throws -> [Trip] {
        let legs = legs(of: q), names = q.stops.map(\.name)
        guard q.mode == .transit else {
            guard let trip = Trip(try legs.map { try street($0, through: maps) }, stops: names, from: q.firstStop) else { throw DirectionsProblem.noWay }
            return [trip]
        }
        // Each departure goes on with the first one after it arrives
        var chains: [[Trip]] = [[]]
        for leg in legs {
            var next: [[Trip]] = []
            for chain in chains {
                try Task.checkCancellation()
                var leg = leg
                leg.leaving = chain.last?.arrive ?? q.leaving
                guard let options = try? rideOrWalk(leg, through: maps) else { continue }
                next += options.prefix(chains.count == 1 ? 5 : 1).map { chain + [$0] }
            }
            chains = next
        }
        let all = chains.compactMap { Trip($0, stops: names, from: q.firstStop) }, trips = all.filter { !$0.rides.isEmpty }
        guard !trips.isEmpty else { throw all.isEmpty ? DirectionsProblem.noWay : .walkingIsFaster }
        return trips
    }

    /// The next journeys, the one that arrives first in front. Between two stops, walking is often faster.
    private func rideOrWalk(_ q: Question, through maps: Maps) throws -> [Trip] {
        let rides = (try? rides(q, through: maps)) ?? [], first = rides.compactMap(\.arrive).min()
        if q.from.distance(to: q.to) < 3000, let walk = try? street(Question(from: q.from, to: q.to, name: q.name, mode: .walk, staysOnLand: true, options: q.options), through: maps) {
            let arrive = q.leaving.addingTimeInterval(walk.seconds)
            if arrive <= first ?? .distantFuture {
                let leg = Journey.Leg.walk(from: q.from, to: q.to, toName: q.name, meters: walk.meters, seconds: walk.seconds)
                return [Trip(Journey(leave: q.leaving, arrive: arrive, legs: [leg]), to: q.name, walks: [0: walk])]
            }
        }
        guard !rides.isEmpty else { throw DirectionsProblem.noWay }
        return rides.sorted { $0.arrive ?? .distantFuture < $1.arrive ?? .distantFuture }
    }

    /// The maps on the best way that aren't on the device. Throws when no way is known.
    private func missing(_ q: Question, through maps: inout Maps) throws -> [String] {
        var out: [String] = []
        for leg in legs(of: q) where maps.pack(with: leg.from, leg.to) == nil {
            // Older maps don't say where their roads go on, but the map at an end is missing in any case
            let way = try itineraries(leg, through: maps).first
            maps.known[[leg.from, leg.to]] = way
            let needs = try way?.maps.filter { maps.pack($0) == nil } ?? maps.missing(at: [leg.from, leg.to])
            out += needs.filter { !out.contains($0) }
        }
        return out
    }

    /// - Parameter under: the seconds that a way has to beat.
    private func itineraries(_ q: Question, through maps: Maps, under: TimeInterval = .infinity) throws -> [Itinerary] {
        // Only this needs the quick engine, which takes some 45 MB
        defer {
            for name in used where name.hasPrefix("quick-") { engines[name] = nil }
            used.removeAll { $0.hasPrefix("quick-") }
        }
        return try Itineraries(from: q.from, to: q.to, mode: q.mode, packs: maps.packs, networks: maps.networks, others: maps.others, under: under) { map, from, to in
            guard let pack = maps.pack(map) else { throw DirectionsProblem.noWay }
            let engine = try self.engine(for: Roads(pack), isQuick: q.mode == .car && from.count == 1)
            func ask(within meters: Int?) throws -> [[TimeInterval?]] {
                try Directions.times(from: engine.matrix(rawRequest: Directions.timesRequest(from: from, to: to, mode: q.staysOnLand ? .transit : q.mode, options: q.options, trip: [q.from, q.to], within: meters)))
            }
            var times = try ask(within: nil)
            for meters in Self.around where q.mode == .car && (from == [q.from] || to == [q.to]) && times.allSatisfy({ $0.allSatisfy { $0 == nil } }) { times = try ask(within: meters) }
            guard times.count == from.count, times.allSatisfy({ $0.count == to.count }) else { throw DirectionsProblem.noWay }
            return times
        }.find()
    }

    /// One way without stops, in one map or in pieces through several.
    private func street(_ q: Question, through maps: Maps) throws -> Trip {
        guard let pack = maps.pack(with: q.from, q.to) else {
            guard let way = try maps.known[[q.from, q.to]] ?? itineraries(q, through: maps).first else { throw DirectionsProblem.outside }
            return try street(q, along: way, through: maps)
        }
        let trip: Trip
        do { trip = try street(q, in: pack) } catch DirectionsProblem.noWay where maps.hasMore {
            guard let way = try itineraries(q, through: maps).first, way.pieces.count > 1 else { throw DirectionsProblem.noWay }
            return try street(q, along: way, through: maps)
        }
        // A map ends at a border, and the fast road may be just behind it
        guard maps.hasMore, let way = try? itineraries(q, through: maps, under: trip.seconds).first, way.pieces.count > 1, way.seconds < trip.seconds * 0.95 - 60,
              let other = try? street(q, along: way, through: maps), other.seconds < trip.seconds else { return trip }
        return other
    }

    private func street(_ q: Question, along way: Itinerary, through maps: Maps) throws -> Trip {
        let pieces = try way.pieces.enumerated().map { i, piece in
            guard let roads = maps.pack(piece.map).map(Roads.init) ?? maps.networks.first(where: { $0.id == piece.network }).map(Roads.init) else { throw DirectionsProblem.outside }
            var part = q
            (part.from, part.to) = (piece.from, piece.to)
            if i > 0 { part.heading = nil }
            if i < way.pieces.count - 1 { part.name = "" }
            return try street(part, on: roads, trip: [q.from, q.to])
        }
        guard let trip = Trip(pieces: pieces) else { throw DirectionsProblem.noWay }
        return trip
    }

    private func street(_ q: Question, in pack: Pack) throws -> Trip { try street(q, on: Roads(pack)) }

    /// - Parameter trip: the ends of the whole trip, when this is a piece of it.
    private func street(_ q: Question, on roads: Roads, trip: [Coordinate]? = nil) throws -> Trip {
        let engine = try engine(for: roads), mode = q.staysOnLand ? .transit : q.mode
        func ask(within meters: Int?, atStart: Bool = true, atEnd: Bool = true) throws -> String {
            try engine.route(rawRequest: Directions.request(from: q.from, to: q.to, mode: mode, options: q.options, miles: q.miles, heading: q.heading, trip: trip, within: meters, atStart: atStart, atEnd: atEnd))
        }
        // On foot and by bike, only one end moves, or the way could begin across a river, next to its end
        let wider: [(Int?, Bool, Bool)] = Self.around.flatMap { q.mode == .car ? [($0, true, true)] : [($0, true, false), ($0, false, true)] }
        var found: String?
        for (meters, atStart, atEnd) in [(nil, true, true)] + wider where found == nil {
            do { found = try ask(within: meters, atStart: atStart, atEnd: atEnd) } catch { Self.log.info("No way: \(String(describing: error), privacy: .public)") }
        }
        guard let answer = found else { throw DirectionsProblem.noWay }
        let details = try? engine.traceAttributes(rawRequest: Directions.detailsRequest(shape: Directions.shape(of: answer), mode: mode, options: q.options))
        return try Directions.trip(from: answer, details: details, mode: q.mode, to: q.name)
    }

    /// The meters around an end that may start on another street, one after the other, when the closest one leads nowhere. Valhalla takes the quickest in them,
    /// and not the closest.
    private static let around: [Int?] = [100, 200]

    /// The file with the roads of a map or of a country's network.
    private struct Roads {
        let id: String
        let folder: URL
        let file: URL

        init(_ pack: Pack) { (id, folder, file) = (pack.id, pack.folder, pack.directionsFile) }
        init(_ network: Network) { (id, folder, file) = ("network-" + network.id, network.folder, network.directionsFile) }
    }

    private func engine(for pack: Pack) throws -> Valhalla { try engine(for: Roads(pack)) }

    /// - Parameter isQuick: for how long a car takes from one place to many, about seven times as fast. From many places to one it's
    ///   often minutes off, and walks and rides are as fast without it.
    private func engine(for roads: Roads, isQuick: Bool = false) throws -> Valhalla {
        let name = (isQuick ? "quick-" : "") + roads.id
        used.removeAll { $0 == name }
        if let known = engines[name], known.folder == roads.folder {
            used.append(name)
            return known.engine
        }
        engines[name] = nil
        while used.count >= Self.mostOpen { close() }
        // Without room for the file, Valhalla doesn't throw but ends the app
        while !Self.hasRoom(for: roads.file) {
            guard !used.isEmpty else {
                Self.log.error("No room for the directions of \(roads.id, privacy: .public)")
                throw DirectionsProblem.broken("No room for \(roads.id)")
            }
            close()
        }
        do {
            var config = try ValhallaConfig(tileExtractTar: roads.file)
            config.serviceLimits?.allowHardExclusions = true  // Without it, Valhalla may ignore that a walk can't take a ferry
            if isQuick { config.thor?.sourceToTargetAlgorithm = "timedistancematrix" }
            Self.takeLittle(&config)
            let engine = try Valhalla(config, configName: "directions-\(name).json")
            engines[name] = (roads.folder, engine)
            used.append(name)
            return engine
        } catch {
            Self.log.error("Directions for \(roads.id, privacy: .public) don't open: \(String(describing: error), privacy: .public)")
            throw DirectionsProblem.broken(String(describing: error))
        }
    }

    /// How many engines stay open. Each keeps some 30 MB, and a long drive asks about many maps. Opening one again is quick.
    private static let mostOpen = 12

    /// Closes the engine that wasn't used for longest.
    private func close() { engines[used.removeFirst()] = nil }

    /// Valhalla reserves room for a server's searches: 2 million steps for each place that it's asked about, which for 40 places
    /// are 8 GB, and it keeps half of that. An iPhone doesn't give an app so much, even when nothing is ever in it. This starts
    /// small and grows when a search needs it, and the answers and their speed are the same.
    private static func takeLittle(_ config: inout ValhallaConfig) {
        let steps = 10_000
        config.thor?.maxReservedLabelsCountAstar = steps
        config.thor?.maxReservedLabelsCountBidirAstar = steps
        config.thor?.maxReservedLabelsCountDijkstras = steps
        config.thor?.maxReservedLabelsCountBidirDijkstras = steps
        config.thor?.clearReservedMemory = true
    }

    /// Whether the app gets enough addresses for a file and for a search in it.
    static func hasRoom(for file: URL, search: Int = 512 << 20) -> Bool {
        let size = ((try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int) ?? 0) + search
        guard let room = mmap(nil, size, PROT_NONE, MAP_PRIVATE | MAP_ANON, -1, 0), room != MAP_FAILED else { return false }
        munmap(room, size)
        return true
    }
}
