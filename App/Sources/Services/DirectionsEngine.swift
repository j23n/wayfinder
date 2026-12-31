import Foundation
import os
import Valhalla
import ValhallaConfigModels
import WayfinderKit

/// Finds ways from one place to another on this device: Valhalla for walking, bikes and cars, and the timetable
/// for public transport.
actor DirectionsEngine {
    private var engines: [URL: Valhalla] = [:]
    private static let log = Logger(subsystem: "com.j23n.wayfinder", category: "directions")

    struct Question: Hashable, Sendable {
        var from: Coordinate
        var to: Coordinate
        var name: String
        var mode: TravelMode
        var options = RouteOptions()
        var miles = false
        /// The direction of travel, when the person is on their way already.
        var heading: Double?
        var leaving = Date()
    }

    /// One way for walking, bikes and cars; a few departures for public transport.
    func trips(_ q: Question, in pack: Pack) throws -> [Trip] {
        guard pack.info.box.contains(q.from), pack.info.box.contains(q.to) else { throw DirectionsProblem.outside }
        guard q.mode == .transit else { return [try street(q, in: pack)] }
        guard let timetable = pack.timetable else { throw DirectionsProblem.noWay }
        let zone = TimeZone(identifier: pack.info.timezone) ?? .current
        var known: [[Coordinate]: Trip] = [:], found: [Trip] = [], late = 0.0
        func look(leaving: Date) {
            for j in timetable.journeys(from: q.from, to: q.to, leaving: leaving) {
                var walks: [Int: Trip] = [:]
                for (i, leg) in j.legs.enumerated() {
                    guard case .walk(let a, let b, _, let meters, _) = leg, meters >= 25 else { continue }
                    walks[i] = known[[a, b]] ?? (try? street(Question(from: a, to: b, name: "", mode: .walk, options: q.options), in: pack))
                    known[[a, b]] = walks[i]
                }
                guard let timed = j.timed(walks: walks.mapValues(\.seconds), notBefore: q.leaving, late: &late) else { continue }
                let trip = Trip(timed, to: q.name, walks: walks, zone: zone)
                if !found.contains(trip) { found.append(trip) }
            }
        }
        look(leaving: q.leaving)
        // The way to the stop takes longer than the search thought: look at what comes next
        if found.count < 3, late > 0 { look(leaving: q.leaving.addingTimeInterval(late.rounded(.up) + 60)) }
        guard !found.isEmpty else { throw DirectionsProblem.noWay }
        return found.sorted { ($0.arrive ?? .distantFuture, $1.leave ?? .distantPast) < ($1.arrive ?? .distantFuture, $0.leave ?? .distantPast) }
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
        if let known = engines[pack.folder] { return known }
        do {
            let engine = try Valhalla(ValhallaConfig(tileExtractTar: pack.directionsFile), configName: "directions-\(pack.id).json")
            engines[pack.folder] = engine
            return engine
        } catch {
            Self.log.error("Directions for \(pack.id, privacy: .public) don't open: \(String(describing: error), privacy: .public)")
            throw DirectionsProblem.broken(String(describing: error))
        }
    }
}
