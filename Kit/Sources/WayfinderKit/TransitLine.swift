import CNigiri
import Foundation

/// A line of public transport with its stops. A metro's, a tram's or a train's is one of the map's railways or from the
/// timetable. A bus's is always from the timetable.
public struct TransitLine: Hashable, Sendable, Identifiable {
    public struct Stop: Hashable, Sendable {
        public var name: String
        public var coordinate: Coordinate
        /// The other lines that stop there, if the map knows.
        public var changes: [Journey.Line] = []
        /// The station's ID in OpenStreetMap, if the map knows.
        public var place: String?
    }

    /// The stops on the way to one of its ends.
    public struct Way: Hashable, Sendable {
        public var stops: [Stop]
        /// Empty when the line has only one track for all its ways.
        public var path: [Coordinate] = []
        public var to: String { stops.last?.name ?? "" }
    }

    public var id: String
    public var line: Journey.Line
    /// Who runs it.
    public var network: String?
    public var ways: [Way]
    /// The track of all its ways. Empty when each has its own.
    public var track: [[Coordinate]] = []

    /// "Metro A", "Bus 64"
    public var title: String {
        guard !line.ref.isEmpty else { return line.name }
        let sign = line.sign
        // "Metromare" says it already
        if sign.count > 6 { return line.name.isEmpty ? sign : line.name }
        return switch line.mode {
        case "subway": "Metro \(sign)"
        case "tram": "Tram \(sign)"
        case "train": "Train \(sign)"
        case "ferry": "Ferry \(sign)"
        case "funicular", "cable": sign
        default: "Bus \(sign)"
        }
    }

    /// What to draw for one of its ways.
    public func path(of way: Int) -> [[Coordinate]] {
        guard ways.indices.contains(way), !ways[way].path.isEmpty else { return track }
        return [ways[way].path]
    }

    /// The way to an end, as a timetable or a sign calls it. Otherwise the first one that stops close to a point.
    public func way(to end: String?, at c: Coordinate?) -> Int {
        let off = ways.map { way in c.map { c in way.stops.dropLast().map { $0.coordinate.distance(to: c) }.min() ?? .infinity } ?? 0 }
        let near = ways.indices.filter { off[$0] < (off.min() ?? 0) + 50 }
        let words = end.map { end in near.map { ways[$0].to == end ? 100 : Self.sharedWords(ways[$0].to, end) } } ?? []
        if let most = words.max(), most > 0, let i = words.firstIndex(of: most) { return near[i] }
        return near.first ?? 0
    }

    /// How many words two names of a stop have in common: "Termini (MA-MB-FS)" and "Roma Termini" have one.
    static func sharedWords(_ a: String, _ b: String) -> Int {
        func words(_ s: String) -> Set<String> {
            Set(s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).split { !$0.isLetter }.filter { $0.count > 2 }.map(String.init))
        }
        return words(a).intersection(words(b)).count
    }
}

/// One area's railways.sqlite: its metro, tram and train lines. RailwaySearch asks it, together with the other maps.
public final class RailwayIndex: Sendable {
    private let db: Database

    public init(file: URL) throws {
        db = try Database(readOnly: file)
        _ = try db.rows("SELECT id FROM line LIMIT 1") { $0.text(0) }
    }

    private struct Stored: Decodable {
        var ref, mode, color: String
        var network: String?
        /// Only where its sign leaves something out.
        var name: String?
        var line: [String]
        /// For each way, its stops: the station, the latitude and the longitude.
        var ways: [[[Double]]]
    }

    struct Station {
        var id: String
        var name: String
        var coordinate: Coordinate
        var lines: [String]
    }

    private func stations(_ condition: String, _ values: [Database.Value] = []) -> [(n: Int, station: Station)] {
        (try? db.rows("SELECT n,id,name,lat,lon,lines FROM station WHERE " + condition, values) { r in
            (r.int(0), Station(id: r.text(1), name: r.text(2), coordinate: Coordinate(lat: r.double(3), lon: r.double(4)),
                               lines: (try? JSONDecoder().decode([String].self, from: Data(r.text(5).utf8))) ?? []))
        }) ?? []
    }

