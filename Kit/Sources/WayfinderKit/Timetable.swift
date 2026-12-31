import Foundation

/// One way to get somewhere by public transport.
public struct Journey: Hashable, Sendable {
    public struct Stop: Hashable, Sendable {
        public var name: String
        public var coordinate: Coordinate
        public var time: Date
    }

    public struct Line: Hashable, Sendable {
        public var ref: String
        public var name: String
        /// bus, tram, train, subway, ferry, funicular or cable
        public var mode: String
        /// Six hex digits, or empty.
        public var color: String
    }

    public enum Leg: Hashable, Sendable {
        case walk(from: Coordinate, to: Coordinate, toName: String, meters: Double, seconds: Double)
        case ride(line: Line, headsign: String, stops: [Stop], path: [Coordinate])
    }

    public var leave: Date
    public var arrive: Date
    public var legs: [Leg]

    public var duration: TimeInterval { arrive.timeIntervalSince(leave) }
    public var rides: Int { legs.filter { if case .ride = $0 { true } else { false } }.count }
    public var walking: Double { legs.reduce(0) { if case .walk(_, _, _, let m, _) = $1 { $0 + m } else { $0 } } }
}

extension Journey {
    /// The same journey with the time that its walks really take, by their place among the legs. The search only knows
    /// about how far apart two stops are. Nil when a ride can't be reached any more: then `late` has by how much.
    public func timed(walks: [Int: TimeInterval], notBefore now: Date, late: inout TimeInterval) -> Journey? {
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
                } else {
                    out.leave = first.time.addingTimeInterval(-walked)
                    // Half a minute is nothing to miss a bus for
                    let missed = now.timeIntervalSince(out.leave)
                    if missed > 30 {
                        late = max(late, missed)
                        return nil
                    }
                }
                (clock, walked) = (last.time, 0)
            }
        }
        guard let clock else { return self }
        out.arrive = clock.addingTimeInterval(walked)
        return out
    }
}

/// One area's timetable, and the journey search in it.
///
/// The search is RAPTOR (Delling, Pajor and Werneck, 2012): round by round, it finds the earliest arrival at every
/// stop with one more ride. That fits a phone well, since it needs no preparation and reads the trips in order.
public final class Timetable: @unchecked Sendable {
    /// Meters per second on foot, and how much longer the streets are than a straight line.
    static let pace = 1.25, detour = 1.3
    private static let change: Int32 = 60

    private struct Pattern {
        var line: Int32
        var headsign: String
        var stops: [Int32]
        var flags: [UInt8]     // 1: nobody gets on, 2: nobody gets off
        var shape: String
    }

    private struct Trip {
        var service: Int32
        /// Arrival and departure at each stop, in units of two seconds.
        var times: [UInt16]
    }

    private struct Run {
        var trip: Int32
        /// Seconds to add: a trip of yesterday's service has its midnight a day earlier.
        var shift: Int32
    }

    public struct Feed: Hashable, Sendable {
        public var name: String
        /// The last day it was published for. After it, a normal week's times are shown.
        public var last: String
    }

    public let feeds: [Feed]
    private let zone: TimeZone
    private let names: [String]
    private let places: [Coordinate]
    private let lines: [Journey.Line]
    private let patterns: [Pattern]
    private let trips: [[Trip]]                         // by pattern
    private let services: [(weekdays: Int, dates: Set<String>, last: String)]
    private let walks: [[(to: Int32, meters: Int32)]]
    private let calling: [[(pattern: Int32, index: Int32)]]   // by stop
    private let lock = NSLock()
    private var cache: [String: [[Run]]] = [:]

