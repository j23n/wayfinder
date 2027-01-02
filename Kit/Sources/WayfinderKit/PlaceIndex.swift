import Foundation

/// A place that search found, and what about it answers the question.
public struct Hit: Hashable, Sendable, Identifiable {
    public var place: Place
    /// Meters from where the person is or looks.
    public var distance: Double
    /// Such as "By the water, Seats outside".
    public var why: String
    public var id: String { place.id }

    public init(place: Place, distance: Double, why: String) {
        self.place = place
        self.distance = distance
        self.why = why
    }
}

/// What a question came down to.
public struct Reading: Hashable, Sendable {
    public var kinds: [String] = []
    public var traits: [String] = []
    /// The words that are neither, probably part of a name.
    public var rest: [String] = []
    public var openNow = false
    /// The town in "cafés in Roussillon" or "cafés Roussillon".
    public var town: Place?
    /// All words but the town's.
    public var words: [String] = []
}

/// A place as the drawn map has it. Its tiles say less about it than places.sqlite does, and have some places that aren't there.
public struct DrawnPlace: Hashable, Sendable {
    /// Its ID in OpenStreetMap. The names of towns, lakes and peaks come without.
    public var id: String?
    public var name: String
    public var kindID: String
    public var coordinate: Coordinate
    public var kind: Kind { Kind.named(kindID) }

    public init(id: String?, name: String, kind: String, coordinate: Coordinate) {
        (self.id, self.name, kindID, self.coordinate) = (id, name, kind, coordinate)
    }

    /// - Parameter says: an attribute of the tile's feature, as in pipeline/tiles/process.lua and railways.py.
    public init(at c: Coordinate, _ says: (String) -> String?) {
        let kind = if let kind = says("kind") { kind }
            else if let place = says("class") { place == "lake" ? "water" : "place:" + place }
            else if let mode = says("mode") { ["tram": "bus_stop", "ferry": "ferry_stop"][mode] ?? "station" }
            else { "peak" }
        self.init(id: says("osm"), name: says("name") ?? "", kind: kind, coordinate: c)
    }
}

/// One area's places.sqlite. MapSearch asks it, together with the other maps.
public final class PlaceIndex: Sendable {
    private let db: Database
    let home: Box
    private static let columns = "p.osm,p.name,p.kind,p.lat,p.lon,p.street,p.city,p.hours,p.phone,p.website,p.tags,p.flags,p.weight,p.id"

    public init(file: URL, home: Box, isKnown: Bool = false) throws {
        db = try Database(readOnly: file)
        self.home = home
        if !isKnown { _ = try db.rows("SELECT id FROM place LIMIT 1") { $0.int(0) } }
    }

    private static func place(_ r: Database.Row) -> Place {
        let json = r.text(10), c = Coordinate(lat: r.double(3), lon: r.double(4))
        let tags = json.isEmpty ? [:] : (try? JSONDecoder().decode([String: String].self, from: Data(json.utf8))) ?? [:]
        let osm = r.text(0), kind = r.text(2)
        return Place(id: osm.isEmpty ? Place.point(c).id : osm, name: r.text(1), kind: kind, coordinate: c, street: r.text(5), city: r.text(6),
                     hours: r.text(7), phone: r.text(8), website: r.text(9), tags: tags, flags: r.int(11), weight: r.double(12))
    }

    public func place(_ id: String) -> Place? {
        // The index leaves out the places without an ID, so SQLite only uses it when the question does too
        (try? db.rows("SELECT \(Self.columns) FROM place p WHERE osm=? AND osm<>''", [.text(id)], Self.place))?.first
    }

