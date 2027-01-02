import CNigiri
import Foundation

/// Public transport from a place in one map to a place in another. Every map has the whole run of the lines that stop in it,
/// so a train from Rome to Florence is in both of their maps, but each city's buses are only in its own.
public struct Timetables: Sendable {
    /// Meters between two maps' points for the same stop.
    static let same = 75.0
    /// Seconds for changing from one map's line to another's.
    static let change = 120.0
    /// Hours to look ahead for the stop where the last map's line begins.
    static let hours = 24

    /// The timetable of the map that the trip starts in, then others on the way, and last that of the map that it ends in.
    let all: [Timetable]

    public init?(_ all: [Timetable]) {
        guard all.count > 1 else { return nil }
        self.all = all
    }

    /// The maps whose timetables lead from a place to another: that of the start, those on the way, and that of the end. Empty
    /// when one of the ends is in none of them, or both are in the same one.
    public static func packs(from a: Coordinate, to b: Coordinate, in packs: [Pack]) -> [Pack] {
        let all = packs.filter { $0.info.sizes["timetable"] != nil }
        guard let first = all.first(where: { $0.info.contains(a) }), let last = all.first(where: { $0.info.contains(b) }), first.id != last.id,
              !all.contains(where: { $0.info.contains(a) && $0.info.contains(b) }) else { return [] }
        var between: [Pack] = []
        for i in 1 ..< 40 {
            let p = Coordinate(lat: a.lat + (b.lat - a.lat) * Double(i) / 40, lon: a.lon + (b.lon - a.lon) * Double(i) / 40)
            if let pack = all.first(where: { $0.info.contains(p) }), ![first.id, last.id].contains(pack.id), !between.contains(where: { $0.id == pack.id }) { between.append(pack) }
        }
        return [first] + between + [last]
    }

    /// The countries between two places, in the order of a trip.
    /// - Parameter regions: all that are known, with a map or without.
    public static func countries(from a: Coordinate, to b: Coordinate, in regions: [PackInfo]) -> [String] {
        (0 ... 60).reduce(into: []) { all, i in
            let p = Coordinate(lat: a.lat + (b.lat - a.lat) * Double(i) / 60, lon: a.lon + (b.lon - a.lon) * Double(i) / 60)
            if let country = regions.first(where: { $0.contains(p) })?.country, !all.contains(country) { all.append(country) }
        }
    }

    /// - Parameters:
    ///   - packs: the maps from `packs(from:to:in:)`.
    ///   - networks: countries' trains, for when no single one goes from the first map to the last.
    public init?(_ packs: [Pack], networks: [Network] = [], from a: Coordinate, to b: Coordinate) {
        guard let last = packs.last?.timetable, packs.count > 1 else { return nil }
        // A journey goes through them one after another
        let countries = Self.countries(from: a, to: b, in: packs.map(\.info) + networks.flatMap { $0.info.regions ?? [] })
        let trains = networks.compactMap { n in countries.firstIndex(of: n.info.country).map { (at: $0, timetable: n.timetable) } }
        self.init(packs.dropLast().compactMap(\.timetable) + trains.sorted { $0.at < $1.at }.compactMap(\.timetable) + [last])
    }

    /// The next journeys that leave at a time or later, the first to arrive first. They are those of the next day in the week
    /// after it when none leaves within a day.
    /// - Parameters:
    ///   - walks: how long walks take in the first map.
    ///   - walksThere: the same in the last map.
    public func nextJourneys(from a: Coordinate, to b: Coordinate, leaving: Date, wanted: Int = 5, walks: Timetable.Walks = Timetable.estimate,
                             walksThere: Timetable.Walks = Timetable.estimate) -> [Journey] {
        let starts = all[0].stopsToWalkTo(a), ends = all[all.count - 1].stopsToWalkTo(b)
        guard !starts.isEmpty, !ends.isEmpty else { return [] }
        func near(_ stops: [wt_place], _ times: [TimeInterval?]) -> [Walk] { zip(stops, times).compactMap { s, t in t.map { Walk(stop: s, seconds: $0) } } }
        let from = near(starts, walks(a, starts.map(\.coordinate), false)), to = near(ends, walksThere(b, ends.map(\.coordinate), true))
        var found: [Journey] = []
        for day in all[0].searches(from: leaving) where found.isEmpty && !Task.isCancelled {
            var time = day
            for _ in 0 ..< wanted * 2 where found.count < wanted && time < day.addingTimeInterval(24 * 3600) && !Task.isCancelled {
                let next = journeys(through: all[...], from: a, starts: from, to: b, ends: to.map(\.minutes), leaving: time)
                // With one change less it can take until the next day. The searches after this one find what's worth taking
                let soonest = next.map(\.arrive).min() ?? time
                found = Self.best(found + next.filter { $0.arrive.timeIntervalSince(soonest) <= max(1800, soonest.timeIntervalSince(time) / 4) })
                guard let first = next.map(\.leave).min() else { break }
                time = max(first, time).addingTimeInterval(60)
            }
        }
        return found.sorted { ($0.arrive, $1.leave) < ($1.arrive, $0.leave) }
    }

