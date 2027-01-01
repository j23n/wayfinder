import CNigiri
import Foundation

/// One way to get somewhere by public transport.
public struct Journey: Hashable, Sendable {
    public struct Stop: Hashable, Codable, Sendable {
        public var name: String
        public var coordinate: Coordinate
        public var time: Date
    }

    public struct Line: Hashable, Codable, Sendable {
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
        public struct Key: Hashable, Codable, Sendable {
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

/// One area's timetable. The search in it is nigiri's (https://github.com/motis-project/nigiri), the engine of MOTIS.
public final class Timetable: @unchecked Sendable {
    /// Meters per second on foot, and how much longer the streets are than a straight line.
    static let pace = 1.25, detour = 1.3

    public struct Feed: Codable, Hashable, Sendable {
        public var name: String
        /// The last day it was published for, such as 2027-06-12.
        public var last: String
        /// The day until which the map repeats its last weeks, when it ended soon after the map was made.
        public var repeated: String?
        /// Whether it has so few of the area's trips that it may end without the others.
        public var isMinor: Bool?
    }

    /// How long walks take, from the first place to each of the others or, when `back`, from each of them to it.
    /// Nil where there is no way.
    public typealias Walks = (_ place: Coordinate, _ others: [Coordinate], _ back: Bool) -> [TimeInterval?]

    public let feeds: [Feed]
    /// The first day that it has trips for, if the map says it.
    private let first: Date?
    private let calendar: Calendar
    /// nigiri only reads it, so every thread can.
    let timetable: OpaquePointer

    public init(folder: URL, feeds: [Feed], from: String? = nil, timezone: TimeZone) throws {
        var problem = [CChar](repeating: 0, count: 300)
        guard let t = wt_open(folder.path, &problem, Int32(problem.count)) else {
            throw Pack.Problem.damaged(String(decoding: problem.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self))
        }
        timetable = t
        self.feeds = feeds
        var c = Calendar(identifier: .gregorian)
        c.timeZone = timezone
        calendar = c
        first = from.flatMap { Self.day($0, in: c) }
    }

    deinit { wt_close(timetable) }

    // MARK: After the last day

    private var main: [Feed] {
        let main = feeds.filter { $0.isMinor != true }
        return main.isEmpty ? feeds : main
    }

    /// The last day that every important timetable was published for.
    public var last: String? { main.map(\.last).min() }

    private static func day(_ name: String, in calendar: Calendar) -> Date? {
        let p = name.split(separator: "-").compactMap { Int($0) }
        return p.count == 3 ? calendar.date(from: DateComponents(year: p[0], month: p[1], day: p[2])) : nil
    }

    private func days(from a: Date, to b: Date) -> Int { calendar.dateComponents([.day], from: a, to: calendar.startOfDay(for: b)).day ?? 0 }

    /// How many weeks to look back for a day after the first timetable in the map ends, so that every operator's lines are there.
    /// Never to before the timetable begins, where there is nothing.
    func weeksPast(_ date: Date) -> Int {
        guard let end = main.map({ $0.repeated ?? $0.last }).min().flatMap({ Self.day($0, in: calendar) }) else { return 0 }
        let weeks = max(0, (days(from: end, to: date) + 6) / 7)
        return first.map { max(0, min(weeks, days(from: $0, to: date) / 7)) } ?? weeks
    }

    /// Whether a day is after the last one that every timetable was published for, so that some of its times are those of earlier weeks.
    public func isPast(_ date: Date) -> Bool { last.flatMap { Self.day($0, in: calendar) }.map { days(from: $0, to: date) > 0 } ?? false }

    func shift(_ date: Date, weeks: Int) -> Date { calendar.date(byAdding: .day, value: weeks * 7, to: date) ?? date }

