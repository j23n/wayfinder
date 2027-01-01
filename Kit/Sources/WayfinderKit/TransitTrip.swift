import Foundation

/// One bus or train on a trip: what to take, where to get on and where to get off.
public struct Ride: Hashable, Codable, Sendable {
    public var line: Journey.Line
    public var headsign: String
    public var stops: [Journey.Stop]
    /// How far along the ride each stop is, in meters.
    public var meters: [Double]
    /// When the same line goes on from the first stop after this one.
    public var later: [Date]

    /// - Parameter path: where it goes, or nothing for straight lines between the stops.
    public init(line: Journey.Line, headsign: String, stops: [Journey.Stop], along path: [Coordinate] = [], later: [Date] = []) {
        (self.line, self.headsign, self.stops, self.later) = (line, headsign, stops, later)
        let path = Path(path.count > 1 ? path : stops.map(\.coordinate))
        meters = []
        for (i, stop) in stops.enumerated() {
            let last = meters.last ?? 0
            meters.append(i == 0 ? 0 : i == stops.count - 1 ? path.length : path.nearest(to: stop.coordinate, from: last)?.at ?? last)
        }
    }

    public var start: Date { stops.first?.time ?? .distantPast }
    public var end: Date { stops.last?.time ?? .distantPast }
    /// The same line's ride at another time, a while after this one.
    func moved(by seconds: TimeInterval) -> Ride {
        guard seconds != 0 else { return self }
        var ride = self
        for i in stops.indices { ride.stops[i].time += seconds }
        ride.later = later.filter { $0 > ride.start }
        return ride
    }

    /// How many stops after the one to get on at it is until the one to get off at.
    public var count: Int { max(0, stops.count - 1) }

    /// The next departures of its line for someone who is at the stop at a time. One that is a minute late may still come.
    public func departures(from time: Date) -> [Date] { ([start] + later).filter { $0 > time.addingTimeInterval(-60) } }
}

/// A walk, a change, a ride or a chosen stop on a trip by public transport.
public struct TripPart: Hashable, Sendable, Identifiable {
    public enum Kind: Hashable, Sendable {
        case walk(to: String, turns: [Step])
        /// From one ride to the next in the same station.
        case change(to: Ride)
        case ride(Ride)
        /// A stop that the person chose, by its number.
        case stop(Int, name: String)
    }

    public var id: Int
    public var kind: Kind
    /// Its place among the trip's steps.
    public var step: Int
    public var start: Date
    public var end: Date
    /// Meters from the trip's start, and how long it is.
    public var at: Double
    public var meters: Double

    public var seconds: TimeInterval { end.timeIntervalSince(start) }
    public var ride: Ride? { if case .ride(let ride) = kind { ride } else { nil } }
}

extension Trip {
    static let walkTo = "Walk to "
    /// Meters between two rides that are no walk worth a mention, even when the stops' names differ.
    private static let changing = 80.0

    /// Whether a walk between two rides stays in one station. Between two bus stops with the same name can be a few streets.
    func isChange(_ i: Int) -> Bool {
        guard i > 0, steps.indices.contains(i + 1), steps[i].ride == nil, let before = steps[i - 1].ride, let next = steps[i + 1].ride else { return false }
        if steps[i].meters < Self.changing { return true }
        let isUnderground = [before, next].allSatisfy { ["subway", "train"].contains($0.line.mode) }
        return before.stops.last?.name == next.stops.first?.name && (isUnderground || steps[i].meters < 200)
    }

    /// What someone does one after another on a trip by public transport, each with its times. Empty for other trips.
    public var parts: [TripPart] {
        guard mode == .transit, var clock = leave else { return [] }
        var out: [TripPart] = []
        func add(_ kind: TripPart.Kind, _ i: Int, _ step: Step, from start: Date, to end: Date, meters: Double? = nil) {
            out.append(TripPart(id: out.count, kind: kind, step: i, start: start, end: end, at: step.at, meters: meters ?? step.meters))
            clock = end
        }
        for (i, step) in steps.enumerated() {
            let before = i > 0 ? steps[i - 1].ride : nil
            if let ride = step.ride {
                if before != nil { add(.change(to: ride), i, step, from: clock, to: clock, meters: 0) }
                add(.ride(ride), i, step, from: ride.start, to: ride.end)
            } else if case .stop(let n) = step.sign {
                add(.stop(n, name: step.text), i, step, from: clock, to: clock.addingTimeInterval(step.seconds))
            } else if step.sign != .arrive {
                let next = steps.indices.contains(i + 1) ? steps[i + 1].ride : nil, end = clock.addingTimeInterval(step.seconds)
                if let next, isChange(i) { add(.change(to: next), i, step, from: clock, to: end) } else {
                    add(.walk(to: step.text.hasPrefix(Self.walkTo) ? String(step.text.dropFirst(Self.walkTo.count)) : step.text, turns: step.turns), i, step, from: clock, to: end)
                }
            }
        }
        return out
    }