    /// Without those that another one beats, and one of those that leave and arrive at the same times.
    private static func best(_ all: [Journey]) -> [Journey] {
        var seen: Set<[Date]> = []
        return all.sorted { $0.rides < $1.rides }.filter { j in !all.contains { $0.beats(j) } && seen.insert([j.leave, j.arrive]).inserted }
    }

    /// A stop that someone walks to or from.
    private struct Walk {
        var stop: wt_place
        var seconds: TimeInterval
        var minutes: wt_walk { wt_walk(stop: stop.stop, minutes: Int32((seconds / 60).rounded(.up))) }
    }

    /// The journeys that arrive first for someone who leaves at a time. Each leaves as late as it can.
    private func journeys(through maps: ArraySlice<Timetable>, from a: Coordinate, starts: [Walk], to b: Coordinate, ends: [wt_walk], leaving: Date) -> [Journey] {
        guard let last = maps.last, !starts.isEmpty, !ends.isEmpty else { return [] }
        let weeks = maps.map { $0.weeksPast(leaving) }
        let times = zip(maps, weeks).map { Int64(($0.shift(leaving, weeks: -$1).timeIntervalSince1970 / 60).rounded(.up)) * 60 }
        guard let r = wt_search_over(maps.map(\.timetable), times, Int32(maps.count), starts.map(\.minutes), Int32(starts.count), ends, Int32(ends.count),
                                     Self.same, Int32(Self.change / 60), Int32(Self.hours)) else { return [] }
        defer { wt_free(r) }
        var list: UnsafePointer<wt_journey>?
        let count = Int(wt_journeys(r, &list))
        return UnsafeBufferPointer(start: list, count: count).compactMap { j in
            let end = last.journey(j, in: r, from: a, to: b, weeks: weeks[weeks.count - 1])
            // Its first leg only says where the last map's line begins
            guard end.legs.count > 1, case .walk(_, let stop, let name, _, _) = end.legs[0], case .ride(_, _, let stops, _) = end.legs[1], let leaves = stops.first?.time,
                  let start = way(through: maps.dropLast(), from: a, starts: starts, to: stop, name: name, leaving: leaving, by: leaves) else { return nil }
            return Journey(leave: start.leave, arrive: end.arrive, legs: Self.joined(start.legs + end.legs.dropFirst()))
        }
    }

    /// The way to a stop that leaves last and is there in time, on foot or with the first of the maps that have one.
    private func way(through maps: ArraySlice<Timetable>, from a: Coordinate, starts: [Walk], to stop: Coordinate, name: String, leaving: Date, by: Date) -> Journey? {
        var best: Journey?
        if let walk = starts.filter({ $0.stop.coordinate.distance(to: stop) <= Self.same }).map(\.seconds).min() {
            let meters = a.distance(to: stop) * Timetable.detour
            best = Journey(leave: by.addingTimeInterval(-walk), arrive: by, legs: [.walk(from: a, to: stop, toName: name, meters: meters, seconds: walk)])
        }
        for n in maps.indices {
            let ends = maps[n].walks(to: stop, within: Self.same), until = by.addingTimeInterval(-Self.change)
            let found = n == maps.startIndex ? maps[n].lastJourneys(from: a, starts: starts.map(\.minutes), to: stop, ends: ends, leaving: leaving, by: until)
                : journeys(through: maps[...n], from: a, starts: starts, to: stop, ends: ends, leaving: leaving)
            if let last = found.filter({ $0.arrive <= until }).max(by: { ($0.leave, $1.rides) < ($1.leave, $0.rides) }) {
                if last.leave > best?.leave ?? .distantPast { best = last }
                break
            }
        }
        return best
    }

