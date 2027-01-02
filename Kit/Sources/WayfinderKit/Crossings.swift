import Foundation

/// A point where a road goes from one map into the next. pipeline/crossings.py finds them.
public struct Crossing: Codable, Hashable, Sendable {
    public enum Way: Int, Sendable { case both, out, `in` }

    /// The ID of the map behind the border.
    public var map: String
    /// Its place in crossings.py's list of roads, from motorways on.
    public var road: Int
    /// Which way cars go there.
    public var way: Way
    public var coordinate: Coordinate

    public init(map: String, road: Int, way: Way, coordinate: Coordinate) { (self.map, self.road, self.way, self.coordinate) = (map, road, way, coordinate) }

    public init(from decoder: Decoder) throws {
        var values = try decoder.unkeyedContainer()
        map = try values.decode(String.self)
        road = try values.decode(Int.self)
        way = try Way(rawValue: values.decode(Int.self)) ?? .both
        coordinate = try Coordinate(lat: values.decode(Double.self), lon: values.decode(Double.self))
    }

    public func encode(to encoder: Encoder) throws {
        var values = encoder.unkeyedContainer()
        try values.encode(map)
        try values.encode(road)
        try values.encode(way.rawValue)
        try values.encode(coordinate.lat)
        try values.encode(coordinate.lon)
    }

    static let ferry = 12

    /// Whether it's in the manifests, with its minutes, and in a country's network (`Network`).
    var isMain: Bool { road <= 2 || road == Self.ferry }

    /// Whether someone may go along such a road.
    func allows(_ mode: TravelMode) -> Bool {
        switch mode {
        case .car: road <= 8 || road == Self.ferry
        case .bike: road > 0
        case .walk, .transit: road > 1
        }
    }
}

/// The main roads' crossings in a map's manifest, with how long a car takes from each to each other one. So the app can plan a
/// drive through maps that it doesn't have.
public struct Crossings: Codable, Hashable, Sendable {
    public var points: [Crossing]
    /// A byte for each way from a point to another, row by row. Each one above 200 is 10 minutes more, and 255 is no way.
    public var minutes: Data

    public init(points: [Crossing], minutes: Data) { (self.points, self.minutes) = (points, minutes) }

    /// Nil when there is no way.
    func seconds(from a: Int, to b: Int) -> TimeInterval? {
        let at = a * points.count + b
        guard at < minutes.count, minutes[minutes.startIndex + at] < 255 else { return nil }
        let n = Int(minutes[minutes.startIndex + at])
        return TimeInterval(n <= 200 ? n : 200 + (n - 200) * 10) * 60
    }

    /// The point for one that another build of a map, or the map behind the border, has. Two motorways can cross close to each
    /// other, so it's the closest one.
    func index(of p: Crossing, behind map: String, way: Crossing.Way) -> Int? {
        points.indices.filter { points[$0].map == map && points[$0].road == p.road && (points[$0].way == .both || points[$0].way == way) }
            .map { ($0, points[$0].coordinate.distance(to: p.coordinate)) }.filter { $0.1 < 200 }.min { $0.1 < $1.1 }?.0
    }
}

/// A way from a place in one map to a place in another, as one piece in each map.
public struct Itinerary: Hashable, Sendable {
    public struct Piece: Hashable, Sendable {
        /// The map's ID.
        public var map: String
        public var from: Coordinate
        public var to: Coordinate
        /// The ID of the country's network that leads there, because the map isn't on the device.
        public var network: String?
    }

    public var pieces: [Piece]
    public var seconds: TimeInterval

    /// The IDs of the maps that it goes through, each once. Without those that a network stands in for.
    public var maps: [String] {
        var seen: Set<String> = []
        return pieces.filter { $0.network == nil }.map(\.map).filter { seen.insert($0).inserted }
    }
}

/// Finds where a walk, a ride or a drive goes from one map into the next. Each map has its own roads, so one search can't cross
/// a border. This one knows the borders' crossings, and how long it takes from one to another.
public final class Itineraries {
    /// The seconds from each place to each other one in a map, nil where there is no way. Throws when the map can't say. The
    /// answer to `Directions.timesRequest`.
    public typealias Times = (_ map: String, _ from: [Coordinate], _ to: [Coordinate]) throws -> [[TimeInterval?]]

    private struct Gate {
        var from: String
        var to: String
        var crossing: Crossing
        /// Its place in the manifests of both maps.
        var out: Int?
        var into: Int?
        var point: Coordinate { crossing.coordinate }
    }

    /// An end of a piece: the start or the end of the trip, or a gate.
    private struct Spot: Hashable {
        /// -1 is the start, and -2 the end.
        var gate: Int
        static let start = Spot(gate: -1), end = Spot(gate: -2)
    }

