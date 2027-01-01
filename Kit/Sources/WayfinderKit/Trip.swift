import Foundation

/// How a person goes.
public enum TravelMode: String, Codable, CaseIterable, Sendable, Identifiable {
    case walk, bike, car, transit
    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .walk: "Walk"
        case .bike: "Bike"
        case .car: "Car"
        case .transit: "Transit"
        }
    }
}

/// What a person prefers on the way. It's set where the directions are, not in the settings.
public struct RouteOptions: Codable, Hashable, Sendable {
    public var avoidStairs = false
    public var quietStreets = true
    public var avoidMotorways = false
    public var avoidTolls = false
    public var avoidFerries = false
    public init() {}
}

/// The picture for a turn.
public enum Sign: Codable, Hashable, Sendable {
    case straight, slightLeft, left, sharpLeft, slightRight, right, sharpRight, uTurn, merge, ferry, start, arrive
    case roundabout(exit: Int)
    case ride(mode: String)
    /// A stop on the way that the person chose, by its number.
    case stop(Int)
}

/// One lane before a turn, with the arrows painted on it.
public struct Lane: Codable, Hashable, Sendable {
    public enum Arrow: Int, Codable, Sendable, CaseIterable {
        case through = 2, sharpLeft = 4, left = 8, slightLeft = 16, slightRight = 32, right = 64, sharpRight = 128, uTurn = 256
    }
    public var arrows: [Arrow]
    /// Whether the lane goes where the route goes.
    public var isGood: Bool

    public init(arrows: [Arrow], isGood: Bool) {
        self.arrows = arrows
        self.isGood = isGood
    }
}

public struct Step: Codable, Hashable, Sendable, Identifiable {
    public var sign: Sign
    public var text: String
    /// The street after the turn, or empty.
    public var street = ""
    /// Where it happens, in meters from the start, and how long the way after it is.
    public var at: Double
    public var meters: Double
    public var seconds: Double
    /// What the voice says some way before, and right at the turn.
    public var early = ""
    public var now = ""
    public var lanes: [Lane] = []
    /// By public transport: the bus or train to take.
    public var ride: Ride?
    /// By public transport: the turns of a walk, where the streets are known. Each is as far from the trip's start as `at` says.
    public var turns: [Step] = []
    public var line: Journey.Line? { ride?.line }
    public var stops: [Journey.Stop] { ride?.stops ?? [] }
    public var id: Double {
        if case .stop = sign { return at + 0.00005 }
        return at + Double(text.count) / 10000
    }
}

/// What a stretch of a bike route is like.
public enum WayKind: String, Codable, Hashable, Sendable, CaseIterable {
    case path, quiet, road
    public var label: String {
        switch self {
        case .path: "Cycle path"
        case .quiet: "Quiet street"
        case .road: "Road"
        }
    }
}

/// A value that holds for a part of the route.
public struct Stretch<Value: Hashable & Sendable>: Hashable, Sendable {
    public var from: Double
    public var to: Double
    public var value: Value
    public var length: Double { to - from }

    public init(from: Double, to: Double, value: Value) {
        self.from = from
        self.to = to
        self.value = value
    }
}

extension Stretch: Codable where Value: Codable {}

/// A way to a place, whatever it's made of.
public struct Trip: Codable, Hashable, Sendable {
    public var mode: TravelMode
    public var path: Path
    public var seconds: Double
    public var steps: [Step]
    /// Bike: what the way is like.
    public var ways: [Stretch<WayKind>] = []
    /// Car: the speed limits, in km/h.
    public var limits: [Stretch<Int>] = []
    /// Meters up, all together. Nil when it isn't known.
    public var ascent: Double?
    public var hasToll = false
    public var hasFerry = false
    /// Whether it follows a trail. Then no other way is as good, and the guide leads back to it.
    public var isTrail = false
    /// Meters above the sea along a trail, at even distances.
    public var heights: [Int]?
    /// Transit: the parts, to draw each in its line's color.
    public var rides: [Stretch<Journey.Line>] = []
    public var leave: Date?
    public var arrive: Date?