    /// The place that the drawn map shows at a point.
    ///
    /// Of places with one name and kind that are close together, such as a stop's two platforms, only one is in this index, and the
    /// map draws them all. So a name alone isn't enough: a district can have the name of its bus stop.
    public func place(drawn d: DrawnPlace) -> Place? {
        if let id = d.id, let place = place(id) { return place }
        // Without a name, it's mostly a garden pool or a residents' parking, which the index leaves out on purpose
        guard !d.name.isEmpty else { return nil }
        let stops = ["station", "bus_stop", "ferry_stop"], isStop = stops.contains(d.kindID)
        // The middle of something large, such as a lake or a park, isn't the same everywhere. The names of towns have no ID
        let isLarge = !isStop && (d.id == nil || ["park", "national_park", "reserve", "water"].contains(d.kindID))
        // A square can also be a sight. But a shop's parking isn't the shop
        let isOther = { (k: Kind) in !["transit", "transport"].contains(k.group) && !["street", "address", "point"].contains(k.id) }
        let others = isStop ? stops : d.kind.group == "transport" ? [] : Kind.all.filter(isOther).map(\.id)
        let twin = closest([d.kindID], named: d.name, to: d.coordinate, within: isLarge ? 5000 : 200) ?? closest(others, named: d.name, to: d.coordinate, within: 200)
        guard let id = d.id else { return twin }
        // Each platform and each pier has departures of its own, so another one doesn't stand for it. A station is one place
        if let twin, !isStop || d.kindID == "station" && twin.kindID == "station" { return twin }
        return Place(id: id, name: d.name, kind: d.kindID, coordinate: d.coordinate, city: twin?.city ?? near(d.coordinate)?.city ?? "")
    }

    private func closest(_ kinds: [String], named name: String, to c: Coordinate, within meters: Double) -> Place? {
        let b = Box(west: c.lon, south: c.lat, east: c.lon, north: c.lat).grown(byMeters: meters), marks = kinds.map { _ in "?" }.joined(separator: ",")
        let rows = try? db.rows("SELECT \(Self.columns) FROM place p WHERE kind IN (\(marks)) AND lat BETWEEN ? AND ? AND lon BETWEEN ? AND ? AND name=?",
                                kinds.map { .text($0) } + [.real(b.south), .real(b.north), .real(b.west), .real(b.east), .text(name)], Self.place)
        return rows?.min { $0.coordinate.distance(to: c) < $1.coordinate.distance(to: c) }
    }

    /// Where roads go on in the next maps. Older maps don't say.
    func crossings() -> [Crossing] {
        (try? db.rows("SELECT region,road,way,lat,lon FROM crossing") { r in
            Crossing(map: r.text(0), road: r.int(1), way: Crossing.Way(rawValue: r.int(2)) ?? .both, coordinate: Coordinate(lat: r.double(3), lon: r.double(4)))
        }) ?? []
    }

    /// The stop or station closest to a point.
    public func stop(near c: Coordinate, within meters: Double) -> Place? {
        let b = Box(west: c.lon, south: c.lat, east: c.lon, north: c.lat).grown(byMeters: meters)
        let rows = try? db.rows("SELECT \(Self.columns) FROM place p WHERE kind IN ('bus_stop','ferry_stop','station') AND lat BETWEEN ? AND ? AND lon BETWEEN ? AND ?",
                                [.real(b.south), .real(b.north), .real(b.west), .real(b.east)], Self.place)
        return rows?.min { $0.coordinate.distance(to: c) < $1.coordinate.distance(to: c) }
    }

    /// The place that an entry in Wikidata is about. Older maps don't know.
    public func place(article id: String) -> Place? {
        (try? db.rows("SELECT \(Self.columns) FROM article a JOIN place p ON p.id=a.place WHERE a.wikidata=?", [.text(id)], Self.place))?.first
    }

    /// What is at a point: the street it's on, or the closest town.
    public func near(_ c: Coordinate) -> Place? {
        let d = 0.004
        let rows = try? db.rows("SELECT \(Self.columns) FROM place p WHERE kind='street' AND lat BETWEEN ? AND ? AND lon BETWEEN ? AND ?",
                                [.real(c.lat - d), .real(c.lat + d), .real(c.lon - d), .real(c.lon + d)], Self.place)
        return rows?.min { $0.coordinate.distance(to: c) < $1.coordinate.distance(to: c) }
    }

