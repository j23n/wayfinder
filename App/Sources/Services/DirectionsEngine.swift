import Foundation
import os
import Valhalla
import ValhallaConfigModels
import WayfinderKit

/// Finds ways from one place to another on this device: Valhalla for walking, bikes and cars, and nigiri
/// for public transport.
actor DirectionsEngine {
    /// By the map's ID. A new copy of a map has another folder, and gets a new engine.
    private var engines: [String: (folder: URL, engine: Valhalla)] = [:]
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
        var options = RouteOptions()
        var miles = false
        /// The direction of travel, when the person is on their way already.
        var heading: Double?
        var leaving = Date()
    }

    /// One way for walking, bikes and cars; the next few departures for public transport, also when they are days away.
    /// The map that has all the places finds them.
    func trips(_ q: Question, in packs: [Pack]) throws -> [Trip] {
        let places = [q.from, q.to] + q.stops.map(\.coordinate)
        guard let pack = packs.first(where: { places.allSatisfy($0.info.contains) }) else { throw DirectionsProblem.outside }
        return try trips(q, in: pack)
    }

    private func trips(_ q: Question, in pack: Pack) throws -> [Trip] {
        guard q.stops.isEmpty else { return try throughStops(q, in: pack) }
        guard q.mode == .transit else { return [try street(q, in: pack)] }
        guard let timetable = pack.timetable else { throw DirectionsProblem.noWay }
        let zone = TimeZone(identifier: pack.info.timezone) ?? .current
        let engine = try engine(for: pack)
        var known: [[Coordinate]: Trip] = [:], found: [Trip] = [], leaving = q.leaving
        // When none works out with its walks along the streets, the ones after them may
        for _ in 0 ..< 4 where found.isEmpty {
            try Task.checkCancellation()
            let journeys = timetable.nextJourneys(from: q.from, to: q.to, leaving: leaving) { place, others, back in
                guard let answer = try? engine.matrix(rawRequest: Directions.walksRequest(place, others, back: back, options: q.options)),
                      let times = try? Directions.walks(from: answer), times.count == others.count else { return Timetable.estimate(place, others, back) }
                return times
            }
            guard let last = journeys.map(\.leave).max() else { break }
            for j in journeys where found.count < 5 {
                var walks: [Int: Trip] = [:]
                for (i, leg) in j.legs.enumerated() {
                    guard case .walk(let a, let b, _, let meters, _) = leg, meters >= 25 else { continue }
                    walks[i] = known[[a, b]] ?? (try? street(Question(from: a, to: b, name: "", mode: .walk, options: q.options), in: pack))
                    known[[a, b]] = walks[i]
                }
                if let timed = j.timed(walks: walks.mapValues(\.seconds)) { found.append(Trip(timed, to: q.name, walks: walks, zone: zone)) }
            }
            leaving = last.addingTimeInterval(60)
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

    /// Finds the way to each stop, and joins them.
    private func throughStops(_ q: Question, in pack: Pack) throws -> [Trip] {
        let to = q.stops + [Stop(coordinate: q.to, name: q.name)]
        let legs = to.indices.map { i in
            var leg = q
            (leg.from, leg.to, leg.name, leg.stops) = (i == 0 ? q.from : to[i - 1].coordinate, to[i].coordinate, to[i].name, [])
            if i > 0 { leg.heading = nil }
            return leg
        }
        let names = q.stops.map(\.name)
        guard q.mode == .transit else {
            guard let trip = Trip(try legs.map { try street($0, in: pack) }, stops: names, from: q.firstStop) else { throw DirectionsProblem.noWay }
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
                guard let options = try? rideOrWalk(leg, in: pack) else { continue }
                next += (chains.count == 1 ? options : Array(options.prefix(1))).map { chain + [$0] }
            }
            chains = next
        }
        let all = chains.compactMap { Trip($0, stops: names, from: q.firstStop) }, trips = all.filter { !$0.rides.isEmpty }
        guard !trips.isEmpty else { throw all.isEmpty ? DirectionsProblem.noWay : .walkingIsFaster }
        return trips
    }

    /// The next journeys, the one that arrives first in front. Between two stops, walking is often faster.
    private func rideOrWalk(_ q: Question, in pack: Pack) throws -> [Trip] {
        let rides = (try? trips(q, in: pack)) ?? [], first = rides.compactMap(\.arrive).min()
        if q.from.distance(to: q.to) < 3000, let walk = try? street(Question(from: q.from, to: q.to, name: q.name, mode: .walk, options: q.options), in: pack) {
            let arrive = q.leaving.addingTimeInterval(walk.seconds)
            if arrive <= first ?? .distantFuture {
                let leg = Journey.Leg.walk(from: q.from, to: q.to, toName: q.name, meters: walk.meters, seconds: walk.seconds)
                return [Trip(Journey(leave: q.leaving, arrive: arrive, legs: [leg]), to: q.name, walks: [0: walk], zone: TimeZone(identifier: pack.info.timezone) ?? .current)]
            }
        }
        guard !rides.isEmpty else { throw DirectionsProblem.noWay }
        return rides.sorted { $0.arrive ?? .distantFuture < $1.arrive ?? .distantFuture }
    }

    private func street(_ q: Question, in pack: Pack) throws -> Trip {
        let engine = try engine(for: pack)
        let answer: String
        do {
            answer = try engine.route(rawRequest: Directions.request(from: q.from, to: q.to, mode: q.mode, options: q.options, miles: q.miles, heading: q.heading))
        } catch {
            Self.log.info("No way: \(String(describing: error), privacy: .public)")
            throw DirectionsProblem.noWay
        }
        let details = try? engine.traceAttributes(rawRequest: Directions.detailsRequest(shape: Directions.shape(of: answer), mode: q.mode, options: q.options))
        return try Directions.trip(from: answer, details: details, mode: q.mode, to: q.name)
    }

    private func engine(for pack: Pack) throws -> Valhalla {
        if let known = engines[pack.id], known.folder == pack.folder { return known.engine }
        do {
            let engine = try Valhalla(ValhallaConfig(tileExtractTar: pack.directionsFile), configName: "directions-\(pack.id).json")
            engines[pack.id] = (pack.folder, engine)
            return engine
        } catch {
            Self.log.error("Directions for \(pack.id, privacy: .public) don't open: \(String(describing: error), privacy: .public)")
            throw DirectionsProblem.broken(String(describing: error))
        }
    }
}
