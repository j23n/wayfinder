import Foundation

/// What a person can ask of trails besides their name.
public struct TrailFilter: Hashable, Sendable {
    /// Nil for all.
    public var isBike: Bool?
    public var onlyLoops = false
    /// At most so many seconds.
    public var most: Double?

    public init(isBike: Bool? = nil, onlyLoops: Bool = false, most: Double? = nil) { (self.isBike, self.onlyLoops, self.most) = (isBike, onlyLoops, most) }

    public func allows(_ trail: Trail) -> Bool {
        (isBike.map { $0 == trail.kind.isBike } ?? true) && (!onlyLoops || trail.isLoop) && (most.map { trail.seconds <= $0 } ?? true)
    }
}

/// A trail that search found.
public struct TrailHit: Hashable, Sendable, Identifiable {
    public var trail: Trail
    /// Meters from where the person is or looks to the closest point on it.
    public var distance: Double
    public var id: String { trail.id }

    public init(trail: Trail, distance: Double) { (self.trail, self.distance) = (trail, distance) }
}

/// One area's trails.sqlite. TrailSearch asks it, together with the other maps.
public final class TrailIndex: Sendable {
    private let db: Database

    public init(file: URL, isKnown: Bool = false) throws {
        db = try Database(readOnly: file)
        if !isKnown { _ = try db.rows("SELECT n FROM trail LIMIT 1") { $0.int(0) } }
    }

    /// A trail before its line is read.
    struct Candidate {
        var row: Int
        var box: Box
        var rank: Int
        var name: String
    }

    private static func trail(_ text: String) -> Trail? { try? JSONDecoder().decode(Trail.self, from: Data(text.utf8)) }

    public func trail(_ id: String) -> Trail? {
        ((try? db.rows("SELECT data FROM trail WHERE id=?", [.text(id)]) { Self.trail($0.text(0)) }) ?? []).compactMap { $0 }.first
    }

    func trails(inRows rows: [Int]) -> [Int: Trail] {
        let found = (try? db.rows("SELECT n,data FROM trail WHERE n IN (\(rows.map(String.init).joined(separator: ",")))") { ($0.int(0), Self.trail($0.text(1))) }) ?? []
        return Dictionary(found, uniquingKeysWith: { a, _ in a }).compactMapValues { $0 }
    }

    private static func isBike(_ filter: TrailFilter) -> String { filter.isBike.map { $0 ? " AND kind<>'hiking'" : " AND kind='hiking'" } ?? "" }

    private func candidates(_ sql: String, _ values: [Database.Value]) -> [Candidate] {
        (try? db.rows("SELECT t.n,t.west,t.south,t.east,t.north,t.rank,t.name FROM " + sql, values) { r in
            Candidate(row: r.int(0), box: Box(west: r.double(1), south: r.double(2), east: r.double(3), north: r.double(4)), rank: r.int(5), name: r.text(6))
        }) ?? []
    }

    /// All but the paths between two signposts: some regions have hundreds of them.
    func all(_ filter: TrailFilter) -> [Candidate] { candidates("trail t WHERE rank<5" + Self.isBike(filter), []) }

    /// The ones whose box a point is in or close to.
    func around(_ c: Coordinate, within meters: Double, _ filter: TrailFilter) -> [Candidate] {
        let b = Box(west: c.lon, south: c.lat, east: c.lon, north: c.lat).grown(byMeters: meters)
        return candidates("trail t WHERE west<=? AND east>=? AND south<=? AND north>=?" + Self.isBike(filter), [.real(b.east), .real(b.west), .real(b.north), .real(b.south)])
    }

    /// The ones with all the words. The last word may not be finished.
    func named(_ words: [String], _ filter: TrailFilter) -> [Candidate] {
        candidates("trail_fts f JOIN trail t ON t.n=f.rowid WHERE trail_fts MATCH ?" + Self.isBike(filter), [.text(Words.match(words, prefix: true))])
    }
}