    /// What a new place may already be on the map as: places of its kind close by, and those with its name a little farther away.
    /// The closest come first.
    public func twins(ofKind kind: String, named name: String, near c: Coordinate, limit: Int = 3) -> [Place] {
        let b = Box(west: c.lon, south: c.lat, east: c.lon, north: c.lat).grown(byMeters: 200), name = Words.fold(name.trimmingCharacters(in: .whitespaces))
        let rows = (try? db.rows("SELECT \(Self.columns) FROM place p WHERE osm<>'' AND lat BETWEEN ? AND ? AND lon BETWEEN ? AND ?",
                                 [.real(b.south), .real(b.north), .real(b.west), .real(b.east)], Self.place)) ?? []
        let close = rows.compactMap { place -> (place: Place, off: Double)? in
            let off = place.coordinate.distance(to: c)
            let isOfKind = place.kindID == kind && off <= 60, isNamed = !name.isEmpty && off <= 200 && Words.fold(place.name) == name
            return place.kind.group != "place" && (isOfKind || isNamed) ? (place, off) : nil
        }
        return close.sorted { $0.off < $1.off }.prefix(limit).map(\.place)
    }

    public func places(ofKinds kinds: [String]) -> [Place] {
        let marks = kinds.map { _ in "?" }.joined(separator: ",")
        return (try? db.rows("SELECT \(Self.columns) FROM place p WHERE kind IN (\(marks))", kinds.map { .text($0) }, Self.place)) ?? []
    }

    /// The places of some kinds next to a trail, in the order that the trail passes them.
    ///
    /// - Parameter apart: places of one kind without a name that are closer together than this count once, such as the tables of a picnic site.
    public func places(ofKinds kinds: [String], along line: TrailLine, within meters: Double, apart: Double = 0) -> [(place: Place, at: Double, off: Double)] {
        guard let box = line.box?.grown(byMeters: meters) else { return [] }
        let marks = kinds.map { _ in "?" }.joined(separator: ",")
        let near = (try? db.rows("SELECT \(Self.columns) FROM place p WHERE kind IN (\(marks)) AND lat BETWEEN ? AND ? AND lon BETWEEN ? AND ?",
                                 kinds.map { .text($0) } + [.real(box.south), .real(box.north), .real(box.west), .real(box.east)], Self.place)) ?? []
        let passed = near.compactMap { p in line.nearest(to: p.coordinate).flatMap { $0.off <= meters ? (place: p, at: $0.at, off: $0.off) : nil } }.sorted { $0.at < $1.at }
        var last: [String: Double] = [:]
        return passed.filter { p in
            guard p.place.name.isEmpty else { return true }
            if let before = last[p.place.kindID], p.at - before < apart { return false }
            last[p.place.kindID] = p.at
            return true
        }
    }

    // MARK: Reading a question

    private static let phrases: [String: [String]] = {
        var out: [String: [String]] = [:]
        for k in Kind.all where k.group != "place" {
            for w in k.words + [k.label] { out[Words.split(w).joined(separator: " "), default: []].append(k.id) }
        }
        return out.mapValues { NSOrderedSet(array: $0).array as? [String] ?? [] }
    }()
    private static let traitPhrases: [String: Trait] = {
        var out: [String: Trait] = [:]
        for t in Trait.all { for w in t.words { out[Words.split(w).joined(separator: " ")] = out[Words.split(w).joined(separator: " ")] ?? t } }
        return out
    }()
    private static let longest = 6

    private static func singular(_ s: String) -> [String] {
        var out = [s]
        if s.hasSuffix("ies") { out.append(s.dropLast(3) + "y") }
        if s.hasSuffix("es") { out.append(String(s.dropLast(2))) }
        if s.hasSuffix("s") { out.append(String(s.dropLast())) }
        return out
    }

    public func read(_ text: String) -> Reading { MapSearch([self]).read(text) }