    /// Leaves out the walks between two maps' points for one stop, and joins a ride that goes on in the next map's timetable.
    private static func joined(_ legs: [Journey.Leg]) -> [Journey.Leg] {
        var out: [Journey.Leg] = []
        for (i, leg) in legs.enumerated() {
            if case .walk(let a, let b, let name, let meters, let seconds) = leg, i > 0, i < legs.count - 1 {
                if a.distance(to: b) <= same { continue }
                // It was the last leg in its own map, and didn't know where it goes
                if name.isEmpty, case .ride(_, _, let stops, _) = legs[i + 1], let next = stops.first {
                    out.append(.walk(from: a, to: b, toName: next.name, meters: meters, seconds: seconds))
                    continue
                }
            }
            if let last = out.last, let whole = ride(last, leg) { out[out.count - 1] = whole } else { out.append(leg) }
        }
        return seated(out)
    }

    /// Whether two timetables can mean one train: the RJX 162 is only an RJX in Switzerland's.
    private static func isSame(_ one: Journey.Line, _ other: Journey.Line) -> Bool {
        let (short, long) = one.ref.count < other.ref.count ? (one.ref, other.ref) : (other.ref, one.ref)
        guard one.mode == other.mode else { return false }
        return short == long || one.mode == "train" && !short.isEmpty && long.hasPrefix(short + " ") && long.dropFirst(short.count + 1).allSatisfy(\.isNumber)
    }

    /// Two rides as one, when the second one goes on where the first one ends.
    private static func ride(_ one: Journey.Leg, _ other: Journey.Leg) -> Journey.Leg? {
        guard case .ride(let line, let sign, let stops, let path) = other, case .ride(let before, let to, let first, let way) = one,
              isSame(line, before), sign == to, let a = first.last, let b = stops.first,
              // Two countries can have a station's point at either end of it
              a.coordinate.distance(to: b.coordinate) <= (line.mode == "train" ? 2 * same : same), (0 ... 1200).contains(b.time.timeIntervalSince(a.time)) else { return nil }
        return .ride(line: line.ref.count > before.ref.count ? line : before, headsign: to, stops: first + stops.dropFirst(), path: way + path)
    }

    /// Leaves out the changes from a train into itself, in one timetable. A bus of the same line is often another one.
    static func seated(_ legs: [Journey.Leg]) -> [Journey.Leg] {
        var out: [Journey.Leg] = []
        for leg in legs {
            if out.count > 1, case .walk = out[out.count - 1], case .ride(let line, _, _, _) = leg, line.mode == "train", !line.ref.isEmpty, let whole = ride(out[out.count - 2], leg) {
                out.removeLast(2)
                out.append(whole)
            } else { out.append(leg) }
        }
        return out
    }
}

extension Timetable {
    /// The stops at a place, and those that the timetable has walks to them from.
    func walks(to c: Coordinate, within meters: Double) -> [wt_walk] {
        var all: [UInt32: Int32] = [:]
        for stop in stops(around: c, within: meters, limit: 50) {
            var walks = [wt_walk](repeating: wt_walk(), count: 200)
            let count = Int(wt_walks_to(timetable, stop.stop, &walks, Int32(walks.count)))
            for w in walks.prefix(count) { all[w.stop] = min(w.minutes, all[w.stop] ?? .max) }
        }
        return all.map { wt_walk(stop: $0.key, minutes: $0.value) }
    }

    /// The journeys between stops that leave last after a time and arrive by another.
    func lastJourneys(from a: Coordinate, starts: [wt_walk], to b: Coordinate, ends: [wt_walk], leaving: Date, by: Date) -> [Journey] {
        let weeks = weeksPast(leaving), until = Int64(shift(by, weeks: -weeks).timeIntervalSince1970), minutes = Int32(by.timeIntervalSince(leaving) / 60)
        guard !ends.isEmpty, minutes > 0, let r = wt_search_back(timetable, starts, Int32(starts.count), ends, Int32(ends.count), until, minutes) else { return [] }
        defer { wt_free(r) }
        var list: UnsafePointer<wt_journey>?
        let count = Int(wt_journeys(r, &list))
        return UnsafeBufferPointer(start: list, count: count).map { journey($0, in: r, from: a, to: b, weeks: weeks) }
    }
}
