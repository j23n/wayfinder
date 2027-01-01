import Foundation

/// The world's cities and towns, for finding places that no offline map on the device has.
///
/// Resources/towns.sqlite comes with the app, and pipeline/towns.py makes it. Its rows are numbered by population.
public final class Towns: Sendable {
    public static let world: Towns? = Bundle.module.url(forResource: "towns", withExtension: "sqlite").flatMap { try? Towns(file: $0) }

    /// A town, and whether one of its names is exactly what was asked for.
    struct Found {
        var hit: Hit
        var isExact: Bool
        var population: Int
    }

    private let db: Database
    private static let countries = Locale(identifier: "en_US")

    public init(file: URL) throws {
        db = try Database(readOnly: file)
        _ = try db.rows("SELECT id FROM town LIMIT 1") { $0.int(0) }
    }

    /// Adds towns to what the maps found.
    ///
    /// - Parameters:
    ///   - text: what the person asked for.
    ///   - reading: what it came down to. "Bar" is a kind of place before it's a town in Montenegro.
    ///   - origin: where distances are measured from, if that's known.
    ///   - maps: the areas with an offline map. The map has its own towns there.
    public func add(to found: [Hit], asked text: String, reading: Reading, from origin: Coordinate?, outside maps: [PackInfo]) -> [Hit] {
        // An address that no map has: its town offers the map
        if let address = Address(text), address.isPostal { return found.isEmpty ? [town(of: address, from: origin)].compactMap(\.self) : found }
        // "Restaurant in Florence" and "restaurant Florence" find Florence when no map has it
        let isInside = !(reading.kinds.isEmpty && reading.traits.isEmpty) && !reading.rest.isEmpty && Words.split(text) != reading.rest
        let words = isInside ? reading.rest : Words.split(text)
        let asked = words.joined(separator: " ")
        let all = search(words, from: origin), isMapped = { (t: Found) in maps.contains { $0.contains(t.hit.place.coordinate) } }
        var towns = all.filter { !isMapped($0) }
        // A map may have its town under another name only: "Rome" is Roma, not Rome in New York
        if reading.kinds.isEmpty, let own = all.first, own.isExact, isMapped(own) {
            var hit = found.first { $0.id == own.hit.id } ?? own.hit
            hit.why = own.hit.why
            return [hit] + found.filter { $0.id != hit.id } + towns.prefix(found.count < 10 ? 5 : 2).map(\.hit)
        }
        // "Flor" may become a florist or Florence. Without anything else, the towns help more than nothing.
        if !reading.kinds.isEmpty, reading.rest.isEmpty || !found.isEmpty { towns = towns.filter(\.isExact) }
        // "Hotel Paris" is a hotel here or one in Paris, and hardly one in Paris, Texas
        if isInside { return found + towns.filter { found.isEmpty || $0.isExact && $0.population >= 100_000 }.prefix(found.isEmpty ? 3 : 1).map(\.hit) }
        guard !found.isEmpty else { return towns.prefix(10).map(\.hit) }

        let isKnown = found.contains { Words.split($0.place.name).joined(separator: " ") == asked }
        let isSettlement = found.first.map { $0.place.kindID.hasPrefix("place:") && Words.isTown($0.place.name, called: asked) } ?? false
        var hits = found
        if reading.kinds.isEmpty, !isSettlement, let best = towns.first, best.population >= 100_000 || best.isExact && !isKnown {
            // While a name is still being typed, the places nearby come first: "San Pietro" is a church here, and the start of Saint Petersburg's Italian name
            hits.insert(best.hit, at: best.isExact ? 0 : min(3, hits.count))
            towns.removeFirst()
        }
        return hits + towns.prefix(found.count < 10 ? 5 : 2).map(\.hit)
    }