/// What a question asks of trails.
public struct TrailQuestion: Hashable, Sendable {
    /// Whether it asks for trails, as "hikes near Apt" does and "Via Roma" doesn't.
    public var isAbout = false
    /// Whether it asks for bike routes, or for hiking trails. Nil when it doesn't say.
    public var isBike: Bool?
    public var onlyLoops = false
    /// The other words, probably part of a name.
    public var words: [String] = []

    private static let hiking: Set<String> = ["hike", "hikes", "hiking", "hiking trail", "hiking trails", "hiking route", "hiking routes", "walking trail", "walking trails", "trek", "treks", "trekking",
                                              "randonnee", "randonnees", "sentier", "sentiers", "sentiero", "sentieri", "escursione", "escursioni", "wanderweg", "wanderwege", "wandern", "wanderung", "wanderungen"]
    private static let biking: Set<String> = ["bike route", "bike routes", "bike trail", "bike trails", "bike ride", "bike rides", "cycle route", "cycle routes", "cycling", "cycling route", "cycling routes", "biking",
                                              "mountain bike", "mountain biking", "mountain bike trail", "mountain bike trails", "mtb", "mtb trail", "mtb trails", "ciclovia", "ciclovie", "pista ciclabile", "piste ciclabili",
                                              "veloroute", "veloroutes", "voie verte", "voies vertes", "radweg", "radwege", "radtour", "radtouren"]
    private static let either: Set<String> = ["trail", "trails"]
    private static let loops: Set<String> = ["loop", "loops", "circular", "round trip", "boucle", "boucles", "anello", "rundweg", "rundwege"]

    public init(_ text: String) { self.init(words: Words.split(text)) }

    init(words all: [String]) {
        var i = 0, loop: [String] = []
        while i < all.count {
            var step = 0
            for n in stride(from: min(3, all.count - i), through: 1, by: -1) where step == 0 {
                let phrase = all[i ..< i + n].joined(separator: " ")
                if Self.hiking.contains(phrase) { (isAbout, isBike, step) = (true, false, n) } else if Self.biking.contains(phrase) { (isAbout, isBike, step) = (true, true, n) }
                else if Self.either.contains(phrase) { (isAbout, step) = (true, n) }
                else if Self.loops.contains(phrase) { loop += all[i ..< i + n]; step = n }
            }
            if step == 0 { words.append(all[i]) }
            i += max(1, step)
        }
        // "Loop" alone can be a name
        if isAbout || !loop.isEmpty && words.isEmpty { (isAbout, onlyLoops) = (true, !loop.isEmpty) } else { words = all }
        if isAbout { words.removeAll(where: Words.empty.contains) }
    }
}

/// Search for trails in all offline maps at once.
public struct TrailSearch: Sendable {
    private let maps: [TrailIndex]
    /// Farther than this, a trail is no longer around here.
    private static let near = 60_000.0

    public init(_ maps: [TrailIndex]) { self.maps = maps }

    public var isEmpty: Bool { maps.isEmpty }

    public func trail(_ id: String) -> Trail? { Self.longest(maps.compactMap { $0.trail(id) }).first }

    /// A trail that crosses the edge of a map is in both, and each may have only a part of it.
    private static func longest(_ trails: [Trail]) -> [Trail] {
        var best: [String: Trail] = [:], order: [String] = []
        for t in trails {
            if best[t.id] == nil { order.append(t.id) }
            if best[t.id].map({ $0.length < t.length }) ?? true { best[t.id] = t }
        }
        return order.compactMap { best[$0] }
    }

