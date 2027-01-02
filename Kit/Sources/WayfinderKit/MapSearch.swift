import Foundation

/// Search in all offline maps at once. What is near comes first, whichever map has it.
///
/// A question is read in two ways at once. Its words can name kinds and traits ("quiet café with a terrace"), which
/// kinds.json and Trait know in several languages, and they can be a name or an address ("Via Zamboni 33"). When neither
/// finds anything, the app's language model says which kinds the words are close to.
///
/// Distance counts in both. Any café will do, so for a kind only the ones within reach count. A name asks for one place,
/// which can be far away: it comes first when nothing near fits as well.
public struct MapSearch: Sendable {
    let maps: [PlaceIndex]

    public init(_ maps: [PlaceIndex]) { self.maps = maps }

    /// Farther than this, a place is no longer around here.
    private static let near = 50_000.0

    /// How far places of a kind can be when the closest one is this far away. Without a sauna here, the ones in the next
    /// city help, and the ones on another continent don't.
    private static func reach(_ closest: Double) -> Double { max(near, 5 * closest) }

    /// What a place's distance takes off its score. A landmark's weight is up to 17, and a whole name counts 12.
    private static func far(_ d: Double) -> Double { log2(1 + d / 1000) * 1.6 + (d > near ? 6 : 0) }

    public func read(_ text: String, from origin: Coordinate? = nil) -> Reading {
        PlaceIndex.read(text) { name, isSaid in
            let away = { (p: Place) in origin.map { p.coordinate.distance(to: $0) } ?? 0 }
            // Far away, "café central" isn't about a hamlet called Central
            let towns = atOnce(maps) { $0.towns(name) }.joined().filter { isSaid || away($0) <= Self.near || ["place:city", "place:town", "place:village"].contains($0.kindID) }
            let score = { (p: Place) in p.weight - Self.far(away(p)) }
            if let best = towns.max(by: { score($0) < score($1) }) { return best }
            // The map may have it under another name only: "Rome" is Roma
            guard !maps.isEmpty, let known = Towns.world?.search(name.split(separator: " ").map(String.init), from: origin).first, known.isExact,
                  maps.contains(where: { $0.home.contains(known.hit.place.coordinate) }) else { return nil }
            return known.hit.place
        }
    }