    private let infos: [String: PackInfo]
    /// The maps on the device, where `times` can ask.
    private let here: Set<String>
    /// The network that has a map's main roads, by the map's ID.
    private let networks: [String: String]
    private let crossings: [String: [Crossing]]
    private let from: Coordinate
    private let to: Coordinate
    private let mode: TravelMode
    /// The seconds that a way has to beat.
    private let under: TimeInterval
    private let times: Times
    /// A ride or a walk of more than 100 km. Maps don't have the times of small roads, and in the mountains they are so much longer
    /// than any guess that the search would ask about nearly every gate. So it takes a good way instead of the best one, and fewer crossings.
    private let isLong: Bool
    private var known: [Spot: [Spot: TimeInterval]] = [:]
    private var knownEnds: [Spot: TimeInterval]?
    private lazy var gates = findGates()
    private lazy var leaving = Dictionary(grouping: gates.indices.map(Spot.init)) { gates[$0.gate].from }
    private lazy var coming = Dictionary(grouping: gates.indices.map(Spot.init)) { gates[$0.gate].to }

    /// - Parameters:
    ///   - packs: the maps on the device.
    ///   - networks: countries' main roads on the device. A long drive needs no other maps than those of its ends then.
    ///   - others: maps that could be downloaded.
    ///   - under: the seconds of a way inside one map, to see whether one through the maps around it is faster. Most of the
    ///     time none can be, and then it asks nothing.
    public convenience init(from: Coordinate, to: Coordinate, mode: TravelMode, packs: [Pack], networks: [Network] = [], others: [PackInfo] = [], under: TimeInterval = .infinity, times: @escaping Times) {
        self.init(from: from, to: to, mode: mode, here: packs.map(\.info), crossings: Dictionary(packs.map { ($0.id, $0.places.crossings()) }) { a, _ in a },
                  networks: networks.map(\.info), others: others, under: under, times: times)
    }

    init(from: Coordinate, to: Coordinate, mode: TravelMode, here: [PackInfo], crossings: [String: [Crossing]], networks: [PackInfo] = [], others: [PackInfo], under: TimeInterval = .infinity, times: @escaping Times) {
        (self.from, self.to, self.mode, self.under, self.times) = (from, to, mode, under, times)
        isLong = mode != .car && from.distance(to: to) > 100_000
        self.here = Set(here.map(\.id))
        // A network's own times come before those of the maps, which have small roads too
        let covered = networks.flatMap { n in (n.regions ?? []).map { ($0, n.id) } }
        self.networks = mode == .car ? Dictionary(covered.map { ($0.0.id, $0.1) }) { a, _ in a } : [:]
        infos = Dictionary((here + covered.map(\.0) + others).map { ($0.id, $0) }) { a, _ in a }
        var all = infos.compactMapValues { $0.crossings?.points }
        for (id, more) in crossings where !more.isEmpty { all[id] = more }
        self.crossings = all
    }

    /// The fastest way. When it needs maps that aren't on the device, and one without them is there too, that comes second.
    public func find() throws -> [Itinerary] {
        if under < .infinity, gates.isEmpty { return [] }
        guard let best = try way(onlyHere: false), best.seconds < under else { return [] }
        if best.pieces.allSatisfy({ here.contains($0.map) || $0.network != nil }) { return [best] }
        guard let own = try way(onlyHere: true) else { return [best] }
        // Nobody wants to download a map to save a minute
        return own.seconds < best.seconds * 1.05 + 120 ? [own] : [best, own]
    }

    /// The network for a piece in a map that isn't on the device. It has only the main roads.
    private func network(in map: String, from a: Spot, to b: Spot) -> String? {
        guard !here.contains(map), a != .start, b != .end, gates[a.gate].crossing.isMain, gates[b.gate].crossing.isMain else { return nil }
        return networks[map]
    }

    private func way(onlyHere: Bool) throws -> Itinerary? {
        if isLong, let way = try search(onlyHere: onlyHere, comesBack: false) { return way }
        return try search(onlyHere: onlyHere, comesBack: true)
    }

