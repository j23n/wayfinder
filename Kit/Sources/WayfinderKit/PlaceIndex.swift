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
    /// The town in "cafés in Roussillon".
    public var town: Place?
}

/// Search in one area's places.sqlite.
///
/// A question is read in two ways at once. Its words can name kinds and traits ("quiet café with a terrace"), which
/// kinds.json and Trait know in several languages, and they can be a name or an address ("Via Zamboni 33"). When neither
/// finds anything, the app's language model says which kinds the words are close to.
public final class PlaceIndex: Sendable {
    private let db: Database
    private let home: Box
    private static let columns = "p.osm,p.name,p.kind,p.lat,p.lon,p.street,p.city,p.hours,p.phone,p.website,p.tags,p.flags,p.weight,p.id"

    public init(file: URL, home: Box) throws {
        db = try Database(readOnly: file)
        self.home = home
        _ = try db.rows("SELECT id FROM place LIMIT 1") { $0.int(0) }
    }

    private static func place(_ r: Database.Row) -> Place {
        let json = r.text(10), c = Coordinate(lat: r.double(3), lon: r.double(4))
        let tags = json.isEmpty ? [:] : (try? JSONDecoder().decode([String: String].self, from: Data(json.utf8))) ?? [:]
        let osm = r.text(0), kind = r.text(2)
        return Place(id: osm.isEmpty ? Place.point(c).id : osm, name: r.text(1), kind: kind, coordinate: c, street: r.text(5), city: r.text(6),
                     hours: r.text(7), phone: r.text(8), website: r.text(9), tags: tags, flags: r.int(11), weight: r.double(12))
    }

    public func place(_ id: String) -> Place? {
        (try? db.rows("SELECT \(Self.columns) FROM place p WHERE osm=?", [.text(id)], Self.place))?.first
    }

    /// What is at a point: the street it's on, or the closest town.
    public func near(_ c: Coordinate) -> Place? {
        let d = 0.004
        let rows = try? db.rows("SELECT \(Self.columns) FROM place p WHERE kind='street' AND lat BETWEEN ? AND ? AND lon BETWEEN ? AND ?",
                                [.real(c.lat - d), .real(c.lat + d), .real(c.lon - d), .real(c.lon + d)], Self.place)
        return rows?.min { $0.coordinate.distance(to: c) < $1.coordinate.distance(to: c) }
    }