    /// - Parameters:
    ///   - origin: where the person is, or looks.
    ///   - guess: the kinds that some words are close to, best first, from the device's language model.
    /// - Returns: nothing when its task was cancelled.
    public func search(_ text: String, from origin: Coordinate, now: Date = Date(), zone: TimeZone = .current, limit: Int = 40,
                       guess: (String) -> [String] = { _ in [] }) -> [Hit] {
        guard !maps.isEmpty else { return [] }
        let address = Address(text).flatMap { $0.isPostal || $0.hasNumber ? $0 : nil }, atAddress = address.flatMap { find($0, from: origin) }
        if Task.isCancelled { return [] }
        var reading = read(text, from: origin)
        if let address, address.isPostal {
            if let atAddress { return [atAddress.hit] }
            // The town may not be finished. The words are never a kind of place.
            reading.words = Words.split(text)
            return Array(names(reading, from: origin).filter(\.good).map(\.hit).prefix(limit))
        }
        let center = reading.town?.coordinate ?? origin
        var named = names(reading, from: center)
        if Task.isCancelled { return [] }
        if reading.kinds.isEmpty, reading.traits.isEmpty, !reading.rest.isEmpty, !named.contains(where: \.good) {
            // Whole words that nothing knows: ask what they're close to
            reading.kinds = guess(text)
            reading.rest = []
        }
        let isKind = !(reading.kinds.isEmpty && reading.traits.isEmpty)
        let isOpen = { (p: Place) in !reading.openNow || p.openingHours?.isOpen(at: now, in: zone) ?? false }
        var found: [Hit] = []
        if isKind { found = kinds(reading, from: center, limit: limit, isOpen: isOpen) }
        let whole = Words.split(text).joined(separator: " ")
        let isTown = { (h: Hit) in h.place.kind.group == "place" && Words.isTown(h.place.name, called: whole) }
        if isKind, let closest = (found + named.map(\.hit)).map(\.distance).min() {
            named = named.filter { $0.hit.distance <= Self.reach(closest) || isTown($0.hit) }
        }
        // "Terminus" is a name. "Café" is a kind, though many names start with it, and a café may be called just that. A
        // place called "Bar" at the other end of town isn't what "bar" asks for, but a town called "Port" may be.
        let exact = named.filter { Words.split($0.hit.place.name).joined(separator: " ") == whole && !reading.kinds.contains($0.hit.place.kindID)
            && (!isKind || $0.hit.distance < 1000 || $0.hit.place.kind.group == "place") }
        var first = isKind && reading.rest.isEmpty ? exact : named
        // "Bar Roma" is also a bar's name. One around here comes before the bars in Rome.
        if reading.town != nil, isKind {
            var asked = reading
            (asked.town, asked.words) = (nil, Words.split(text))
            // But "Aosta station" isn't Milan's "Stazione Centrale - Piazza Duca d'Aosta"
            let isStation = reading.kinds.contains("station")
            first = names(asked, from: origin).filter { $0.good && $0.hit.distance <= Self.near && (!isStation || (" " + Words.split($0.hit.place.name).joined(separator: " ")).contains(" " + whole)) } + first
        }
        let last = isKind && reading.rest.isEmpty ? Array(named.filter(\.good).prefix(10)) : []
        var seen: Set<String> = []
        let before = ((atAddress.map { $0.isSure ? [$0.hit] : [] } ?? []) + first.map(\.hit)).filter { isOpen($0.place) }, after = last.map(\.hit).filter { isOpen($0.place) }
        return Array((before + found + after).filter { seen.insert($0.id).inserted }.prefix(limit))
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

    // MARK: Kinds

    private func kinds(_ reading: Reading, from center: Coordinate, limit: Int, isOpen: (Place) -> Bool) -> [Hit] {
        let traits = Trait.all.filter { reading.traits.contains($0.id) }
        let wanted = reading.kinds.isEmpty ? traits.reduce(traits.first?.kinds ?? []) { all, t in all.filter(t.kinds.contains) } : reading.kinds
        // The first kinds a word means count most: "books" is a bookshop before it's a library.
        let order = Dictionary(wanted.enumerated().map { ($1, $0) }, uniquingKeysWith: min)
        let need = traits.count + reading.rest.count
        var full: [(hit: Hit, effort: Double)] = [], part: [(hit: Hit, fits: Int, effort: Double)] = [], closest = Double.infinity
        // The closest map first. The others only matter while they can have something within reach.
        for (map, away) in maps.map({ ($0, $0.home.distance(to: center)) }).sorted(by: { $0.1 < $1.1 }) {
            if away > Self.reach(closest) || Task.isCancelled { break }
            let ranked = map.candidates(ofKinds: wanted.isEmpty ? traits.flatMap(\.kinds) : wanted).map { c -> (row: Int, distance: Double, effort: Double) in
                let d = c.coordinate.distance(to: center)
                return (c.row, d, (d + 150) * (1 + 0.12 * Double(order[c.kind] ?? 0)) / (1 + c.weight / 12))
            }.sorted { $0.effort < $1.effort }
            // Best first, and only as many as the list shows: reading all of a city's restaurants takes most of a search's time
            var start = 0, count = 0
            while start < ranked.count, count < limit, !Task.isCancelled {
                let some = ranked[start ..< min(ranked.count, start + (need == 0 ? limit : 200))]
                start += some.count
                for (p, r) in zip(map.places(inRows: some.map(\.row)), some) {
                    let has = traits.filter { $0.holds(p) }, fits = has.count + (reading.rest.isEmpty ? 0 : { let t = Words.fold(p.name + " " + p.address); return reading.rest.filter(t.contains).count }())
                    guard fits >= need || fits > 0, isOpen(p) else { continue }
                    let hit = Hit(place: p, distance: r.distance, why: has.map(\.label).joined(separator: ", "))
                    if fits >= need { full.append((hit, r.effort)); count += 1 } else { part.append((hit, fits, r.effort)) }
                    closest = min(closest, r.distance)
                }
            }
        }
        let reach = Self.reach(closest)
        let best = full.filter { $0.hit.distance <= reach }.sorted { $0.effort < $1.effort }.map(\.hit)
        // Too few that fit everything: then the ones that fit most of it
        guard best.count < 3, need > 1 else { return best }
        return best + part.filter { $0.hit.distance <= reach }.sorted { ($1.fits, $0.effort) < ($0.fits, $1.effort) }.map(\.hit).prefix(20)
    }

    // MARK: Names

    private func names(_ reading: Reading, from center: Coordinate) -> [(hit: Hit, good: Bool)] {
        let words = reading.words
        guard !words.isEmpty, words.count > 1 || words[0].count > 1 else { return [] }
        let numbers = words.filter { $0.first?.isNumber == true && $0.count <= 5 }
        let letters = words.filter { !numbers.contains($0) }, meaning = words.filter { !Words.empty.contains($0) }
        let whole = words.joined(separator: " ")

        // Each map's own answers, without the cost of waiting for the one before it
        typealias Address = (hit: Hit, score: Double)
        typealias Named = (map: Int, row: Int, distance: Double, score: Double, good: Bool)
        let all = atOnce(Array(maps.indices)) { i -> (addresses: [Address], found: [Named]) in
            let map = maps[i]
            var addresses: [Address] = [], found: [Named] = []
            if Task.isCancelled { return (addresses, found) }
            if let number = numbers.first, !letters.isEmpty {
                let street = letters.joined(separator: " ") + " "
                addresses += map.addresses(number, on: letters).map { p in
                    let d = p.coordinate.distance(to: center), isWhole = Words.split(p.name).joined(separator: " ").hasPrefix(street)
                    return (Hit(place: p, distance: d, why: ""), (isWhole ? 36 : 30) - Self.far(d) * 1.25)
                }
            }
            // The ones with the words in their name, and when those are few, also in their address
            func ask(_ w: [String]) -> [(row: Int, name: String, coordinate: Coordinate, score: Double)] {
                let score = { (weight: Double, at: Coordinate) in weight - Self.far(at.distance(to: center)) }
                let named = map.named(w, inName: true, count: 200, score: score)
                guard named.count < 40 else { return named }
                let known = Set(named.map(\.row))
                // Every museum on some Via in Bologna fits "via bologna", so an address counts far less than a name
                return named + map.named(w, inName: false, count: 200, score: { score($0, $1) - 8 }).filter { !known.contains($0.row) }
            }
            var rows = ask(words)
            if rows.isEmpty, meaning.count < words.count { rows = ask(meaning) }
            if rows.isEmpty, !numbers.isEmpty { rows = ask(letters) }
            for r in rows {
                let name = Words.split(r.name).joined(separator: " ")
                let starts = name.hasPrefix(whole), good = starts || meaning.allSatisfy { (" " + name).contains(" " + $0) }
                let fit: Double = name == whole ? 12 : starts ? 6 : good ? 3 : -4
                found.append((i, r.row, r.coordinate.distance(to: center), r.score + fit, good))
            }
            return (addresses, found)
        }
        if Task.isCancelled { return [] }
        // Only the best are read whole
        let addresses = all.flatMap(\.addresses), found = Array(all.flatMap(\.found).sorted { $0.score > $1.score }.prefix(60))
        // Each entrance of a house has its number on the map
        var houses: Set<[String]> = []
        var out = addresses.sorted { $0.score > $1.score }.filter { houses.insert([$0.hit.place.name, $0.hit.place.city]).inserted }.map { ($0.hit, $0.score, true) }
        for (i, some) in Dictionary(grouping: found, by: \.map) {
            for (p, r) in zip(maps[i].places(inRows: some.map(\.row)), some) { out.append((Hit(place: p, distance: r.distance, why: ""), r.score, r.good)) }
        }
        return out.sorted { $0.1 > $1.1 }.prefix(60).map { ($0.0, $0.2) }
    }
}