    public init(file: URL, timezone: TimeZone) throws {
        let db = try Database(readOnly: file)
        zone = timezone
        let feedRows = try db.rows("SELECT id,name,last FROM feed ORDER BY id") { ($0.int(0), Feed(name: $0.text(1), last: $0.text(2))) }
        let feedLast = Dictionary(feedRows.map { ($0.0, $0.1.last) }, uniquingKeysWith: { a, _ in a })
        feeds = feedRows.map(\.1)
        let stops = try db.rows("SELECT name,lat,lon FROM stop ORDER BY id") { ($0.text(0), Coordinate(lat: $0.double(1), lon: $0.double(2))) }
        names = stops.map(\.0)
        places = stops.map(\.1)
        lines = try db.rows("SELECT ref,name,mode,color FROM line ORDER BY id") { Journey.Line(ref: $0.text(0), name: $0.text(1), mode: $0.text(2), color: $0.text(3)) }
        services = try db.rows("SELECT weekdays,dates,feed FROM service ORDER BY id") {
            ($0.int(0), Set($0.text(1).split(separator: " ").map(String.init)), feedLast[$0.int(2)] ?? "")
        }
        patterns = try db.rows("SELECT line,headsign,stops,shape FROM pattern ORDER BY id") { r in
            let b = r.bytes(2)
            var ids: [Int32] = [], flags: [UInt8] = []
            for i in stride(from: 0, to: b.count - 4, by: 5) {
                ids.append(Int32(b[i]) | Int32(b[i + 1]) << 8 | Int32(b[i + 2]) << 16 | Int32(b[i + 3]) << 24)
                flags.append(b[i + 4])
            }
            return Pattern(line: Int32(r.int(0) - 1), headsign: r.text(1), stops: ids.map { $0 - 1 }, flags: flags, shape: r.text(3))
        }
        var all = [[Trip]](repeating: [], count: patterns.count)
        _ = try db.rows("SELECT pattern,service,times FROM trip") { r in
            let b = r.bytes(2)
            let times = stride(from: 0, to: b.count - 1, by: 2).map { UInt16(b[$0]) | UInt16(b[$0 + 1]) << 8 }
            all[r.int(0) - 1].append(Trip(service: Int32(r.int(1) - 1), times: times))
        }
        trips = all
        var near = [[(to: Int32, meters: Int32)]](repeating: [], count: stops.count)
        _ = try db.rows("SELECT a,b,meters FROM walk") { near[$0.int(0) - 1].append((Int32($0.int(1) - 1), Int32($0.int(2)))) }
        walks = near
        var at = [[(pattern: Int32, index: Int32)]](repeating: [], count: stops.count)
        for (p, pattern) in patterns.enumerated() { for (i, s) in pattern.stops.enumerated() { at[Int(s)].append((Int32(p), Int32(i))) } }
        calling = at
    }