    /// Where to look for what leaves next: from a time on, and then from the start of each day in the week after it. Each
    /// is looked at for a day. They are apart because the timetable may end between them (`weeksPast`).
    func searches(from time: Date) -> [Date] {
        [time] + (1 ... 7).compactMap { calendar.date(byAdding: .day, value: $0, to: calendar.startOfDay(for: time)) }
    }

    // MARK: Journeys

    /// What walks take as far as a straight line tells.
    public static func estimate(_ place: Coordinate, _ others: [Coordinate], _: Bool) -> [TimeInterval?] {
        others.map { place.distance(to: $0) * detour / pace }
    }

    func stops(around c: Coordinate, within meters: Double, limit: Int) -> [wt_place] {
        var out = [wt_place](repeating: wt_place(), count: limit)
        let count = Int(wt_stops_near(timetable, c.lat, c.lon, meters, &out, Int32(limit)))
        return Array(out.prefix(count))
    }

    func stopsToWalkTo(_ c: Coordinate) -> [wt_place] {
        let close = stops(around: c, within: 1000, limit: 60)
        // In the country the next stop can be far. Then walk to the closest few.
        return close.count >= 3 ? close : stops(around: c, within: 5000, limit: 6)
    }

    /// Journeys that leave at a time or later, the first to arrive first. There can be many more than were `wanted`,
    /// because some may not work out once the walks between rides are timed (`Journey.timed`).
    ///
    /// Only those within a day that are faster than walking the whole way. `nextJourneys` has no such limits.
    public func journeys(from a: Coordinate, to b: Coordinate, leaving: Date, wanted: Int = 5, walks: Walks = Timetable.estimate) -> [Journey] {
        ends(from: a, to: b, walks: walks).map { search($0, leaving: leaving, wanted: wanted, foot: $0.foot) } ?? []
    }

    /// The next journeys that leave at a time or later, the first to arrive first. When none leaves within a day, they are
    /// those of the next day in the week after it that has any. When none is faster than walking, the slower ones are there.
    public func nextJourneys(from a: Coordinate, to b: Coordinate, leaving: Date, wanted: Int = 5, walks: Walks = Timetable.estimate) -> [Journey] {
        guard let ends = ends(from: a, to: b, walks: walks) else { return [] }
        if ends.foot > 0 {
            let faster = search(ends, leaving: leaving, wanted: wanted, foot: ends.foot)
            if !faster.isEmpty { return faster }
        }
        var found: [Journey] = []
        for time in searches(from: leaving) where !Task.isCancelled {
            found += search(ends, leaving: time, wanted: wanted, foot: 0)
            // One that waits for days at a stop on the way is only the best until those that leave later are known
            if found.contains(where: { $0.arrive <= time.addingTimeInterval(24 * 3600) }) { break }
        }
        var seen: Set<Journey> = []
        return found.filter { j in !found.contains { $0.beats(j) } && seen.insert(j).inserted }.sorted { ($0.arrive, $1.leave) < ($1.arrive, $0.leave) }
    }

    /// Two places, with the stops to walk to and from.
    private struct Ends {
        var a: Coordinate, b: Coordinate
        var from: [wt_walk], to: [wt_walk]
        /// The minutes for walking the whole way, or 0 when it is far.
        var foot: Int32
    }

    private func ends(from a: Coordinate, to b: Coordinate, walks: Walks) -> Ends? {
        let starts = stopsToWalkTo(a), ends = stopsToWalkTo(b)
        guard !starts.isEmpty, !ends.isEmpty else { return nil }
        func near(_ stops: [wt_place], _ times: some Sequence<TimeInterval?>) -> [wt_walk] {
            zip(stops, times).compactMap { s, t in t.map { wt_walk(stop: s.stop, minutes: Int32(($0 / 60).rounded(.up))) } }
        }
        let there = walks(a, starts.map(\.coordinate) + [b], false)
        // Walking the whole way beats a ride that is no faster, unless it is far
        let foot = there.last.flatMap { $0 }.map { $0 < 3600 ? Int32($0 / 60) : 0 } ?? 0
        return Ends(a: a, b: b, from: near(starts, there), to: near(ends, walks(b, ends.map(\.coordinate), true)), foot: max(foot, 0))
    }