    public init(mode: TravelMode, path: Path, seconds: Double, steps: [Step]) {
        self.mode = mode
        self.path = path
        self.seconds = seconds
        self.steps = steps
    }

    public var meters: Double { path.length }
}

public enum DirectionsProblem: Error, Equatable, Sendable {
    /// One of the ends isn't on the map.
    case outside
    case noWay
    /// Buses and trains go there, but later than someone on foot.
    case walkingIsFaster
    /// Much too far to walk or to go by bike.
    case tooFar
    case broken(String)
}

/// Questions to Valhalla and its answers, both JSON. The engine itself is in the app: it has no build for Linux.
public enum Directions {
    /// Meters a second on foot.
    static let pace = 1.25

    public static func costing(_ mode: TravelMode, _ o: RouteOptions) -> (name: String, options: [String: Any]) {
        switch mode {
        case .walk, .transit:
            var options: [String: Any] = ["walking_speed": 4.8, "step_penalty": o.avoidStairs ? 3600 : 0, "use_hills": 0.4, "max_hiking_difficulty": 2]
            // Valhalla knows how long a ferry takes, but not when it leaves. So someone on foot only takes one where the way around is
            // more than an hour longer. And the walks to and from stops never do: the timetable has the boats
            if mode == .walk { options["use_ferry"] = 0.4 } else { options["exclude_ferries"] = true }
            return ("pedestrian", options)
        case .bike:
            return ("bicycle", ["bicycle_type": "Hybrid", "cycling_speed": 18, "use_roads": o.quietStreets ? 0.1 : 0.8, "use_hills": o.quietStreets ? 0.3 : 0.6, "avoid_bad_surfaces": o.quietStreets ? 0.5 : 0.7])
        case .car:
            // With more than Valhalla's own 0.5, a way leaves the motorway at an exit only to turn back onto it
            return ("auto", ["use_highways": o.avoidMotorways ? 0 : 0.5, "use_tolls": o.avoidTolls ? 0 : 0.5, "use_ferry": o.avoidFerries ? 0 : 0.5])
        }
    }