    /// - Parameter comesBack: whether the way may go into a map again that it has left.
    private func search(onlyHere: Bool, comesBack: Bool) throws -> Itinerary? {
        // A map on the device comes first, where two have a place
        func home(_ p: Coordinate) -> [String] { infos.values.filter { (!onlyHere || here.contains($0.id)) && $0.contains(p) }.sorted { (here.contains($0.id) ? 0 : 1, $0.id) < (here.contains($1.id) ? 0 : 1, $1.id) }.prefix(1).map(\.id) }
        guard let first = home(from).first, let last = home(to).first else { return nil }
        func isUsable(_ map: String, _ a: Spot, _ b: Spot) -> Bool { !onlyHere || here.contains(map) || network(in: map, from: a, to: b) != nil }
        let rest = try toEnd(first: first, last: last, isUsable)
        guard let whole = rest[.start] else { return nil }
        var best: [Spot: TimeInterval] = [.start: 0], before: [Spot: Spot] = [:], done: Set<Spot> = [], open: [Spot: TimeInterval] = [.start: whole]
        while let (spot, _) = open.min(by: { $0.value < $1.value }) {
            try Task.checkCancellation()
            open[spot] = nil
            if spot == .end { break }
            done.insert(spot)
            let map = spot == .start ? first : gates[spot.gate].to
            guard let sofar = best[spot] else { continue }
            var left: Set<String> = [], at = spot
            while !comesBack, let a = before[at] { (at, _) = (a, left.insert(a == .start ? first : gates[a.gate].to)) }
            for (next, seconds) in try ways(from: spot, in: map, last: last) where !done.contains(next) && isUsable(map, spot, next) {
                if !comesBack, next != .end, gates[next.gate].to != last, left.contains(gates[next.gate].to) { continue }
                let total = sofar + seconds
                if total < best[next] ?? .infinity, let more = rest[next] {
                    (best[next], before[next]) = (total, spot)
                    open[next] = total + more
                }
            }
        }
        guard let seconds = best[.end] else { return nil }
        var pieces: [Itinerary.Piece] = [], at = Spot.end
        while let a = before[at] {
            let map = a == .start ? first : gates[a.gate].to
            pieces.append(Itinerary.Piece(map: map, from: point(a), to: point(at), network: network(in: map, from: a, to: at)))
            at = a
        }
        return Itinerary(pieces: pieces.reversed(), seconds: seconds)
    }

    private func point(_ s: Spot) -> Coordinate { s == .start ? from : s == .end ? to : gates[s.gate].point }

    /// How long it takes at least from each gate to the end, so that the search only asks the maps about gates that can be on the
    /// best way. Asking takes most of its time.
    private func toEnd(first: String, last: String, _ isUsable: (String, Spot, Spot) -> Bool) throws -> [Spot: TimeInterval] {
        var out: [Spot: TimeInterval] = [:], open: [Spot: TimeInterval] = [.end: 0]
        while let (spot, seconds) = open.min(by: { $0.value < $1.value }) {
            try Task.checkCancellation()
            open[spot] = nil
            out[spot] = seconds
            if spot == .start { continue }
            let map = spot == .end ? last : gates[spot.gate].from
            for a in (coming[map] ?? []) + (map == first ? [.start] : []) where out[a] == nil && isUsable(map, a, spot) {
                guard let way = spot == .end ? try ends(in: last, first: first)[a] : stored(from: a, to: spot, in: map) ?? least(a, spot, in: map) else { continue }
                if seconds + way < open[a] ?? .infinity { open[a] = seconds + way }
            }
        }
        return out
    }

    private func least(_ a: Spot, _ b: Spot, in map: String) -> TimeInterval { guess(point(a), point(b)) * (here.contains(map) ? least : 1) }

    /// The part of a guess that hardly any way beats.
    private var least: Double { isLong ? 1 : 0.7 }

    /// How long a way probably takes, in a map that isn't on the device.
    private func guess(_ a: Coordinate, _ b: Coordinate) -> TimeInterval {
        let meters = a.distance(to: b) * 1.3
        return switch mode {
        case .walk, .transit: meters / 1.33
        case .bike: meters / 4.7
        case .car: min(meters, 20_000) / 11 + max(0, meters - 20_000) / 24
        }
    }

