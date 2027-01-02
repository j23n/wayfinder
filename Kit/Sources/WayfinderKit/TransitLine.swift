import CNigiri
import Foundation

/// A line of public transport with its stops. A metro's, a tram's, a train's or a boat's is one of the map's railways or from the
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
        /// Its end, and for a circle also a stop on the way, because both directions end at the same one.
        public var toward: String {
            guard stops.count > 3, stops.first?.name == stops.last?.name else { return to }
            return "\(to) via \(stops[stops.count / 3].name)"
        }
    }

    public var id: String
    /// The map whose timetable it's from. Nil for the map's railways.
    public var map: String?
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

    /// The way to an end, as a timetable or a sign calls it, that stops close to a point. Otherwise the first one that stops there.
    public func way(to end: String?, at c: Coordinate?) -> Int {
        let off = ways.map { way in c.map { c in way.stops.dropLast().map { $0.coordinate.distance(to: c) }.min() ?? .infinity } ?? 0 }
        let near = ways.indices.filter { off[$0] < (off.min() ?? 0) + 50 }
        let fits = end.map(fits) ?? ways.map { _ in 0 }
        // Better the right end on another branch than the other direction
        for some in [near, Array(ways.indices)] {
            if let most = some.map({ fits[$0] }).max(), most > 0, let i = some.first(where: { fits[$0] == most }) { return i }
        }
        return near.first ?? 0
    }

    /// How well a name fits the end of each way: 0 when it's elsewhere. Words that several ends have, such as their city's name, say nothing.
    func fits(_ end: String) -> [Int] {
        let words = Self.words(end), ends = ways.map { Self.words($0.to) }
        let counts = Dictionary(Set(ends).flatMap { $0 }.map { ($0, 1) }, uniquingKeysWith: +)
        return zip(ways, ends).map { way, theirs in
            way.to == end || (!words.isEmpty && words == theirs) ? 100 : words.intersection(theirs).count { counts[$0] == 1 }
        }
    }

    /// The words of a stop's name: "Termini (MA-MB-FS)" and "Roma Termini" share one.
    static func words(_ name: String) -> Set<String> {
        Set(name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).split { !$0.isLetter && !$0.isNumber }.filter { $0.count > 2 }.map(String.init))
    }

    /// Which of some lines are on a street. The map has their signs in one text, with spaces between them, and "N 12" has one itself.
    public static func refs(in text: String, among known: Set<String>) -> Set<String> {
        var rest = " " + text + " ", out: Set<String> = []
        for ref in known.sorted(by: { ($0.count, $0) > ($1.count, $1) }) where !ref.isEmpty {
            guard let found = rest.range(of: " " + ref + " ") else { continue }
            rest.replaceSubrange(found, with: "  ")
            out.insert(ref)
        }
        return out
    }

    /// A line from the timetable of a map, whose numbers mean nothing in another one's.
    public func from(map: String) -> TransitLine {
        var out = self
        (out.map, out.id) = (map, map + "/" + id)
        return out
    }
}

/// One area's railways.sqlite: its metro, tram, train and boat lines. RailwaySearch asks it, together with the other maps.
public final class RailwayIndex: Sendable {
    private let db: Database

    public init(file: URL, isKnown: Bool = false) throws {
        db = try Database(readOnly: file)
        if !isKnown { _ = try db.rows("SELECT id FROM line LIMIT 1") { $0.text(0) } }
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
        let back = ways.map { TransitLine.Way(stops: $0.stops.reversed()) }.filter { way in !ways.contains { $0.stops.map(\.name) == way.stops.map(\.name) } }
        return TransitLine(id: id, line: Journey.Line(ref: stored.ref, name: stored.name ?? stored.ref, mode: stored.mode, color: stored.color), network: stored.network, ways: ways + back,
                           track: stored.line.map(Polyline.decode))
    }