    private static func json(_ o: [String: Any]) -> String {
        (try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys])).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }

    /// - Parameters:
    ///   - heading: the direction of travel, for a new route on the way, so that it doesn't start with a U-turn.
    ///   - meters: see `place`.
    ///   - atStart, atEnd: which of the two places may be on another street within those meters. With both, a walk could begin on the
    ///     other side of a river, next to its end.
    public static func request(from a: Coordinate, to b: Coordinate, mode: TravelMode, options: RouteOptions = RouteOptions(), miles: Bool = false, heading: Double? = nil, trip: [Coordinate]? = nil, within meters: Int? = nil,
                               atStart: Bool = true, atEnd: Bool = true) -> String {
        let cost = costing(mode, options)
        var start = place(a, mode, trip, atStart ? meters : nil)
        if let heading, mode != .walk { start["heading"] = Int(heading); start["heading_tolerance"] = 60 }
        return json(["locations": [start, place(b, mode, trip, atEnd ? meters : nil)], "costing": cost.name, "costing_options": [cost.name: cost.options], "turn_lanes": true,
                     "directions_options": ["units": miles ? "miles" : "kilometers", "language": "en-US"]])
    }

    /// The question for what each piece of a route is like.
    public static func detailsRequest(shape: String, mode: TravelMode, options: RouteOptions = RouteOptions()) -> String {
        let cost = costing(mode, options)
        return json(["encoded_polyline": shape, "shape_match": "edge_walk", "costing": cost.name, "costing_options": [cost.name: cost.options],
                     "filters": ["action": "include", "attributes": ["edge.use", "edge.road_class", "edge.cycle_lane", "edge.speed_limit", "edge.begin_shape_index", "edge.end_shape_index", "edge.mean_elevation"]]])
    }

    /// Valhalla may take a road further away when the closest one soon ends, which is right for a place, but not for a crossing
    /// from one map into the next. That one is on its road.
    /// - Parameters:
    ///   - trip: the ends of a trip through several maps. Any other place is a crossing.
    ///   - meters: takes any street so close to an end, for when the closest one can't be reached. In an old town, a car may
    ///     only leave some, and a palace's garden has paths of its own behind its walls.
    private static func place(_ c: Coordinate, _ mode: TravelMode, _ trip: [Coordinate]?, _ meters: Int?) -> [String: Any] {
        var out: [String: Any] = ["lat": c.lat, "lon": c.lon]
        if trip?.contains(c) == false { out["minimum_reachability"] = 0; return out }
        if let meters { out["radius"] = meters }
        // Where a boat stops, its way is closer than the pier. Someone on foot would start on the water, without a boat
        if mode == .walk || mode == .transit { out["search_filter"] = ["exclude_ferry": true] }
        return out
    }

    /// The question for how long it takes from each of some places to each of others.
    public static func timesRequest(from: [Coordinate], to: [Coordinate], mode: TravelMode, options: RouteOptions = RouteOptions(), trip: [Coordinate]? = nil, within meters: Int? = nil) -> String {
        let cost = costing(mode, options), places = { (all: [Coordinate]) in all.map { place($0, mode, trip, meters) } }
        return json(["sources": places(from), "targets": places(to), "costing": cost.name, "costing_options": [cost.name: cost.options]])
    }

    private struct Matrix: Decodable {
        struct Cell: Decodable {
            var time: Double?
            /// Kilometers.
            var distance: Double?
            /// Valhalla sometimes subtracts too much at the ends of a short way, and then writes a number of billions of years.
            var isBroken: Bool { time.map { $0 > 1e9 || $0 < 0 } ?? false }
        }
        var sources_to_targets: [[Cell]]

        init(_ answer: String) throws { self = try JSONDecoder().decode(Matrix.self, from: Data(answer.utf8)) }
    }

    /// The seconds from each place to each other one in the answer. Nil where there is no way.
    public static func times(from answer: String) throws -> [[TimeInterval?]] {
        try Matrix(answer).sources_to_targets.map { $0.map { $0.isBroken ? nil : $0.time } }
    }

    /// The question for how long the walks from one place to many take, or back from each of them. They stay on land.
    /// - Parameter meters: takes any street so close to the one place, for when the closest one can't be reached.
    public static func walksRequest(_ one: Coordinate, _ others: [Coordinate], back: Bool, options: RouteOptions = RouteOptions(), within meters: Int? = nil) -> String {
        let cost = costing(.transit, options), one = [place(one, .transit, nil, meters)], others = others.map { place($0, .transit, nil, nil) }
        return json(["sources": back ? others : one, "targets": back ? one : others, "costing": cost.name, "costing_options": [cost.name: cost.options]])
    }

    /// The seconds of each walk in the answer, in order. Nil where there is no way.
    public static func walks(from answer: String) throws -> [TimeInterval?] {
        try Matrix(answer).sources_to_targets.joined().map { $0.isBroken ? $0.distance.map { $0 * 1000 / pace } : $0.time }
    }

    private struct Answer: Decodable {
        struct Trip: Decodable {
            struct Summary: Decodable { var time: Double; var length: Double; var has_toll: Bool?; var has_ferry: Bool? }
            struct Leg: Decodable { var maneuvers: [Maneuver]; var shape: String }
            var legs: [Leg]
            var summary: Summary
            var status: Int
        }
        struct LaneInfo: Decodable { var directions: Int?; var valid: Int?; var active: Int? }
        struct Maneuver: Decodable {
            var type: Int
            var instruction: String
            var verbal_transition_alert_instruction: String?
            var verbal_pre_transition_instruction: String?
            var time: Double
            var length: Double
            var begin_shape_index: Int
            var street_names: [String]?
            var roundabout_exit_count: Int?
            var lanes: [LaneInfo]?
        }
        var trip: Trip
    }

    private struct Details: Decodable {
        struct Edge: Decodable {
            var use: String?
            var road_class: String?
            var cycle_lane: String?
            /// A number, or "unlimited".
            var speed_limit: Limit?
            var begin_shape_index: Int
            var end_shape_index: Int
            var mean_elevation: Double?
        }
        struct Limit: Decodable {
            var kmh: Int?
            init(from decoder: any Decoder) throws { kmh = try? decoder.singleValueContainer().decode(Int.self) }
        }
        var edges: [Edge]
    }

    public static func shape(of answer: String) throws -> String {
        try decode(answer).trip.legs.first?.shape ?? ""
    }

    private static func decode(_ answer: String) throws -> Answer {
        do { return try JSONDecoder().decode(Answer.self, from: Data(answer.utf8)) } catch { throw DirectionsProblem.broken("\(error)") }
    }

    public static func trip(from answer: String, details: String?, mode: TravelMode, to name: String) throws -> Trip {
        let read = try decode(answer).trip
        guard read.status == 0, let leg = read.legs.first else { throw DirectionsProblem.noWay }
        let path = Path(Polyline.decode(leg.shape))
        guard path.points.count > 1 else { throw DirectionsProblem.noWay }
        var steps: [Step] = []
        for (i, m) in leg.maneuvers.enumerated() {
            let at = path.meters[min(max(0, m.begin_shape_index), path.meters.count - 1)]
            let next = i + 1 < leg.maneuvers.count ? path.meters[min(leg.maneuvers[i + 1].begin_shape_index, path.meters.count - 1)] : path.length
            var text = m.instruction
            if text.hasSuffix(".") { text.removeLast() }
            if (4 ... 6).contains(m.type) { text = "Arrive at " + name }
            // "Exit the roundabout" right after "take the 2nd exit" says the same twice
            if m.type == 27, let last = steps.last, case .roundabout = last.sign {
                steps[steps.count - 1].meters += next - at
                steps[steps.count - 1].seconds += m.time
                continue
            }
            // Nobody notices going straight on for a few steps
            if sign(m) == .straight, next - at < 8, !steps.isEmpty {
                steps[steps.count - 1].meters += next - at
                steps[steps.count - 1].seconds += m.time
                continue
            }
            let lanes = (m.lanes ?? []).map { l in
                Lane(arrows: Lane.Arrow.allCases.filter { (l.directions ?? 0) & $0.rawValue != 0 }, isGood: (l.active ?? 0) | (l.valid ?? 0) != 0)
            }
            steps.append(Step(sign: sign(m), text: text, street: m.street_names?.first ?? "", at: at, meters: next - at, seconds: m.time, early: m.verbal_transition_alert_instruction ?? "",
                              now: m.verbal_pre_transition_instruction ?? m.instruction, lanes: lanes.contains(where: \.isGood) && lanes.contains { !$0.isGood } ? lanes : []))
        }
        var trip = Trip(mode: mode, path: path, seconds: read.summary.time, steps: steps)
        trip.hasToll = read.summary.has_toll ?? false
        trip.hasFerry = read.summary.has_ferry ?? false
        if let details, let edges = try? JSONDecoder().decode(Details.self, from: Data(details.utf8)).edges { add(edges, to: &trip) }
        return trip
    }

    private static func add(_ edges: [Details.Edge], to trip: inout Trip) {
        let m = trip.path.meters
        func span(_ e: Details.Edge) -> (Double, Double) { (m[min(e.begin_shape_index, m.count - 1)], m[min(e.end_shape_index, m.count - 1)]) }
        if trip.mode == .bike {
            var all: [Stretch<WayKind>] = []
            for e in edges {
                let (a, b) = span(e)
                add(kind(e), a, b, to: &all)
            }
            trip.ways = smooth(all)
        }
        if trip.mode == .car {
            for e in edges {
                let (a, b) = span(e)
                // 0 is "not known": then no sign shows
                add(e.speed_limit?.kmh ?? 0, a, b, to: &trip.limits)
            }
        }
        // Small steps up and down are the elevation model's noise
        let heights = edges.compactMap(\.mean_elevation)
        if heights.count == edges.count, var low = heights.first {
            var up = 0.0, top = low
            for h in heights {
                if h > top { top = h }
                if h < low, top == low { low = h; top = h }
                if top - h > 6 { up += max(0, top - low); low = h; top = h }
            }
            trip.ascent = up + max(0, top - low)
        }
    }

    private static func add<V: Hashable>(_ value: V, _ a: Double, _ b: Double, to all: inout [Stretch<V>]) {
        guard b > a else { return }
        if let last = all.last, last.value == value { all[all.count - 1].to = b } else { all.append(Stretch(from: a, to: b, value: value)) }
    }

    /// Joins pieces that are too short to say anything, such as a crossing.
    private static func smooth(_ all: [Stretch<WayKind>]) -> [Stretch<WayKind>] {
        var out: [Stretch<WayKind>] = []
        for s in all {
            if let last = out.last, last.value == s.value || s.length < 40 { out[out.count - 1].to = s.to } else { out.append(s) }
        }
        if out.count > 1, out[0].length < 40 { out[1].from = 0; out.removeFirst() }
        return out
    }

    private static func kind(_ e: Details.Edge) -> WayKind {
        if ["separated", "dedicated"].contains(e.cycle_lane ?? "") { return .path }
        switch e.use ?? "road" {
        case "cycleway", "footway", "pedestrian", "path", "mountain_bike", "sidewalk", "bridleway": return .path
        case "living_street", "track", "service_road", "alley", "driveway", "parking_aisle": return .quiet
        default: return ["residential", "service_other", "unclassified"].contains(e.road_class ?? "") ? .quiet : .road
        }
    }

    private static func sign(_ m: Answer.Maneuver) -> Sign {
        switch m.type {
        case 1 ... 3: .start
        case 4 ... 6: .arrive
        case 9, 18, 20, 23: .slightRight
        case 10: .right
        case 11: .sharpRight
        case 12, 13: .uTurn
        case 14: .sharpLeft
        case 15: .left
        case 16, 19, 21, 24: .slightLeft
        case 25, 37, 38: .merge
        case 26: .roundabout(exit: m.roundabout_exit_count ?? 1)
        case 27: .right
        case 28, 29: .ferry
        default: .straight
        }
    }
}