    /// The signs of some lines, by their IDs.
    private func signs(_ ids: Set<String>) -> [String: Journey.Line] {
        let all = (try? db.rows("SELECT id,ref,mode,color FROM line") { ($0.text(0), Journey.Line(ref: $0.text(1), name: $0.text(1), mode: $0.text(2), color: $0.text(3))) }) ?? []
        return Dictionary(all.filter { ids.contains($0.0) }, uniquingKeysWith: { a, _ in a })
    }

    public func line(_ id: String) -> TransitLine? {
        guard let text = (try? db.rows("SELECT data FROM line WHERE id=?", [.text(id)]) { $0.text(0) })?.first,
              let stored = try? JSONDecoder().decode(Stored.self, from: Data(text.utf8)) else { return nil }
        let wanted = Set(stored.ways.joined().compactMap { $0.first.map { Int($0) } })
        let stations = Dictionary(stations("n IN (\(wanted.sorted().map(String.init).joined(separator: ",")))").map { ($0.n, $0.station) }, uniquingKeysWith: { a, _ in a })
        let signs = signs(Set(stations.values.flatMap(\.lines)))
        let ways = stored.ways.map { stops in
            TransitLine.Way(stops: stops.compactMap { s in
                guard s.count == 3, let station = stations[Int(s[0])] else { return nil }
                return TransitLine.Stop(name: station.name, coordinate: Coordinate(lat: s[1], lon: s[2]), changes: station.lines.filter { $0 != id }.compactMap { signs[$0] },
                                        place: station.id.isEmpty ? nil : station.id)
            })
        }
        // The file has each way once, and the trains also come back
        let back = ways.map { TransitLine.Way(stops: $0.stops.reversed()) }.filter { way in !ways.contains { $0.stops.first?.name == way.stops.first?.name && $0.to == way.to } }
        return TransitLine(id: id, line: Journey.Line(ref: stored.ref, name: stored.name ?? stored.ref, mode: stored.mode, color: stored.color), network: stored.network, ways: ways + back,
                           track: stored.line.map(Polyline.decode))
    }

    /// The IDs of the lines at a station: of the place itself, or of the closest one.
    func lines(at c: Coordinate, place: String, within meters: Double) -> [String] {
        if let own = stations("id=?", [.text(place)]).first { return own.station.lines }
        let b = Box(west: c.lon, south: c.lat, east: c.lon, north: c.lat).grown(byMeters: meters)
        let near = stations("lat BETWEEN ? AND ? AND lon BETWEEN ? AND ?", [.real(b.south), .real(b.north), .real(b.west), .real(b.east)]).map(\.station)
        return near.min { $0.coordinate.distance(to: c) < $1.coordinate.distance(to: c) }?.lines ?? []
    }
}

/// The railways of all offline maps at once.
public struct RailwaySearch: Sendable {
    private let maps: [RailwayIndex]

    public init(_ maps: [RailwayIndex]) { self.maps = maps }

    /// A line that crosses the edge of a map is in both, and each may have only some of its stops.
    public func line(_ id: String) -> TransitLine? {
        maps.compactMap { $0.line(id) }.max { $0.ways.map(\.stops.count).reduce(0, +) < $1.ways.map(\.stops.count).reduce(0, +) }
    }

    /// The lines at a station, such as the ones with its ID in OpenStreetMap.
    public func lines(at c: Coordinate, place: String, within meters: Double = 150) -> [TransitLine] {
        for map in maps {
            let found = map.lines(at: c, place: place, within: meters)
            if !found.isEmpty { return found.compactMap(line) }
        }
        return []
    }
}

// MARK: Lines in the timetable

extension Timetable {
    /// How often a line leaves from a stop, and when it first and last does on a day.
    public struct Service: Hashable, Sendable {
        /// Nil when it doesn't leave regularly in the next hour and a half.
        public var minutes: Int?
        public var first, last: Date
    }