    /// Reads a question, also without a map. Then it can't know the town.
    ///
    /// - Parameter town: the town with a name, and whether the question says that it is one, as in "in Apt".
    public static func read(_ text: String, town: (_ name: String, _ isSaid: Bool) -> Place? = { _, _ in nil }) -> Reading {
        let words = Words.split(text)
        var out = Reading(), i = 0, open: [Int] = []
        out.words = words
        while i < words.count {
            var step = 0
            for n in stride(from: min(Self.longest, words.count - i), through: 1, by: -1) where step == 0 {
                let phrase = words[i ..< i + n].joined(separator: " ")
                if phrase == "open now" || phrase == "open" || phrase == "ouvert" || phrase == "aperto" { out.openNow = true; step = n; break }
                for form in Self.singular(phrase) {
                    let kinds = Self.phrases[form], trait = Self.traitPhrases[form]
                    if let trait, kinds == nil || trait.id.hasPrefix("cuisine:") {
                        if !out.traits.contains(trait.id) { out.traits.append(trait.id) }
                        step = n
                        break
                    }
                    if let kinds {
                        out.kinds += kinds.filter { !out.kinds.contains($0) }
                        if let trait, !out.traits.contains(trait.id) { out.traits.append(trait.id) }
                        step = n
                        break
                    }
                }
                // "in Roussillon", "near Apt"
                if step == 0, i > 0, ["in", "near", "at", "a", "around", "by", "di"].contains(words[i - 1]), i + n == words.count, let town = town(phrase, true) {
                    out.town = town
                    out.words = Array(words[..<(i - 1)])
                    step = n
                }
            }
            if step == 0 {
                open.append(i)
                if !Words.empty.contains(words[i]) { out.rest.append(words[i]) }
                step = 1
            }
            i += step
        }
        // "Café Gordes", "Gordes café": what is left next to a kind can be a town
        if out.town == nil, !(out.kinds.isEmpty && out.traits.isEmpty), !out.rest.isEmpty {
            while let i = open.last, Words.empty.contains(words[i]) { open.removeLast() }
            while let first = open.first, let last = open.last, last - first == open.count - 1 {
                if let town = town(words[first ... last].joined(separator: " "), false) {
                    out.town = town
                    out.rest = []
                    out.words.removeSubrange(first ... last)
                    break
                }
                // "The café in Apt" has words that aren't part of the name
                guard Words.empty.contains(words[first]) else { break }
                open.removeFirst()
            }
        }
        // The last word may not be finished: "coff"
        if out.kinds.isEmpty, out.rest.count == 1, words.count == 1, let start = out.rest.first, start.count >= 3 {
            let begun = Self.phrases.filter { $0.key.hasPrefix(start) }.min { $0.key.count < $1.key.count }
            if let begun { out.kinds = begun.value }
        }
        return out
    }

    /// The settlements with this name.
    func towns(_ phrase: String) -> [Place] {
        let rows = try? db.rows("SELECT \(Self.columns) FROM place_fts f JOIN place p ON p.id=f.rowid WHERE place_fts MATCH ? AND p.kind LIKE 'place:%' ORDER BY p.weight DESC LIMIT 30",
                                [.text(Words.match(phrase.split(separator: " ").map(String.init), prefix: false))], Self.place)
        return (rows ?? []).filter { Words.isTown($0.name, called: phrase) }
    }

    // MARK: Searching

    /// Searches in this map only.
    public func search(_ text: String, from origin: Coordinate, now: Date = Date(), zone: TimeZone = .current, limit: Int = 40,
                       guess: (String) -> [String] = { _ in [] }) -> [Hit] {
        MapSearch([self]).search(text, from: origin, now: now, zone: zone, limit: limit, guess: guess)
    }

    /// The same for a stop on the way (`MapSearch.search(_:along:)`).
    public func search(_ text: String, along path: Path, now: Date = Date(), zone: TimeZone = .current, limit: Int = 40,
                       guess: (String) -> [String] = { _ in [] }) -> [Hit] {
        MapSearch([self]).search(text, along: path, now: now, zone: zone, limit: limit, guess: guess)
    }

    /// A place that may answer the question, before anything but its numbers is read.
    struct Candidate {
        var row: Int
        var kind = ""
        var coordinate: Coordinate
        var weight: Double
    }