extension Trip {
    /// Ways from one stop to the next, as one trip.
    /// - Parameters:
    ///   - names: the stops between the legs.
    ///   - number: the first stop's number. It isn't 1 when a new route starts after a few stops.
    public init?(_ legs: [Trip], stops names: [String], from number: Int = 1) { self.init(legs, between: names, from: number) }

    /// Pieces of one way, each from another map. Nothing says where one ends.
    public init?(pieces: [Trip]) { self.init(pieces, between: Array(repeating: nil, count: max(0, pieces.count - 1)), from: 1) }

    private init?(_ legs: [Trip], between names: [String?], from number: Int) {
        guard var all = legs.first, names.count == legs.count - 1 else { return nil }
        for (i, leg) in legs.enumerated().dropFirst() {
            let end = all.path.length, isSame = all.path.points.last == leg.path.points.first
            let path = Path(all.path.points + leg.path.points.dropFirst(isSame ? 1 : 0))
            let start = path.meters[all.path.points.count - (isSame ? 1 : 0)]
            func moved<V>(_ s: [Stretch<V>]) -> [Stretch<V>] { s.map { Stretch(from: $0.from + start, to: $0.to + start, value: $0.value) } }
            var steps = leg.steps.map { step in
                var step = step
                step.at += start
                for n in step.turns.indices { step.turns[n].at += start }
                return step
            }
            let last = all.steps.last?.sign == .arrive ? all.steps.removeLast() : nil
            var wait = 0.0
            if let name = names[i - 1] {
                var stop = Step(sign: .stop(number + i - 1), text: name, at: end, meters: start - end, seconds: 0)
                if let last, !last.early.isEmpty { stop.early = "You will arrive at " + name }
                // The next bus may leave some time after the last one came
                if let came = all.arrive, let leaves = leg.leave { stop.seconds = max(0, leaves.timeIntervalSince(came)) }
                wait = stop.seconds
                all.steps.append(stop)
            } else if let first = steps.first, first.sign == .start, let n = all.steps.indices.last {
                // The road goes on, so the last turn holds until the next piece's first one
                steps.removeFirst()
                all.steps[n].meters += start - end + first.meters
                all.steps[n].seconds += first.seconds
                if let arrives = all.steps[n].now.range(of: ". Then ") { all.steps[n].now = all.steps[n].now[..<arrives.lowerBound] + "." }
            }
            all.steps += steps
            all.path = path
            all.seconds += wait + leg.seconds
            all.ways += moved(leg.ways)
            all.limits += moved(leg.limits)
            all.rides += moved(leg.rides)
            all.ascent = all.ascent.flatMap { a in leg.ascent.map { a + $0 } }
            all.hasToll = all.hasToll || leg.hasToll
            all.hasFerry = all.hasFerry || leg.hasFerry
            all.arrive = leg.arrive
        }
        self = all
    }