    public func places(ofKinds kinds: [String]) -> [Place] {
        let marks = kinds.map { _ in "?" }.joined(separator: ",")
        return (try? db.rows("SELECT \(Self.columns) FROM place p WHERE kind IN (\(marks))", kinds.map { .text($0) }, Self.place)) ?? []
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

    public func read(_ text: String) -> Reading { Self.read(text, town: town) }

    /// Reads a question, also without a map. Then it can't know the town.
    public static func read(_ text: String, town: (String) -> Place? = { _ in nil }) -> Reading {
        let words = Words.split(text)
        var out = Reading(), i = 0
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
                if step == 0, i > 0, ["in", "near", "at", "a", "around", "by", "di"].contains(words[i - 1]), i + n == words.count, let town = town(phrase) {
                    out.town = town
                    step = n
                }
            }
            if step == 0 {
                if !Words.empty.contains(words[i]) { out.rest.append(words[i]) }
                step = 1
            }
            i += step
        }
        // The last word may not be finished: "coff"
        if out.kinds.isEmpty, out.rest.count == 1, words.count == 1, let start = out.rest.first, start.count >= 3 {
            let begun = Self.phrases.filter { $0.key.hasPrefix(start) }.min { $0.key.count < $1.key.count }
            if let begun { out.kinds = begun.value }
        }
        return out
    }

    private func town(_ phrase: String) -> Place? {
        let rows = try? db.rows("SELECT \(Self.columns) FROM place_fts f JOIN place p ON p.id=f.rowid WHERE place_fts MATCH ? AND p.kind LIKE 'place:%' ORDER BY p.weight DESC LIMIT 30",
                                [.text(Self.match(phrase.split(separator: " ").map(String.init), prefix: false))], Self.place)
        return rows?.first { Words.split($0.name).joined(separator: " ") == phrase }
    }

    private static func match(_ words: [String], prefix: Bool) -> String {
        words.enumerated().map { i, w in "\"\(w.replacingOccurrences(of: "\"", with: ""))\"" + (prefix && i == words.count - 1 ? "*" : "") }.joined(separator: " ")
    }

    // MARK: Searching

    /// - Parameters:
    ///   - origin: where the person is, or looks.
    ///   - guess: the kinds that some words are close to, best first, from the device's language model.
    public func search(_ text: String, from origin: Coordinate, now: Date = Date(), zone: TimeZone = .current, limit: Int = 40,
                       guess: (String) -> [String] = { _ in [] }) -> [Hit] {
        var reading = read(text)
        let center = reading.town?.coordinate ?? origin
        let named = names(text, reading, from: center)
        var found: [Hit] = []
        if reading.kinds.isEmpty, reading.traits.isEmpty, !reading.rest.isEmpty, named.isEmpty || !named.contains(where: \.good) {
            // Whole words that nothing knows: ask what they're close to
            reading.kinds = guess(text)
            reading.rest = []
        }
        if reading.rest.isEmpty || !reading.kinds.isEmpty, !(reading.kinds.isEmpty && reading.traits.isEmpty) {
            found = kinds(reading, from: center, now: now, zone: zone)
        }
        // "Terminus" is a name. "Café" is a kind, though many names start with it, and a café may be called just that. A
        // place called "Bar" at the other end of town isn't what "bar" asks for, but a town called "Port" may be.
        let whole = Words.split(text).joined(separator: " ")
        let exact = named.filter { Words.split($0.hit.place.name).joined(separator: " ") == whole && !reading.kinds.contains($0.hit.place.kindID)
            && (reading.kinds.isEmpty || $0.hit.distance < 1000 || $0.hit.place.kind.group == "place") }
        let first = reading.kinds.isEmpty || !reading.rest.isEmpty ? named.map(\.hit) : reading.kinds.count > 0 && exact.isEmpty ? [] : exact.map(\.hit)
        let last = reading.kinds.isEmpty ? [] : reading.rest.isEmpty ? named.filter(\.good).prefix(10).map(\.hit) : []
        var seen: Set<String> = []
        var out = (first + found + last).filter { seen.insert($0.id).inserted }
        if reading.openNow { out = out.filter { $0.place.openingHours?.isOpen(at: now, in: zone) ?? false } }
        return Array(out.prefix(limit))
    }

    /// Search for a stop on the way: `distance` is how far a place is from the route.
    public func search(_ text: String, along path: Path, now: Date = Date(), zone: TimeZone = .current, limit: Int = 40,
                       guess: (String) -> [String] = { _ in [] }) -> [Hit] {
        // Each search finds what is close to one point, so look from a few points along the route
        let count = min(7, max(1, Int(path.length / 700)))
        let lists = (0 ... count).map { search(text, from: path.point(at: path.length * Double($0) / Double(count)), now: now, zone: zone, limit: limit, guess: guess) }
        var seen: Set<String> = [], out: [Hit] = []
        for i in 0 ..< limit {
            for list in lists where i < list.count && seen.insert(list[i].id).inserted {
                var hit = list[i]
                hit.distance = path.nearest(to: hit.place.coordinate)?.off ?? hit.distance
                out.append(hit)
            }
        }
        // For "café" the closest one is best, for a name the one that fits best
        if read(text).rest.isEmpty { return Array(out.sorted { $0.distance < $1.distance }.prefix(limit)) }
        let whole = Words.split(text)
        let isExact = Dictionary(grouping: out) { Words.split($0.place.name) == whole }
        return Array(((isExact[true] ?? []).sorted { $0.distance < $1.distance } + (isExact[false] ?? [])).prefix(limit))
    }

    private func kinds(_ reading: Reading, from center: Coordinate, now: Date, zone: TimeZone) -> [Hit] {
        let traits = Trait.all.filter { reading.traits.contains($0.id) }
        let wanted = reading.kinds.isEmpty ? traits.reduce(traits.first?.kinds ?? []) { all, t in all.filter(t.kinds.contains) } : reading.kinds
        let all = places(ofKinds: wanted.isEmpty ? traits.flatMap(\.kinds) : wanted)
        // The first kinds a word means count most: "books" is a bookshop before it's a library.
        let order = Dictionary(wanted.enumerated().map { ($1, $0) }, uniquingKeysWith: min)
        let scored = all.map { p -> (Hit, Int, Double) in
            let d = p.coordinate.distance(to: center)
            let has = traits.filter { $0.holds(p) }
            let nameHelps = reading.rest.isEmpty ? 0 : reading.rest.filter { Words.fold(p.name + " " + p.address).contains($0) }.count
            let effort = (d + 150) * (1 + 0.12 * Double(order[p.kindID] ?? 0)) / (1 + p.weight / 12)
            return (Hit(place: p, distance: d, why: has.map(\.label).joined(separator: ", ")), has.count + nameHelps, effort)
        }
        let need = traits.count + (reading.rest.isEmpty ? 0 : reading.rest.count)
        let full = scored.filter { $0.1 >= need }.sorted { $0.2 < $1.2 }.map(\.0)
        // Too few that fit everything: then the ones that fit most of it
        guard full.count < 3, need > 1 else { return full }
        return full + scored.filter { $0.1 < need && $0.1 > 0 }.sorted { ($1.1, $0.2) < ($0.1, $1.2) }.map(\.0).prefix(20)
    }

    private func names(_ text: String, _ reading: Reading, from center: Coordinate) -> [(hit: Hit, good: Bool)] {
        var words = Words.split(text)
        if words.count == 1, let w = words.first, w.count < 2 { return [] }
        if let town = reading.town { words = Array(words.dropLast(Words.split(town.name).count)) }
        let numbers = words.filter { $0.first?.isNumber == true && $0.count <= 5 }
        let letters = words.filter { !numbers.contains($0) }
        guard !words.isEmpty else { return [] }
        func ask(_ w: [String], _ more: String = "") -> [Place] {
            guard !w.isEmpty else { return [] }
            return (try? db.rows("SELECT \(Self.columns) FROM place_fts f JOIN place p ON p.id=f.rowid WHERE place_fts MATCH ? \(more) ORDER BY p.weight DESC LIMIT 400",
                                 [.text(Self.match(w, prefix: true))], Self.place)) ?? []
        }
        var out: [(Hit, Double, Bool)] = []
        // A house number on a street
        if !numbers.isEmpty, !letters.isEmpty {
            let rows = (try? db.rows("SELECT p.name,p.city,n.number,n.lat,n.lon FROM place_fts f JOIN place p ON p.id=f.rowid JOIN number n ON n.street=p.id WHERE place_fts MATCH ? AND p.kind='street' AND (n.number=? OR n.number LIKE ?) LIMIT 100",
                                     [.text(Self.match(letters, prefix: true)), .text(numbers[0]), .text(numbers[0] + "/%")]) { r in
                Place(id: Place.point(Coordinate(lat: r.double(3), lon: r.double(4))).id, name: r.text(0) + " " + r.text(2), kind: "address",
                      coordinate: Coordinate(lat: r.double(3), lon: r.double(4)), city: r.text(1))
            }) ?? []
            out += rows.map { p in
                let d = p.coordinate.distance(to: center)
                return (Hit(place: p, distance: d, why: ""), 30 - log2(1 + d / 1000) * 2, true)
            }
        }
        var rows = ask(words)
        let meaning = words.filter { !Words.empty.contains($0) }
        if rows.isEmpty, meaning.count < words.count { rows = ask(meaning) }
        if rows.isEmpty, !numbers.isEmpty { rows = ask(letters) }
        let whole = words.joined(separator: " ")
        for p in rows {
            let d = p.coordinate.distance(to: center), name = Words.split(p.name).joined(separator: " ")
            var score = p.weight - log2(1 + d / 1000) * 1.6
            let starts = name.hasPrefix(whole), good = starts || meaning.allSatisfy { (" " + name).contains(" " + $0) }
            if name == whole { score += 12 } else if starts { score += 6 } else if good { score += 3 } else { score -= 4 }
            out.append((Hit(place: p, distance: d, why: ""), score, good))
        }
        // One street has a row for each town; far ones only matter without a near one.
        return out.sorted { $0.1 > $1.1 }.prefix(60).map { ($0.0, $0.2) }
    }
}