    private func lines(_ r: OpaquePointer?) -> [TransitLine] {
        guard let r else { return [] }
        defer { wt_free(r) }
        var list: UnsafePointer<wt_way>?
        let count = Int(wt_way_list(r, &list))
        return UnsafeBufferPointer(start: list, count: count).map { w in
            let stops = UnsafeBufferPointer(start: wt_calls(r)?.advanced(by: Int(w.first_call)), count: Int(w.calls)).map {
                TransitLine.Stop(name: Self.tidy($0.name.string), coordinate: Coordinate(lat: $0.lat, lon: $0.lon))
            }
            let path = UnsafeBufferPointer(start: wt_points(r)?.advanced(by: Int(w.first_point)), count: Int(w.points)).map { Coordinate(lat: $0.lat, lon: $0.lon) }
            // Some operators don't say which streets it takes
            return TransitLine(id: "t\(w.id.source)-\(w.id.line)", line: Self.line(w.line, w.line_name, w.kind, w.color, w.id),
                               ways: [.init(stops: stops, path: path.count > 1 ? path : stops.map(\.coordinate))])
        }
    }

    /// A line with its usual ways, one to each of its ends. Those that leave out a few stops, or start on the way, aren't among them.
    public func line(_ key: Journey.Line.Key) -> TransitLine? {
        let all = lines(wt_ways_of(timetable, wt_line(source: key.source, line: key.line)))
        guard var line = all.first else { return nil }
        line.ways = Self.main(all.flatMap(\.ways))
        return line
    }

    /// - Parameter ways: the most usual one first.
    static func main(_ ways: [TransitLine.Way]) -> [TransitLine.Way] {
        var out: [TransitLine.Way] = []
        for way in ways where out.count < 6 {
            let names = way.stops.map(\.name)
            let isKnown = out.contains { other in
                let others = other.stops.map(\.name)
                return others.last == names.last || Set(others).isSuperset(of: names) && (others.firstIndex(of: names[0]) ?? 0) <= (others.lastIndex(of: names[names.count - 1]) ?? 0)
            }
            if !isKnown { out.append(way) }
        }
        return out
    }

    /// The lines that stop near a point, each with the way that it takes from there.
    public func lines(near c: Coordinate, within meters: Double = 40) -> [TransitLine] {
        let near = stops(around: c, within: meters, limit: 30).map(\.stop)
        guard !near.isEmpty else { return [] }
        return lines(wt_ways_at(timetable, near, Int32(near.count))).sorted { $0.line.ref.localizedStandardCompare($1.line.ref) == .orderedAscending }
    }

    /// Which of the map's railways a line is. Operators give some lines other names than people do: Rome's metro A is "MEA" in its
    /// timetable. So where no name is the same, it's the line that has nearly all of its stops.
    func railway(of line: Journey.Line, among railways: [TransitLine]) -> TransitLine? {
        guard line.mode != "bus", line.mode != "ferry", !railways.isEmpty else { return nil }
        if let named = railways.first(where: { $0.line.ref.caseInsensitiveCompare(line.ref) == .orderedSame }) { return named }
        guard let stops = line.key.flatMap(self.line)?.ways.first?.stops, stops.count > 2 else { return nil }
        let shared = railways.map { railway in
            let others = railway.ways.flatMap(\.stops)
            return stops.count { stop in others.contains { $0.coordinate.distance(to: stop.coordinate) < 300 } }
        }
        guard let most = shared.max(), Double(most) >= 0.8 * Double(stops.count) else { return nil }
        // Trains that run along a metro have fewer stops than it
        func length(_ line: TransitLine) -> Int { line.ways.map(\.stops.count).max() ?? 0 }
        let found = zip(railways, shared).filter { $0.1 == most }.map(\.0).min { length($0) < length($1) }
        // And a fast train that only stops at a few of a line's stations is another line
        return found.flatMap { 2 * stops.count >= length($0) ? $0 : nil }
    }