    private var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = zone
        return c
    }

    /// Whether a day is after everything a timetable was published for, so that its times are a normal week's.
    public func isPast(_ date: Date) -> Bool {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        let day = String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
        return feeds.contains { $0.last < day }
    }

    /// The trips that run on a day, with last night's and the next morning's, by pattern and in order.
    private func runs(on midnight: Date) -> [[Run]] {
        let c = calendar.dateComponents([.year, .month, .day], from: midnight)
        let key = String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
        lock.lock()
        defer { lock.unlock() }
        if let known = cache[key] { return known }
        var out = [[Run]](repeating: [], count: patterns.count)
        for offset in -1 ... 1 {
            guard let day = calendar.date(byAdding: .day, value: offset, to: midnight) else { continue }
            let p = calendar.dateComponents([.year, .month, .day, .weekday], from: day)
            let long = String(format: "%04d-%02d-%02d", p.year ?? 0, p.month ?? 0, p.day ?? 0)
            let short = String(format: "%02d%02d%02d", (p.year ?? 0) % 100, p.month ?? 0, p.day ?? 0)
            let bit = 1 << (((p.weekday ?? 2) + 5) % 7)
            let active = services.map { $0.last >= long ? $0.dates.contains(short) : $0.weekdays & bit != 0 }
            let shift = Int32(offset * 86400)
            for (i, list) in trips.enumerated() {
                for (j, t) in list.enumerated() where active[Int(t.service)] {
                    if offset < 0, Int(t.times.last ?? 0) * 2 < 86400 { continue }
                    if offset > 0, Int(t.times.first ?? 0) * 2 > 6 * 3600 { continue }
                    out[i].append(Run(trip: Int32(j), shift: shift))
                }
            }
        }
        for i in out.indices {
            out[i].sort { Int32(trips[i][Int($0.trip)].times[1]) * 2 + $0.shift < Int32(trips[i][Int($1.trip)].times[1]) * 2 + $1.shift }
        }
        if cache.count > 3 { cache.removeAll() }
        cache[key] = out
        return out
    }

    private func stops(around c: Coordinate) -> [(stop: Int, meters: Double)] {
        let all = places.enumerated().map { (stop: $0.offset, meters: $0.element.distance(to: c) * Self.detour) }.sorted { $0.meters < $1.meters }
        let close = all.prefix { $0.meters < 1300 }
        // In the country the next stop can be far. Then walk to the closest few.
        return Array(close.count >= 3 ? close.prefix(60) : all.prefix { $0.meters < 5000 }.prefix(6))
    }

    /// Up to so many journeys that leave at a time or later, by arrival.
    public func journeys(from a: Coordinate, to b: Coordinate, leaving: Date, limit: Int = 4) -> [Journey] {
        let access = stops(around: a), egress = stops(around: b)
        guard !access.isEmpty, !egress.isEmpty else { return [] }
        let midnight = calendar.startOfDay(for: leaving)
        let runs = runs(on: midnight)
        var found: [Journey] = []
        var time = Int32(leaving.timeIntervalSince(midnight))
        let end = time + 5 * 3600
        for _ in 0 ..< 8 where found.count < limit && time < end {
            let round = search(from: a, access, to: b, egress, at: time, midnight: midnight, runs)
            guard !round.isEmpty else { break }
            for j in round where !found.contains(where: { $0.arrive <= j.arrive && $0.leave >= j.leave && $0.rides <= j.rides }) { found.append(j) }
            guard let next = round.map(\.leave).min() else { break }
            time = Int32(next.timeIntervalSince(midnight)) + 60
        }
        // Walking the whole way beats a ride that is no faster
        let foot = a.distance(to: b) * Self.detour / Self.pace
        let worth = found.filter { j in j.duration < foot || foot > 3600 }
        return Array(worth.filter { j in !worth.contains { $0 != j && $0.arrive <= j.arrive && $0.leave >= j.leave && $0.rides <= j.rides && ($0.arrive, $0.rides) != (j.arrive, j.rides) } }
            .sorted { ($0.arrive, $0.rides) < ($1.arrive, $1.rides) }.prefix(limit))
    }

    private enum Step {
        case start(meters: Double)
        case walk(from: Int32, meters: Int32)
        case ride(pattern: Int32, run: Int32, on: Int32, off: Int32)
    }

    private func search(from a: Coordinate, _ access: [(stop: Int, meters: Double)], to b: Coordinate, _ egress: [(stop: Int, meters: Double)],
                        at time: Int32, midnight: Date, _ runs: [[Run]]) -> [Journey] {
        let never = Int32.max, count = places.count, rounds = 4
        var best = [Int32](repeating: never, count: count)
        var arrival = [[Int32]](repeating: best, count: rounds + 1)
        var steps = [[Step?]](repeating: [Step?](repeating: nil, count: count), count: rounds + 1)
        // Reached by a ride in this round, and not by the walk after it: two walks in a row are never needed
        var marked: Set<Int> = []
        for (s, m) in access {
            let t = time + Int32(m / Self.pace)
            arrival[0][s] = t
            best[s] = t
            steps[0][s] = .start(meters: m)
            marked.insert(s)
        }
        var out: [Journey] = [], bestEnd = never
        for k in 1 ... rounds {
            arrival[k] = arrival[k - 1]
            var queue: [Int32: Int32] = [:]
            for s in marked { for c in calling[s] { queue[c.pattern] = min(queue[c.pattern] ?? .max, c.index) } }
            marked.removeAll()
            var rode: [Int] = []
            for (p, first) in queue {
                let pattern = patterns[Int(p)], list = runs[Int(p)], all = trips[Int(p)]
                guard !list.isEmpty else { continue }
                var current: (run: Int, on: Int)?
                for i in Int(first) ..< pattern.stops.count {
                    let s = Int(pattern.stops[i])
                    if let c = current, pattern.flags[i] & 2 == 0 {
                        let r = list[c.run], t = Int32(all[Int(r.trip)].times[i * 2]) * 2 + r.shift
                        if t < min(best[s], bestEnd) {
                            arrival[k][s] = t
                            best[s] = t
                            steps[k][s] = .ride(pattern: p, run: Int32(c.run), on: Int32(c.on), off: Int32(i))
                            rode.append(s)
                        }
                    }
                    let ready = arrival[k - 1][s]
                    guard ready < never, pattern.flags[i] & 1 == 0, i < pattern.stops.count - 1 else { continue }
                    let earliest = k == 1 ? ready : ready + Self.change
                    func departure(_ n: Int) -> Int32 { Int32(all[Int(list[n].trip)].times[i * 2 + 1]) * 2 + list[n].shift }
                    if let c = current, departure(c.run) <= earliest { continue }
                    var pick: Int?
                    for n in list.indices { let d = departure(n); if d >= earliest, pick == nil || d < departure(pick!) { pick = n } }
                    if let pick, current == nil || departure(pick) < departure(current!.run) { current = (pick, i) }
                }
            }
            marked = Set(rode)
            for s in Set(rode) {
                let t = arrival[k][s]
                for w in walks[s] {
                    let there = t + Int32(Double(w.meters) / Self.pace)
                    if there < best[Int(w.to)] {
                        arrival[k][Int(w.to)] = there
                        best[Int(w.to)] = there
                        steps[k][Int(w.to)] = .walk(from: Int32(s), meters: w.meters)
                        marked.insert(Int(w.to))
                    }
                }
            }
            // The end is reached on foot from a stop that a ride came to
            var goal: (stop: Int, at: Int32, meters: Double)?
            for (s, m) in egress {
                guard case .ride? = steps[k][s] else { continue }
                let t = arrival[k][s] + Int32(m / Self.pace)
                if t < bestEnd, goal == nil || t < goal!.at { goal = (s, t, m) }
            }
            if let goal {
                bestEnd = goal.at
                if let j = journey(from: a, to: b, end: goal, round: k, steps, midnight, runs) { out.append(j) }
            }
            if marked.isEmpty { break }
        }
        return out
    }

    private func journey(from a: Coordinate, to b: Coordinate, end: (stop: Int, at: Int32, meters: Double), round: Int, _ steps: [[Step?]],
                         _ midnight: Date, _ runs: [[Run]]) -> Journey? {
        func date(_ s: Int32) -> Date { midnight.addingTimeInterval(TimeInterval(s)) }
        var legs: [Journey.Leg] = [.walk(from: places[end.stop], to: b, toName: "", meters: end.meters, seconds: end.meters / Self.pace)]
        var stop = end.stop, k = round, leave: Int32 = 0
        while true {
            var step = steps[k][stop]
            while step == nil, k > 0 { k -= 1; step = steps[k][stop] }
            guard let step else { return nil }
            switch step {
            case .start(let meters):
                legs.append(.walk(from: a, to: places[stop], toName: names[stop], meters: meters, seconds: meters / Self.pace))
                guard case .ride(_, _, let stops, _)? = legs.dropLast().last else { return nil }
                leave = Int32(stops[0].time.timeIntervalSince(midnight)) - Int32(meters / Self.pace)
                return Journey(leave: date(leave), arrive: date(end.at), legs: legs.reversed())
            case .walk(let from, let meters):
                legs.append(.walk(from: places[Int(from)], to: places[stop], toName: names[stop], meters: Double(meters), seconds: Double(meters) / Self.pace))
                stop = Int(from)
            case .ride(let p, let run, let on, let off):
                let pattern = patterns[Int(p)], r = runs[Int(p)][Int(run)], times = trips[Int(p)][Int(r.trip)].times
                let stops = (Int(on) ... Int(off)).map { i in
                    Journey.Stop(name: names[Int(pattern.stops[i])], coordinate: places[Int(pattern.stops[i])],
                                 time: date(Int32(times[i * 2 + (i == Int(on) ? 1 : 0)]) * 2 + r.shift))
                }
                legs.append(.ride(line: lines[Int(pattern.line)], headsign: pattern.headsign, stops: stops, path: path(pattern, stops)))
                stop = Int(pattern.stops[Int(on)])
                k -= 1
            }
        }
    }

    /// The part of a line's drawn way between two stops, or straight from stop to stop without one.
    private func path(_ pattern: Pattern, _ stops: [Journey.Stop]) -> [Coordinate] {
        guard !pattern.shape.isEmpty, let first = stops.first, let last = stops.last else { return stops.map(\.coordinate) }
        let line = Path(Polyline.decode(pattern.shape))
        guard let a = line.nearest(to: first.coordinate), a.off < 150, let b = line.nearest(to: last.coordinate, from: a.at), b.off < 150, b.at > a.at else { return stops.map(\.coordinate) }
        return line.slice(from: a.at, to: b.at)
    }

    /// The lines that call near a point, and when each leaves next. For a stop's page.
    public func departures(near c: Coordinate, within meters: Double = 60, after now: Date, limit: Int = 12) -> [(line: Journey.Line, headsign: String, time: Date)] {
        let midnight = calendar.startOfDay(for: now), runs = runs(on: midnight), from = Int32(now.timeIntervalSince(midnight))
        var out: [(line: Journey.Line, headsign: String, time: Int32)] = []
        for s in places.indices where places[s].distance(to: c) < meters {
            for call in calling[s] {
                let p = Int(call.pattern), i = Int(call.index), pattern = patterns[p]
                guard i < pattern.stops.count - 1, pattern.flags[i] & 1 == 0 else { continue }
                for r in runs[p] {
                    let t = Int32(trips[p][Int(r.trip)].times[i * 2 + 1]) * 2 + r.shift
                    if t >= from, t < from + 3 * 3600 { out.append((lines[Int(pattern.line)], pattern.headsign, t)) }
                }
            }
        }
        return out.sorted { $0.time < $1.time }.prefix(limit).map { ($0.line, $0.headsign, midnight.addingTimeInterval(TimeInterval($0.time))) }
    }
}