    /// The crossings that could be on the way.
    private func findGates() -> [Gate] {
        let direct = from.distance(to: to)
        let (longest, close): (Double, Double) = switch mode {
        case .walk, .transit: (direct * 1.6 + 3000, .infinity)
        case .bike: (direct * 1.5 + 8000, .infinity)
        case .car: (direct * 1.5 + 50_000, 40_000)
        }
        var found: [Gate] = []
        for (a, points) in crossings {
            for (b, all) in Dictionary(grouping: points, by: \.map) {
                // Both maps have their border's crossings. One is enough: that of a map on the device, which has the small roads too
                guard infos[b] != nil else { continue }
                let other = (crossings[b] ?? []).contains { $0.map == a }, rank = (here.contains(a) ? 0 : 1, a), otherRank = (here.contains(b) ? 0 : 1, b)
                guard !other || rank < otherRank else { continue }
                let near = all.filter { $0.allows(mode) }.compactMap { c -> (Crossing, Double)? in
                    let x = from.distance(to: c.coordinate), y = c.coordinate.distance(to: to)
                    return x + y > longest || !c.isMain && min(x, y) > close || least * (guess(from, c.coordinate) + guess(c.coordinate, to)) > under ? nil : (c, x + y)
                }.sorted { ($0.1, $0.0.road) < ($1.1, $1.0.road) }
                // Of the small roads, some that are not all in one place
                let apart = isLong ? direct / 50 : min(2000, max(100, direct / 100)), most = isLong ? 8 : 16
                var used = [near.filter { mode == .car && $0.0.isMain }.map(\.0), [], []]
                for (c, _) in near {
                    let group = mode == .car && c.isMain ? 0 : c.road <= 5 || c.road == Crossing.ferry ? 1 : 2
                    if group > 0, used[group].count < most, !used[group].contains(where: { $0.way == c.way && $0.coordinate.distance(to: c.coordinate) < apart }) { used[group].append(c) }
                }
                for c in used.joined() {
                    // Seen from the other map, the ways are the other way around
                    if mode != .car || c.way != .in {
                        found.append(Gate(from: a, to: b, crossing: c, out: infos[a]?.crossings?.index(of: c, behind: b, way: .out), into: infos[b]?.crossings?.index(of: c, behind: a, way: .in)))
                    }
                    if mode != .car || c.way != .out {
                        found.append(Gate(from: b, to: a, crossing: c, out: infos[b]?.crossings?.index(of: c, behind: a, way: .out), into: infos[a]?.crossings?.index(of: c, behind: b, way: .in)))
                    }
                }
            }
        }
        return found
    }

    /// The seconds between two gates that the manifest has. A gate is no main road's when it has none.
    private func stored(from a: Spot, to b: Spot, in map: String) -> TimeInterval?? {
        guard mode == .car, a.gate >= 0, b.gate >= 0, let i = gates[a.gate].into, let j = gates[b.gate].out, let crossings = infos[map]?.crossings else { return nil }
        return .some(crossings.seconds(from: i, to: j))
    }

    /// The seconds from a gate to each where the way may go out of the map.
    private func ways(from a: Spot, in map: String, last: String) throws -> [Spot: TimeInterval] {
        if let known = known[a] { return known }
        var out: [Spot: TimeInterval] = [:], rest: [Spot] = []
        // Nobody turns around on the border
        for b in leaving[map] ?? [] where point(b) != point(a) {
            if let way = stored(from: a, to: b, in: map) { out[b] = way } else { rest.append(b) }
        }
        if map == last { out[.end] = knownEnds?[a] }
        for (b, seconds) in zip(rest, try ask(map, [a], rest)) { out[b] = seconds }
        known[a] = out
        return out
    }

    /// The seconds to the end from each gate into its map.
    private func ends(in last: String, first: String) throws -> [Spot: TimeInterval] {
        if let knownEnds { return knownEnds }
        let all = (coming[last] ?? []) + (last == first ? [.start] : [])
        var out: [Spot: TimeInterval] = [:]
        for (a, seconds) in zip(all, try ask(last, all, [.end])) { out[a] = seconds }
        knownEnds = out
        return out
    }

    /// From one to many, or from many to one. Valhalla does many to many slower than a few of these.
    private func ask(_ map: String, _ a: [Spot], _ b: [Spot]) throws -> [TimeInterval?] {
        let pairs = a.count == 1 ? b.map { (a[0], $0) } : a.map { ($0, b[0]) }
        var out: [TimeInterval?] = pairs.map { guess(point($0), point($1)) }
        // Valhalla answers up to 400 km for cars and 200 km for the others, and 2,500 pairs
        let near = here.contains(map) ? pairs.indices.filter { point(pairs[$0].0).distance(to: point(pairs[$0].1)) < (mode == .car ? 380_000 : 190_000) } : []
        // From many to one, a car's search starts at each of the places, and all of them stay in memory together: 115 took 270 MB
        let most = mode == .car && a.count > 1 ? 25 : 2500
        for start in stride(from: 0, to: near.count, by: most) {
            let some = Array(near[start ..< min(start + most, near.count)]), places = a.count == 1 ? some.map { point(b[$0]) } : some.map { point(a[$0]) }
            guard let rows = try? a.count == 1 ? times(map, [point(a[0])], places) : times(map, places, [point(b[0])]) else { continue }
            let answer = a.count == 1 ? rows.first ?? [] : rows.map { $0.first ?? nil }
            for (i, seconds) in zip(some, answer) { out[i] = seconds }
        }
        return out
    }
}