    /// All places of some kinds. Reading them whole takes ten times as long, so that waits until it's known which count.
    func candidates(ofKinds kinds: [String]) -> [Candidate] {
        let marks = kinds.map { _ in "?" }.joined(separator: ",")
        return (try? db.rows("SELECT id,kind,lat,lon,weight FROM place WHERE kind IN (\(marks))", kinds.map { .text($0) }) { r in
            Candidate(row: r.int(0), kind: r.text(1), coordinate: Coordinate(lat: r.double(2), lon: r.double(3)), weight: r.double(4))
        }) ?? []
    }

    /// The places in some rows, in the same order.
    func places(inRows rows: [Int]) -> [Place] {
        let found = (try? db.rows("SELECT \(Self.columns) FROM place p WHERE id IN (\(rows.map(String.init).joined(separator: ",")))") { ($0.int(13), Self.place($0)) }) ?? []
        let byRow = Dictionary(found, uniquingKeysWith: { a, _ in a })
        return rows.compactMap { byRow[$0] }
    }

    /// The best places that have all the words, by weight and distance.
    ///
    /// - Parameter inName: only in their name. Every street in Rome has "Via" in its name and "Roma" in its address, and
    ///   only a few are called Via Roma.
    func named(_ words: [String], inName: Bool, count: Int, score: (_ weight: Double, _ at: Coordinate) -> Double) -> [(row: Int, name: String, coordinate: Coordinate, score: Double)] {
        guard !words.isEmpty else { return [] }
        let asked = (inName ? "{name other} : " : "") + "(" + Words.match(words, prefix: true) + ")"
        var best: [(row: Int, at: Coordinate, score: Double)] = [], least = -Double.infinity
        func cut() {
            best.sort { $0.score > $1.score }
            if best.count > count { best.removeLast(best.count - count); least = best[count - 1].score }
        }
        _ = try? db.rows("SELECT p.id,p.lat,p.lon,p.weight FROM place_fts f JOIN place p ON p.id=f.rowid WHERE place_fts MATCH ?", [.text(asked)]) { r in
            let at = Coordinate(lat: r.double(1), lon: r.double(2)), s = score(r.double(3), at)
            guard s > least else { return }
            best.append((r.int(0), at, s))
            if best.count >= 4 * count { cut() }
        }
        cut()
        let rows = best.map { String($0.row) }.joined(separator: ",")
        let names = Dictionary((try? db.rows("SELECT id,name FROM place WHERE id IN (\(rows))") { ($0.int(0), $0.text(1)) }) ?? [], uniquingKeysWith: { a, _ in a })
        return best.map { ($0.row, names[$0.row] ?? "", $0.at, $0.score) }
    }

    /// The streets that have all the words in their name.
    func streets(_ words: [String]) -> [Place] {
        guard !words.isEmpty else { return [] }
        return (try? db.rows("SELECT \(Self.columns) FROM place_fts f JOIN place p ON p.id=f.rowid WHERE place_fts MATCH ? AND p.kind='street'",
                             [.text("{name other} : (" + Words.match(words, prefix: false) + ")")], Self.place)) ?? []
    }

    /// The house number on the streets that have all the words in their name.
    func addresses(_ number: String, on street: [String]) -> [Place] {
        guard !street.isEmpty else { return [] }
        func ask(_ columns: String) -> [Place] {
            (try? db.rows("SELECT p.name,p.city,n.number,n.lat,n.lon FROM place_fts f JOIN place p ON p.id=f.rowid JOIN number n ON n.street=p.id WHERE place_fts MATCH ? AND p.kind='street' AND (n.number=? OR n.number LIKE ?) LIMIT 1000",
                          [.text(columns + "(" + Words.match(street, prefix: true) + ")"), .text(number), .text(number + "/%")]) { r in
                let c = Coordinate(lat: r.double(3), lon: r.double(4))
                return Place(id: Place.point(c).id, name: r.text(0) + " " + r.text(2), kind: "address", coordinate: c, city: r.text(1))
            }) ?? []
        }
        let found = ask("{name other} : ")
        return found.isEmpty ? ask("") : found
    }
}