    /// - Parameter foot: only journeys that take fewer minutes, or all with 0.
    private func search(_ e: Ends, leaving: Date, wanted: Int, foot: Int32) -> [Journey] {
        let weeks = weeksPast(leaving), first = Int64((shift(leaving, weeks: -weeks).timeIntervalSince1970 / 60).rounded(.up)) * 60
        guard let r = wt_search(timetable, e.from, Int32(e.from.count), e.to, Int32(e.to.count), first, first + 3600, first + 24 * 3600, Int32(wanted), foot) else { return [] }
        defer { wt_free(r) }
        var list: UnsafePointer<wt_journey>?
        let count = Int(wt_journeys(r, &list))
        let all = UnsafeBufferPointer(start: list, count: count).map { journey($0, in: r, from: e.a, to: e.b, weeks: weeks) }
        return all.sorted { ($0.arrive, $1.leave) < ($1.arrive, $0.leave) }
    }

    func journey(_ j: wt_journey, in r: OpaquePointer, from a: Coordinate, to b: Coordinate, weeks: Int) -> Journey {
        func date(_ t: Int64) -> Date { shift(Date(timeIntervalSince1970: TimeInterval(t)), weeks: weeks) }
        let legs = (0 ..< Int(j.legs)).compactMap { n -> Journey.Leg? in
            guard let l = wt_legs(r)?[Int(j.first_leg) + n] else { return nil }
            guard l.is_ride else {
                let start = n == 0 ? a : Coordinate(lat: l.from_lat, lon: l.from_lon), isLast = n == Int(j.legs) - 1
                let end = isLast ? b : Coordinate(lat: l.to_lat, lon: l.to_lon)
                return .walk(from: start, to: end, toName: isLast ? "" : Self.tidy(l.to_name.string), meters: start.distance(to: end) * Self.detour, seconds: TimeInterval(l.arrive - l.leave))
            }
            let calls = UnsafeBufferPointer(start: wt_calls(r)?.advanced(by: Int(l.first_call)), count: Int(l.calls)).enumerated().map { i, c in
                Journey.Stop(name: Self.tidy(c.name.string), coordinate: Coordinate(lat: c.lat, lon: c.lon), time: date(i == 0 ? c.leave : c.arrive))
            }
            let path = UnsafeBufferPointer(start: wt_points(r)?.advanced(by: Int(l.first_point)), count: Int(l.points)).map { Coordinate(lat: $0.lat, lon: $0.lon) }
            return .ride(line: Self.line(l.line, l.line_name, l.kind, l.color), headsign: Self.tidy(l.headsign.string), stops: calls, path: path)
        }
        // Austria's timetable has the train from Munich to Bologna as three, which end and begin in Kufstein and at the Brenner
        return Journey(leave: date(j.leave), arrive: date(j.arrive), legs: Timetables.seated(legs))
    }

    /// `from` is where the trip begins.
    public typealias Departure = (line: Journey.Line, headsign: String, time: Date, from: Coordinate)

    /// What leaves next near a point. For a stop's page. When nothing leaves within a day, it's from the next day in the
    /// week after it that has anything.
    public func nextDepartures(near c: Coordinate, within meters: Double = 60, after now: Date, limit: Int = 12) -> [Departure] {
        for time in searches(from: now) where !Task.isCancelled {
            // A train of two parts that were joined on the way is in some timetables as two, such as Munich's S1
            var seen: Set<[String]> = []
            let found = departures(near: c, within: meters, after: time, hours: 24, limit: 2 * limit).filter { seen.insert([$0.line.ref, $0.line.name, $0.headsign, String($0.time.timeIntervalSince1970)]).inserted }
            if !found.isEmpty { return Array(found.prefix(limit)) }
        }
        return []
    }