    /// The trails under a finger, the closest first. Those that share a path come by how local they are.
    public func trails(at c: Coordinate, within meters: Double, _ filter: TrailFilter = TrailFilter()) -> [Trail] {
        let found = maps.flatMap { map in map.trails(inRows: map.around(c, within: meters, filter).map(\.row)).values }
        let near = Self.longest(found).compactMap { t in t.line.nearest(to: c).flatMap { $0.off <= meters ? (trail: t, off: $0.off) : nil } }
        guard let closest = near.map(\.off).min() else { return [] }
        // A path between two signposts comes last
        let local = { (t: Trail) in t.rank == 5 ? 0 : t.rank ?? 4 }
        // Not the one across the valley when the finger is on another
        return near.filter { $0.off <= max(closest * 2, meters / 2) }.map(\.trail).sorted { (local($0), $1.length, $0.id) > (local($1), $0.length, $1.id) }
    }

    /// The trails closest to a point.
    public func trails(near c: Coordinate, _ filter: TrailFilter = TrailFilter(), limit: Int = 40) -> [TrailHit] {
        rank(atOnce(maps, stops: true) { $0.all(filter) }, from: c, filter, limit: limit) { _, d in -d }
    }

    /// The trails with all the words in their name or number, those that fit best first.
    public func search(_ words: [String], from c: Coordinate, _ filter: TrailFilter = TrailFilter(), limit: Int = 40) -> [TrailHit] {
        let words = words.filter { $0.allSatisfy { $0.isLetter || $0.isNumber } }, whole = words.joined(separator: " ")
        guard !words.isEmpty, whole.count > 1 else { return [] }
        return rank(atOnce(maps, stops: true) { $0.named(words, filter) }, from: c, filter, limit: limit) { t, d in
            let name = Words.split(t.name).joined(separator: " ")
            // A number is on many trails, and only the one around here is meant
            return (name == whole ? 12 : name.hasPrefix(whole) ? 6 : 0) + Double(4 - t.rank) * 1.5 - log2(1 + d / 1000) * 1.6 - (d > Self.near ? 6 : 0)
        }
    }

    /// How many places come before the trails in what a search for a name found. Trails never come first while there are
    /// places. When the name of the best trail begins with the text, or the text is its number, they come after the first
    /// few places, and otherwise after all.
    public static func placesBefore(_ trail: Trail, called title: String, asked text: String, of places: Int) -> Int {
        let asked = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let isNumber = trail.ref?.caseInsensitiveCompare(asked) == .orderedSame
        // Many names begin with "via" or "lac"
        let begins = asked.count > 3 && title.range(of: asked, options: [.caseInsensitive, .diacriticInsensitive, .anchored]) != nil
        return isNumber || begins ? min(3, places) : places
    }

    /// Only the best are read whole. Their boxes say how close they can be.
    private func rank(_ found: [[TrailIndex.Candidate]], from c: Coordinate, _ filter: TrailFilter, limit: Int, _ score: (TrailIndex.Candidate, Double) -> Double) -> [TrailHit] {
        var rows = found.enumerated().flatMap { i, all in all.map { (map: i, candidate: $0, score: score($0, $0.box.distance(to: c))) } }.sorted { $0.score > $1.score }
        var best: [String: (hit: TrailHit, score: Double)] = [:]
        while !rows.isEmpty, !Task.isCancelled {
            // A box can be close and its trail far, so go on while one that wasn't read could still be better
            let sorted = best.values.map(\.score).sorted(by: >)
            if sorted.count >= limit, rows[0].score <= sorted[limit - 1] { break }
            let some = rows.prefix(max(40, limit))
            rows.removeFirst(some.count)
            for (i, part) in Dictionary(grouping: some, by: \.map) {
                let trails = maps[i].trails(inRows: part.map(\.candidate.row))
                for r in part {
                    guard let t = trails[r.candidate.row], filter.allows(t), let d = t.line.nearest(to: c)?.off else { continue }
                    if let other = best[t.id], other.hit.trail.length >= t.length { continue }
                    best[t.id] = (TrailHit(trail: t, distance: d), score(r.candidate, d))
                }
            }
        }
        return best.values.sorted { ($0.score, $1.hit.id) > ($1.score, $0.hit.id) }.prefix(limit).map(\.hit)
    }
}