    /// How long it takes. Where its times are known, it's what someone works out from them.
    public var shownSeconds: TimeInterval { leave.flatMap { a in arrive.map { Units.seconds(from: a, to: $0) } } ?? seconds }

    /// How many meters of the trip are on foot.
    public var onFoot: Double { steps.reduce(0) { $0 + ($1.ride == nil ? $1.meters : 0) } }

    // MARK: Ways

    /// A trip in a few words: its rides, and the walks that matter.
    public enum Chip: Hashable, Sendable {
        case walk(TimeInterval)
        case ride(Journey.Line)
    }

    /// Without changes and the short walks between two rides.
    public var chips: [Chip] {
        let parts = parts
        return parts.compactMap { part in
            switch part.kind {
            case .ride(let ride): .ride(ride.line)
            case .walk where part.id == 0 || part.id == parts.count - 1 || part.seconds >= 300: .walk(part.seconds)
            case .walk, .change, .stop: nil
            }
        }
    }

    /// The trips that take the same lines, as their places in a list. Each way's first trip is the one that leaves first.
    public static func ways(of trips: [Trip]) -> [[Int]] {
        var ways: [[Int]] = []
        for (i, trip) in trips.enumerated() {
            if let n = ways.firstIndex(where: { trips[$0[0]].takesTheSameLines(as: trip) }) { ways[n].append(i) } else { ways.append([i]) }
        }
        return ways.map { $0.sorted { trips[$0].leave ?? .distantPast < trips[$1].leave ?? .distantPast } }
    }

    public func takesTheSameLines(as other: Trip) -> Bool {
        func lines(_ trip: Trip) -> [[String]] { trip.rides.map { [$0.value.mode, $0.value.sign] } }
        return lines(self) == lines(other)
    }

    /// How wide each part of a strip is: as its share says, but at least so wide. All of them together are `width`.
    public static func widths(_ shares: [Double], least: [Double], in width: Double) -> [Double] {
        let all = least.reduce(0, +)
        guard all < width else { return least.map { all > 0 ? $0 * width / all : 0 } }
        var fixed: Set<Int> = []
        while true {
            let free = shares.indices.filter { !fixed.contains($0) }, share = free.reduce(0) { $0 + shares[$1] }
            let unit = share > 0 ? (width - fixed.reduce(0) { $0 + least[$1] }) / share : 0
            let narrow = free.filter { shares[$0] * unit < least[$0] }
            if narrow.isEmpty { return shares.indices.map { fixed.contains($0) ? least[$0] : shares[$0] * unit } }
            fixed.formUnion(narrow)
        }
    }

    // MARK: The timetable

    /// Where the timetable has someone at a time, in meters from the start.
    public func meters(at time: Date) -> Double {
        let parts = parts
        for part in parts where time < part.end {
            guard time > part.start else { return part.at }
            guard let ride = part.ride else { return part.at + part.meters * time.timeIntervalSince(part.start) / part.seconds }
            let i = max(1, ride.stops.firstIndex { $0.time > time } ?? ride.count), a = ride.stops[i - 1].time, b = ride.stops[i].time
            return part.at + ride.meters[i - 1] + (ride.meters[i] - ride.meters[i - 1]) * time.timeIntervalSince(a) / max(1, b.timeIntervalSince(a))
        }
        return path.length
    }

    /// When the timetable has someone at a place on the trip. Where they wait, it's when they leave.
    public func time(at meters: Double) -> Date {
        let parts = parts
        guard let part = parts.last(where: { $0.at <= meters + 0.01 && $0.meters > 0 }) else { return leave ?? .distantPast }
        guard let ride = part.ride else { return part.start.addingTimeInterval(part.seconds * min(1, max(0, meters - part.at) / part.meters)) }
        let along = meters - part.at, i = ride.meters.firstIndex { $0 > along } ?? ride.count
        guard i > 0 else { return ride.start }
        let a = ride.stops[i - 1].time, length = ride.meters[i] - ride.meters[i - 1]
        return a.addingTimeInterval(length > 0 ? ride.stops[i].time.timeIntervalSince(a) * min(1, max(0, along - ride.meters[i - 1]) / length) : 0)
    }
}

/// What someone on a trip by public transport does at the moment.
public enum TransitMoment: Hashable, Sendable {
    /// Walks somewhere. After the last turn, `turn` is nil and the meters are those to the place.
    case walk(to: String, turn: Step?, meters: Double, then: Ride?)
    /// Changes to another ride in the same station, for so many seconds.
    case change(to: Ride, seconds: TimeInterval)
    /// Is at the stop.
    case wait(Ride)
    /// Has to pass more stops before the one to get off at.
    case ride(Ride, stops: Int, next: Journey.Stop)
    case getOff(Ride, then: TripPart?)
}