    /// The IDs of the lines at a station: of the place itself, or of the closest one.
    func lines(at c: Coordinate, place: String, within meters: Double) -> [String] {
        // A tram stop can have a place for each direction, and two stops without one of their own can have the same
        let own = stations("n IN (SELECT n FROM place WHERE id=?)", [.text(place)]).flatMap(\.station.lines)
        var seen: Set<String> = []
        if !own.isEmpty { return own.filter { seen.insert($0).inserted } }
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
    /// - Parameter boats: whether it's a ferry stop. A station can have one at its door, whose lines aren't its own.
    public func lines(at c: Coordinate, place: String, within meters: Double = 150, boats: Bool = false) -> [TransitLine] {
        for map in maps {
            let found = map.lines(at: c, place: place, within: meters).compactMap(line).filter { ($0.line.mode == "ferry") == boats }
            if !found.isEmpty { return found }
        }
        return []
    }

    /// A line of the map as the timetable has it now (`Timetable.current`), with the other lines at each stop, also where only the
    /// timetable's line stops.
    public func current(_ line: TransitLine, in timetable: Timetable?, near c: Coordinate, at now: Date, in zone: TimeZone) -> TransitLine? {
        timetable?.current(line, near: c, at: now, in: zone).map(withChanges)
    }

    /// A line with the other lines at the stops that the map's line lacks.
    func withChanges(_ line: TransitLine) -> TransitLine {
        var out = line, known: [Coordinate: [Journey.Line]] = [:]
        for (i, way) in out.ways.enumerated() {
            for (j, stop) in way.stops.enumerated() where stop.changes.isEmpty && stop.place == nil {
                let others = known[stop.coordinate] ?? lines(at: stop.coordinate, place: "", within: 60, boats: line.line.mode == "ferry").map(\.line).filter { $0.ref != line.line.ref || $0.mode != line.line.mode }
                known[stop.coordinate] = others
                out.ways[i].stops[j].changes = others
            }
        }
        return out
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

    /// The lines with how many trips each has in the whole timetable.
    private func lines(_ r: OpaquePointer?) -> [(line: TransitLine, runs: Int)] {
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
            return (TransitLine(id: "t\(w.id.source)-\(w.id.line)", line: Self.line(w.line, w.line_name, w.kind, w.color, w.id),
                                ways: [.init(stops: stops, path: path.count > 1 ? path : stops.map(\.coordinate))]), Int(w.runs))
        }
    }

    /// A line with its usual ways, one to each of its ends. Those that leave out a few stops, or start on the way, aren't among them.
    public func line(_ key: Journey.Line.Key) -> TransitLine? {
        let all = lines(wt_ways_of(timetable, wt_line(source: key.source, line: key.line))).map(\.line)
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
                // A page names a way by its ends, so two ways between the same ones would look the same
                if names.first != names.last, others.first == names.first, others.last == names.last { return true }
                // Another branch to the same end has many stops of its own. And a circle's two directions have the same ones
                let at = names.compactMap { others.firstIndex(of: $0) }, steps = zip(at, at.dropFirst()).map { $1 - $0 }
                guard steps.count(where: { $0 > 0 }) >= steps.count(where: { $0 < 0 }) else { return false }
                return Double(at.count) >= (others.last == names.last ? 0.7 : 1) * Double(names.count)
            }
            if !isKnown { out.append(way) }
        }
        return out
    }

    /// The lines that stop near a point, each with the way that it takes from there.
    public func lines(near c: Coordinate, within meters: Double = 40) -> [TransitLine] {
        // The file that has most of a line's trips stands for the others
        let all = everyLine(near: c, within: meters).sorted { $0.runs > $1.runs }.map(\.line)
        return all.indices.filter { i in !all[..<i].contains { Self.isSame($0, all[i]) } }.map { all[$0] }.sorted { $0.line.ref.localizedStandardCompare($1.line.ref) == .orderedAscending }
    }

    private func everyLine(near c: Coordinate, within meters: Double) -> [(line: TransitLine, runs: Int)] {
        let near = stops(around: c, within: meters, limit: 30).map(\.stop)
        return near.isEmpty ? [] : lines(wt_ways_at(timetable, near, Int32(near.count)))
    }

    /// Whether two operators' files have the same line, each with its trips on some days, such as Rome's 190F. Two towns' buses
    /// can have the same number too, but only share a few stops.
    static func isSame(_ a: TransitLine, _ b: TransitLine) -> Bool {
        guard let one = a.line.key?.source, let other = b.line.key?.source, one != other, a.line.mode == b.line.mode, !a.line.sign.isEmpty,
              plain(a.line.sign) == plain(b.line.sign) else { return false }
        let ways = [a, b].map { $0.ways.flatMap(\.stops).map(\.coordinate) }.sorted { $0.count < $1.count }
        return 2 * ways[0].count { stop in ways[1].contains { $0.distance(to: stop) < 150 } } > ways[0].count
    }

    /// How many meters around a ferry stop its own boats leave. Venice's stations have up to seven piers close to each other, each for
    /// other directions. Most of them are places of their own, such as Rialto "C". Where the map has one place for a whole station, all
    /// its piers count. OpenStreetMap and the timetable have a pier a few meters apart, or a large ferry's port a street apart.
    public func reach(ofFerryStop c: Coordinate, named name: String) -> Double {
        let close = stops(around: c, within: 150, limit: 30).sorted { $0.coordinate.distance(to: c) < $1.coordinate.distance(to: c) }
        guard let first = close.first(where: hasBoats) else { return 40 }
        let own = Self.station(ofPier: name) == name ? piers(like: first).map { $0.coordinate.distance(to: c) }.max() : nil
        return (own ?? first.coordinate.distance(to: c)) + 8
    }

    private func hasBoats(_ stop: wt_place) -> Bool { lines(wt_ways_at(timetable, [stop.stop], 1)).contains { $0.line.line.mode == "ferry" } }

    /// The piers of a pier's station, itself among them.
    private func piers(like pier: wt_place) -> [wt_place] {
        let station = Self.station(ofPier: pier.name.string)
        return stops(around: pier.coordinate, within: 400, limit: 60).filter { $0.stop == pier.stop || (Self.station(ofPier: $0.name.string) == station && hasBoats($0)) }
    }

    /// The name of a station without its pier's letter: P.le Roma for P.le Roma "C".
    static func station(ofPier name: String) -> String {
        name.replacing(/\s*["“”][A-Za-z0-9]{1,2}["“”]\s*$/, with: "")
    }

    /// Which of the map's railways a line is. Operators give some lines other names than people do: Rome's metro A is "MEA" in its
    /// timetable. So where no name is the same, it's the line that has nearly all of its stops.
    func railway(of line: Journey.Line, among railways: [TransitLine]) -> TransitLine? {
        guard line.mode != "bus", !railways.isEmpty else { return nil }
        let sign = Self.plain(line.ref), named = railways.filter { Self.plain($0.line.ref) == sign }
        // Two boats that go around the same islands, one each way, have the same stops
        if line.mode == "ferry" { return named.first { $0.line.mode == "ferry" } }
        if let same = named.first(where: { $0.line.mode == line.mode }) { return same }
        // Some call a light rail a tram and others a train, but metro 1 and tram 1 are two lines
        if let other = named.first(where: { Set([$0.line.mode, line.mode]) != ["subway", "tram"] || line.ref.contains(where: \.isLetter) }) { return other }
        // Naples' metro 1 is L1 in its timetable
        let number = Self.number(sign)
        if line.mode == "subway", !number.isEmpty, let same = railways.first(where: { $0.line.mode == "subway" && Self.number(Self.plain($0.line.ref)) == number }) { return same }
        guard let stops = line.key.flatMap(self.line)?.ways.first?.stops else { return nil }
        // A funicular often has only two stops, and a sign that nobody else uses
        let lifts: Set = ["funicular", "cable"], isLift = lifts.contains(line.mode), isShort = stops.count < 3
        guard !isShort || isLift && stops.count == 2 else { return nil }
        let shared = railways.map { railway in
            if isShort, !lifts.contains(railway.line.mode) { return 0 }
            let others = railway.ways.flatMap(\.stops)
            return stops.count { stop in others.contains { $0.coordinate.distance(to: stop.coordinate) < (isShort ? 150 : 300) } }
        }
        guard let most = shared.max(), Double(most) >= 0.8 * Double(stops.count) else { return nil }
        // Trains that run along a metro have fewer stops than it
        func length(_ line: TransitLine) -> Int { line.ways.map(\.stops.count).max() ?? 0 }
        let found = zip(railways, shared).filter { $0.1 == most }.map(\.0).min { length($0) < length($1) }
        // And a fast train that only stops at a few of a line's stations is another line
        return found.flatMap { 2 * stops.count >= length($0) ? $0 : nil }
    }

    /// A sign without what only some write, such as the space in "RB 58".
    static func plain(_ sign: String) -> String { sign.lowercased().filter { !$0.isWhitespace && $0 != "." && $0 != "-" } }

    /// The digits of a sign with at most one letter before them.
    private static func number(_ sign: String) -> String {
        let digits = sign.first?.isLetter == true ? sign.dropFirst() : sign[...]
        return !digits.isEmpty && digits.allSatisfy(\.isNumber) ? String(digits) : ""
    }

    /// A line of the map as the timetable has it now, in the map's color, where the map's own stops can't be right. OpenStreetMap lacks
    /// some of a boat's stops, and two that go around the same islands, one each way, are the same there. Any line can have another end
    /// since a new timetable. Nil when the map's stops are fine, or when the timetable doesn't have the line.
    public func current(_ line: TransitLine, near c: Coordinate, at now: Date, in zone: TimeZone) -> TransitLine? {
        guard line.line.key == nil, line.line.mode != "bus" else { return nil }
        func named(_ key: Journey.Line.Key) -> TransitLine? {
            guard var out = self.line(key) else { return nil }
            out.line = .init(ref: line.line.ref, name: line.line.name, mode: line.line.mode, color: line.line.color, key: key)
            (out.network, out.track) = (line.network, line.track)
            let known = line.ways.flatMap(\.stops)
            for (i, way) in out.ways.enumerated() {
                for (j, stop) in way.stops.enumerated() {
                    // The map's stop can be another pier or platform of the same station
                    guard let same = known.min(by: { $0.coordinate.distance(to: stop.coordinate) < $1.coordinate.distance(to: stop.coordinate) }), same.coordinate.distance(to: stop.coordinate) < 200 else { continue }
                    (out.ways[i].stops[j].changes, out.ways[i].stops[j].place) = (same.changes, same.place)
                }
                // Without the operator's shape, the map's track says better where it goes than straight lines
                if !line.track.isEmpty, way.path == way.stops.map(\.coordinate) { out.ways[i].path = [] }
            }
            return out
        }
        func keys(near place: Coordinate, within meters: Double) -> [Journey.Line.Key] {
            lines(near: place, within: meters).filter { railway(of: $0.line, among: [line]) != nil }.compactMap(\.line.key)
        }
        // A boat's next stop can be across a lagoon
        if line.line.mode == "ferry" { return keys(near: c, within: 5000).first.flatMap(named) }

        let isTrain = line.line.mode == "train", mine = line.ways.flatMap(\.stops), reach = isTrain ? 800.0 : 500
        func has(_ stops: [TransitLine.Stop], _ stop: TransitLine.Stop) -> Bool { stops.contains { $0.coordinate.distance(to: stop.coordinate) < reach } }
        func runs(_ line: TransitLine) -> Bool {
            (0 ..< 7).contains { day in line.ways.indices.contains { service(of: line, way: $0, at: now.addingTimeInterval(Double(day) * 86400), in: zone) != nil } }
        }
        // Another operator can have the same number for a line that only shares a station
        var tried: Set<Journey.Line.Key> = [], best: (line: TransitLine, stops: [TransitLine.Stop], shared: Int)?
        // A station is there once for each way, and the two platforms of one are close to each other
        let stations = mine.sorted { $0.coordinate.distance(to: c) < $1.coordinate.distance(to: c) }.reduce(into: [TransitLine.Stop]()) { all, stop in
            if all.count < 6, !all.contains(where: { $0.coordinate.distance(to: stop.coordinate) < 100 }) { all.append(stop) }
        }
        for stop in stations {
            for key in keys(near: stop.coordinate, within: isTrain ? 600 : 250) where tried.insert(key).inserted {
                guard let found = named(key), let longest = found.ways.map(\.stops).max(by: { $0.count < $1.count }) else { continue }
                let shared = longest.count { has(mine, $0) }
                if 2 * shared >= min(longest.count, line.ways.map(\.stops.count).max() ?? 0), shared > best?.shared ?? 1 { best = (found, found.ways.flatMap(\.stops), shared) }
            }
        }
        guard let best else { return nil }
        // Either the map's line lacks a stop of the usual way there or back, and has none of its own, or it doesn't run like that any more
        let isLonger = best.line.ways.prefix(2).contains { $0.stops.contains { !has(mine, $0) } } && mine.allSatisfy { has(best.stops, $0) }
        return (isLonger || !runs(line)) && runs(best.line) ? best.line : nil
    }

    /// The piers of a station that a line's boats leave from. In the evening that can be another one. A boat that stops at two of them
    /// counts at the second.
    private func boats(_ keys: [Journey.Line.Key], from c: Coordinate) -> [Coordinate] {
        guard let first = stops(around: c, within: 250, limit: 30).sorted(by: { $0.coordinate.distance(to: c) < $1.coordinate.distance(to: c) }).first(where: hasBoats) else { return [c] }
        let piers = piers(like: first)
        let ways = keys.flatMap { lines(wt_ways_of(timetable, wt_line(source: $0.source, line: $0.line))) }.flatMap(\.line.ways)
        func isAt(_ stop: TransitLine.Stop, _ pier: wt_place) -> Bool { stop.coordinate.distance(to: pier.coordinate) < 1 }
        return piers.filter { pier in
            ways.contains { way in
                zip(way.stops, way.stops.dropFirst()).contains { stop, next in isAt(stop, pier) && !piers.contains { isAt(next, $0) } }
            }
        }.map(\.coordinate)
    }

    /// How a line runs on one of its ways, from that way's first stop, on the day of a time. Days start at 3 in the morning, when
    /// the last trains of the night are home.
    public func service(of line: TransitLine, way: Int, at now: Date, in zone: TimeZone) -> Service? {
        guard line.ways.indices.contains(way), let from = line.ways[way].stops.first?.coordinate, let end = line.ways[way].stops.last?.coordinate else { return nil }
        // A large station's tracks can start far from each other, as in Roma Termini
        let isRailway = line.line.key == nil, reach = line.line.mode == "train" ? 600.0 : 250
        // Several files can have the same line
        let near = everyLine(near: from, within: reach).map(\.line)
        let keys = line.line.key.map { key in [key] + near.filter { Self.isSame($0, line) }.compactMap(\.line.key) } ?? near.filter { railway(of: $0.line, among: [line]) != nil }.compactMap(\.line.key)
        // The timetable has a station's stops elsewhere than the map. Only where a way starts: a tram's next stop can be as close
        let isBoat = line.line.mode == "ferry"
        let starts = isBoat ? boats(keys, from: from) : !isRailway ? [from] : keys.compactMap { key in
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
        let fits = Dictionary(Set(all.map(\.headsign)).map { ($0, line.fits($0)) }, uniquingKeysWith: { a, _ in a })
        let own = all.filter { d in fits[d.headsign].map { $0[way] > 0 && $0[way] == $0.max() } == true }
        guard own.isEmpty else {
            var service = Service(own.map(\.time), now: now)
            // Nobody knows which way around a circle they go
            let mine = line.ways[way].stops
            if line.ways.indices.contains(where: { $0 != way && line.ways[$0].to == mine.last?.name && line.ways[$0].stops.first?.name == mine.first?.name }) { service?.minutes = nil }
            return service
        }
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