    /// The towns with a name that has all the words, best first. The last word may not be finished.
    func search(_ words: [String], from origin: Coordinate?) -> [Found] {
        guard let last = words.last, words.count > 1 || last.count > 1 || last.unicodeScalars.allSatisfy({ $0.value > 0x2E80 }) else { return [] }
        let asked = words.joined(separator: " ")
        // Whole words on their own first: a small town would drown among the larger ones that only start like it.
        var seen: Set<Int> = [], out: [(Found, Double)] = []
        for question in [Words.match(words, prefix: false), Words.match(words, prefix: true)] {
            for (id, town) in ask(question, asked, from: origin) where seen.insert(id).inserted {
                let score = log2(Double(max(town.population, 500))) + (town.isExact ? 8 : 0) - log2(1 + town.hit.distance / 100_000)
                out.append((town, score))
            }
        }
        // "Milan, Italy" or "Springfield Illinois"
        if !out.contains(where: { $0.0.isExact }) {
            for n in words.indices.dropFirst() {
                for (id, town) in ask(Words.match(Array(words[..<n]), prefix: false), words[..<n].joined(separator: " "), in: words[n...].joined(separator: " "), from: origin) where town.isExact {
                    // It may be among the others, as one that isn't exact
                    if !seen.insert(id).inserted { out.removeAll { $0.0.hit.id == town.hit.id } }
                    out.append((town, log2(Double(max(town.population, 500))) + 8 - log2(1 + town.hit.distance / 100_000)))
                }
            }
        }
        return out.sorted { $0.1 > $1.1 }.map(\.0)
    }

    /// Whether a country or a region in it starts like some text. A country can have its name in English or in its own language,
    /// or its code, such as "DE".
    private static func isArea(_ text: String, region: String, country: String) -> Bool {
        let own = Locale(identifier: Locale.Language(identifier: "und-" + country).maximalIdentifier)
        let names = [region, countries.localizedString(forRegionCode: country), own.localizedString(forRegionCode: country)].compactMap(\.self)
        return names.contains { Words.split($0).joined(separator: " ").hasPrefix(text) } || ([country.lowercased()] + (codes[country] ?? [])).contains(text)
    }

    private static let codes = ["GB": ["uk"], "US": ["usa"]]

    /// - Parameter area: the start of the name of the region or country that the towns have to be in.
    private func ask(_ question: String, _ asked: String, in area: String? = nil, from origin: Coordinate?) -> [(Int, Found)] {
        let sql = """
            SELECT t.id,t.osm,t.name,t.others,t.kind,t.population,t.lat,t.lon,a.region,a.country
            FROM (SELECT rowid AS id FROM town_fts WHERE town_fts MATCH ? ORDER BY rowid LIMIT 60) f JOIN town t ON t.id=f.id JOIN area a ON a.id=t.area
            """
        return (try? db.rows(sql, [.text(question)]) { r -> (Int, Found)? in
            if let area, !Self.isArea(area, region: r.text(8), country: r.text(9)) { return nil }
            let c = Coordinate(lat: Double(r.int(6)) / 10000, lon: Double(r.int(7)) / 10000), name = r.text(2), osm = r.text(1)
            let fold = { (s: String) in Words.split(s).joined(separator: " ") }
            let others = r.text(3).split(separator: "\n").map(String.init), isNamed = (" " + fold(name)).contains(" " + asked)
            // Which of its other names answers the question. "Milan" is all of Milano's English name, and the start of its own
            let other = fold(name) == asked ? nil : others.first { fold($0) == asked } ?? (isNamed ? nil : others.first { fold($0).hasPrefix(asked) })
            let country = Self.countries.localizedString(forRegionCode: r.text(9)) ?? "", region = r.text(8) == name ? "" : r.text(8)
            let place = Place(id: osm.isEmpty ? Place.point(c).id : osm, name: name, kind: "place:" + r.text(4), coordinate: c,
                              city: [region, country].filter { !$0.isEmpty }.joined(separator: ", "), weight: log2(Double(r.int(5) + 1)))
            return (r.int(0), Found(hit: Hit(place: place, distance: origin.map { c.distance(to: $0) } ?? 0, why: other.map { "Also called \($0)" } ?? ""),
                                    isExact: fold(name) == asked || other.map { fold($0) == asked } ?? false, population: r.int(5)))
        })?.compactMap(\.self) ?? []
    }
}