    /// How a line runs on one of its ways, from that way's first stop, on the day of a time. Days start at 3 in the morning, when
    /// the last trains of the night are home.
    public func service(of line: TransitLine, way: Int, at now: Date, in zone: TimeZone) -> Service? {
        guard line.ways.indices.contains(way), let from = line.ways[way].stops.first?.coordinate, let end = line.ways[way].stops.last?.coordinate else { return nil }
        // A large station's tracks can start far from each other, as in Roma Termini
        let isRailway = line.line.key == nil, reach = line.line.mode == "train" ? 600.0 : 250
        let keys = line.line.key.map { [$0] } ?? lines(near: from, within: reach).filter { railway(of: $0.line, among: [line]) != nil }.compactMap(\.line.key)
        // The timetable has a station's stops elsewhere than the map. Only where a way starts: a tram's next stop can be as close
        let starts = !isRailway ? [from] : keys.compactMap { key in
            self.line(key)?.ways.compactMap(\.stops.first?.coordinate).filter { $0.distance(to: from) < reach }.min { $0.distance(to: from) < $1.distance(to: from) }
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let start = calendar.startOfDay(for: now.addingTimeInterval(-3 * 3600)).addingTimeInterval(3 * 3600)
        var all: [Departure] = [], seen: Set<[String]> = []
        for c in Set(starts) {
            // Two lines of the timetable can start at the same stop
            all += departures(near: c, within: 40, after: start, hours: 24, limit: 10_000).filter { d in
                d.line.key.map(keys.contains) == true && seen.insert([d.line.ref, d.headsign, String(d.time.timeIntervalSince1970)]).inserted
            }
        }
        // Two operators' files can have the same trains, a minute or two apart
        let most = Dictionary(grouping: all) { $0.line.key?.source }.max { ($0.value.count, $1.key ?? 0) < ($1.value.count, $0.key ?? 0) }
        all = (most?.value ?? []).sorted { $0.time < $1.time }
        // Where a line has branches, only the trains to this end
        let own = all.filter { TransitLine.sharedWords($0.headsign, line.ways[way].to) > 0 }
        guard own.isEmpty else { return Service(own.map(\.time), now: now) }
        // Nobody knows which are this way's, unless none gets to its end: those go elsewhere, or the other way
        let goThere = Set(all.compactMap(\.line.key)).contains { key in
            self.line(key)?.ways.contains { $0.stops.dropFirst().contains { $0.coordinate.distance(to: end) < 400 } } == true
        }
        return goThere ? Service(all.map(\.time), now: now) : nil
    }

    /// The next departures of one line in one direction.
    public struct Next: Hashable, Sendable {
        public var line: Journey.Line
        /// The line's ID when it's one of the map's railways.
        public var railway: String?
        public var headsign: String
        public var times: [Date]
    }

    /// What leaves next near a point, by line and direction. The one that leaves first comes first, with up to three of its times.
    /// - Parameter railways: the lines at this station, whose names and colors people know.
    public func nextByLine(near c: Coordinate, within meters: Double, after now: Date, limit: Int, railways: [TransitLine] = []) -> [Next] {
        var out: [Next] = [], at: [[String]: Int] = [:], known: [Journey.Line: TransitLine?] = [:]
        for d in nextDepartures(near: c, within: meters, after: now, limit: 40 * limit) {
            let railway = known[d.line] ?? railway(of: d.line, among: railways)
            known[d.line] = .some(railway)
            var line = d.line
            if let sign = railway?.line { (line.ref, line.name, line.mode, line.color) = (sign.ref, sign.name, sign.mode, sign.color) }
            let key = [line.sign, line.name, line.mode, d.headsign]
            if let i = at[key] { if out[i].times.count < 3, out[i].times.last != d.time { out[i].times.append(d.time) } } else if out.count < limit {
                at[key] = out.count
                out.append(Next(line: line, railway: railway?.id, headsign: d.headsign, times: [d.time]))
            }
        }
        return out
    }
}

extension Timetable.Service {
    init?(_ times: [Date], now: Date) {
        guard let first = times.first, let last = times.last else { return nil }
        let soon = times.filter { $0 >= now && $0 < now.addingTimeInterval(90 * 60) }.prefix(8)
        let gaps = zip(soon, soon.dropFirst()).map { $1.timeIntervalSince($0) / 60 }.filter { $0 > 0 }.sorted()
        self.init(minutes: gaps.count < 2 ? nil : Int(gaps[gaps.count / 2].rounded()), first: first, last: last)
    }
}