    /// The chosen stops, with when the person gets to each, in seconds from the start.
    public var stops: [(number: Int, step: Step, after: TimeInterval)] {
        var after = 0.0, out: [(Int, Step, TimeInterval)] = []
        for step in steps {
            if case .stop(let n) = step.sign { out.append((n, step, after)) }
            after += step.seconds
        }
        return out
    }

    /// A journey as one trip, with the walks along real streets where those are known.
    /// - Parameter later: when the line of a ride goes on after it, by the ride's place among the legs.
    public init(_ journey: Journey, to name: String, walks: [Int: Trip] = [:], later: [Int: [Date]] = [:]) {
        var points: [Coordinate] = [], steps: [Step] = [], rides: [Stretch<Journey.Line>] = [], length = 0.0
        func append(_ more: [Coordinate]) -> Double {
            let before = length
            for p in more where points.last != p {
                if let last = points.last { length += last.distance(to: p) }
                points.append(p)
            }
            return length - before
        }
        var clock = journey.leave
        for (i, leg) in journey.legs.enumerated() {
            let at = length
            switch leg {
            case .walk(let a, let b, let toName, let meters, let seconds):
                let isLast = i == journey.legs.count - 1
                if meters < 25, !isLast { continue }
                let street = walks[i], streets = street?.path.points ?? []
                // From the place to the street that it's on
                let before = append([a] + streets.prefix(1)), m = before + append(streets + [b])
                let turns = (street?.steps ?? []).filter { $0.sign != .arrive }.map { turn in
                    var turn = turn
                    turn.at += at + before
                    return turn
                }
                steps.append(Step(sign: .straight, text: Self.walkTo + (isLast || toName.isEmpty ? name : toName), at: at, meters: m, seconds: seconds, turns: turns))
                clock += seconds
            case .ride(let line, let headsign, let stops, let path):
                guard let last = stops.last else { continue }
                let m = append(path)
                rides.append(Stretch(from: at, to: length, value: line))
                steps.append(Step(sign: .ride(mode: line.mode), text: line.sign + (headsign.isEmpty ? "" : " towards " + headsign),
                                  at: at, meters: m,
                                  // With the wait before it
                                  seconds: last.time.timeIntervalSince(clock), ride: Ride(line: line, headsign: headsign, stops: stops, along: path, later: later[i] ?? [])))
                clock = last.time
            }
        }
        steps.append(Step(sign: .arrive, text: "Arrive at " + name, at: length, meters: 0, seconds: 0))
        self.init(mode: .transit, path: Path(points), seconds: journey.duration, steps: steps)
        self.rides = rides
        leave = journey.leave
        arrive = journey.arrive
    }
}