    /// What leaves near a point in the hours after a time.
    public func departures(near c: Coordinate, within meters: Double = 60, after now: Date, hours: Int64 = 3, limit: Int = 12) -> [Departure] {
        let near = stops(around: c, within: meters, limit: 30).map(\.stop), weeks = weeksPast(now)
        let from = Int64(shift(now, weeks: -weeks).timeIntervalSince1970)
        guard !near.isEmpty, let r = wt_departures(timetable, near, Int32(near.count), from, from + hours * 3600, Int32(limit)) else { return [] }
        defer { wt_free(r) }
        var list: UnsafePointer<wt_departure>?
        let count = Int(wt_departure_list(r, &list))
        return UnsafeBufferPointer(start: list, count: count).map {
            (Self.line($0.line, $0.line_name, $0.kind, $0.color, $0.id), Self.tidy($0.headsign.string), shift(Date(timeIntervalSince1970: TimeInterval($0.time)), weeks: weeks),
             Coordinate(lat: $0.from_lat, lon: $0.from_lon))
        }
    }

    /// When a ride's line goes on to the same place from the stop where the ride starts, after it.
    public func later(than ride: Ride, hours: Int64 = 3, limit: Int = 3) -> [Date] {
        guard let first = ride.stops.first else { return [] }
        let all = departures(near: first.coordinate, within: 40, after: first.time.addingTimeInterval(60), hours: hours, limit: 400)
        return all.filter { $0.line.sign == ride.line.sign && $0.line.mode == ride.line.mode && $0.headsign == ride.headsign }.map(\.time)
            .reduce(into: []) { times, time in if times.count < limit, times.last != time { times.append(time) } }
    }

    // MARK: Words

    static func line(_ ref: wt_text, _ name: wt_text, _ kind: Int32, _ color: Int32, _ id: wt_line? = nil) -> Journey.Line {
        // nigiri's classes of vehicles (clasz in types.h)
        let mode = switch kind {
        case 1, 2, 4, 6, 7: "train"
        case 8: "subway"
        case 9, 15: "tram"  // 15 is anything on rails that fits nowhere else, such as Bologna's Marconi Express
        case 11: "ferry"
        case 13: "funicular"
        case 14: "cable"
        default: "bus"
        }
        // White and black are what operators write when they mean none
        return Journey.Line(ref: ref.string, name: tidy(name.string), mode: mode, color: color > 0 && color != 0xFFFFFF ? String(format: "%06X", color) : "", isOnRequest: kind == 12,
                            key: id.map { Journey.Line.Key(source: $0.source, line: $0.line) })
    }

    /// Operators shout. "VIA MARCONI" reads better as "Via Marconi", and "NAZIONALE/TORINO" as "Nazionale/Torino". In Saxony they
    /// write "Bad Elster|Wagenhalle". What is in brackets, such as "(MA-MB-FS)", is short for something and stays.
    static func tidy(_ written: String) -> String {
        let name = written.split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: ", ")
        let letters = name.filter(\.isLetter)
        guard !letters.isEmpty, Double(letters.filter(\.isUppercase).count) > 0.8 * Double(letters.count) else { return name }
        return name.split(separator: " ").map { w in w.count < 2 || w.hasPrefix("(") || w.contains(where: \.isNumber) ? String(w) : w.split(separator: "/", omittingEmptySubsequences: false).map { $0.prefix(1) + $0.dropFirst().lowercased() }.joined(separator: "/") }.joined(separator: " ")
    }
}

extension wt_text {
    var string: String { bytes.map { String(decoding: UnsafeRawBufferPointer(start: $0, count: Int(count)), as: UTF8.self) } ?? "" }
}

extension wt_place {
    var coordinate: Coordinate { Coordinate(lat: lat, lon: lon) }
}
