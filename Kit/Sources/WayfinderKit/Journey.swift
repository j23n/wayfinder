import Foundation

/// One way to get somewhere by public transport.
public struct Journey: Hashable, Sendable {
    public struct Stop: Codable, Hashable, Sendable {
        public var name: String
        public var coordinate: Coordinate
        public var time: Date
    }

    public struct Line: Codable, Hashable, Sendable {
        public var ref: String
        public var name: String
        /// bus, tram, train, subway, ferry, funicular or cable
        public var mode: String
        /// Six hex digits, or empty.
        public var color: String
        /// Runs only when someone booked it, such as a call-a-bus.
        public var isOnRequest = false
        /// What its timetable calls it. Only a departure has it.
        public var key: Key?

        /// What is on its sign. A few operators add their own number for a trip, such as "FREE1_OP1".
        public var sign: String { ref.isEmpty ? name : ref.split(separator: "_").first.map(String.init) ?? ref }

        /// The number of a line in one map's timetable, and of the operator's file that it's from.
        public struct Key: Codable, Hashable, Sendable {
            var source, line: UInt32
        }
    }

    public enum Leg: Hashable, Sendable {
        case walk(from: Coordinate, to: Coordinate, toName: String, meters: Double, seconds: Double)
        case ride(line: Line, headsign: String, stops: [Stop], path: [Coordinate])
    }

    public var leave: Date
    public var arrive: Date
    public var legs: [Leg]

    public init(leave: Date, arrive: Date, legs: [Leg]) {
        self.leave = leave
        self.arrive = arrive
        self.legs = legs
    }

    public var duration: TimeInterval { arrive.timeIntervalSince(leave) }
    public var rides: Int { legs.filter { if case .ride = $0 { true } else { false } }.count }

    /// Whether nobody would take the other one: it leaves no later, arrives no earlier and has as many rides or more.
    func beats(_ other: Journey) -> Bool {
        leave >= other.leave && arrive <= other.arrive && rides <= other.rides && (leave, arrive, rides) != (other.leave, other.arrive, other.rides)
    }

    /// The same journey with the time that its walks take along the streets, by their place among the legs.
    /// Nil when a walk between two rides takes too long for the second one.
    public func timed(walks: [Int: TimeInterval]) -> Journey? {
        var out = self
        for (i, leg) in legs.enumerated() {
            guard case .walk(let a, let b, let name, let meters, _) = leg, let seconds = walks[i] else { continue }
            out.legs[i] = .walk(from: a, to: b, toName: name, meters: meters, seconds: seconds)
        }
        var clock: Date?, walked = 0.0
        for leg in out.legs {
            switch leg {
            case .walk(_, _, _, _, let seconds): walked += seconds
            case .ride(_, _, let stops, _):
                guard let first = stops.first, let last = stops.last else { continue }
                if let clock {
                    if clock.addingTimeInterval(walked) > first.time { return nil }
                } else { out.leave = first.time.addingTimeInterval(-walked) }
                (clock, walked) = (last.time, 0)
            }
        }
        guard let clock else { return self }
        out.arrive = clock.addingTimeInterval(walked)
        return out
    }
}
