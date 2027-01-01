import Foundation

/// A postal address as other apps write it, such as "Via Zamboni 33, 40126 Bologna BO, Italy".
struct Address {
    /// The words between the commas, without post codes and the country: the street with its number, and then the town.
    /// A name can come before them.
    private(set) var parts: [[String]]
    /// Whether it has a post code or a country. Then it can't be a name or a kind of place.
    private(set) var isPostal = false

    /// Nil for a text that isn't one.
    init?(_ text: String) {
        // "D-10115 Berlin"
        let plain = text.replacing(/\b[A-Za-z]{1,2}-(?=[0-9]{4,5}\b)/, with: "")
        var hasPostCode = false
        parts = []
        for part in plain.split(whereSeparator: { $0 == "," || $0 == ";" || $0.isNewline }).map({ Words.split(String($0)) }) where !part.isEmpty {
            if let i = Self.postCode(in: part, isFirst: parts.isEmpty) {
                (isPostal, hasPostCode) = (true, true)
                parts += [Array(part[..<i]), Array(part[(i + 1)...])].filter { !$0.isEmpty }
            } else if let last = parts.last, part.count <= 2, Self.isNumber(part[0]), !last.contains(where: Self.isNumber) {
                // "Via Zamboni, 33"
                parts[parts.count - 1] += part
            } else { parts.append(part) }
        }
        if parts.count > 1, let last = parts.last {
            if Self.countries.contains(last.joined(separator: " ")) {
                isPostal = true
                parts.removeLast()
            } else if isPostal, let n = (1 ..< max(1, min(5, last.count))).last(where: { Self.countries.contains(last.suffix($0).joined(separator: " ")) }) {
                // "40126 Bologna Italy"
                parts[parts.count - 1].removeLast(n)
            }
        }
        // "Milan, Italy" is a town, which every search finds
        guard parts.count > 1 || parts.count == 1 && isPostal && (hasPostCode || hasNumber) else { return nil }
    }

    /// Whether it says which house. Without one, "café, Bologna" is no address.
    var hasNumber: Bool { parts.contains { $0.contains(where: Self.isNumber) } }

    private static func isNumber(_ word: String) -> Bool { word.first?.isNumber == true }

    /// A street's number can have four digits, too: then it's the last word, or the first one of all.
    private static func postCode(in part: [String], isFirst: Bool) -> Int? {
        part.indices.last { i in
            guard (4 ... 6).contains(part[i].count), part[i].allSatisfy(\.isNumber) else { return false }
            // "40126 Bologna", but "12345 Main Street North"
            if i == 0 { return !isFirst || part[i].count == 5 && part.count == 2 }
            return part[i].count > 4 || i < part.count - 1
        }
    }

    /// The countries' names in the languages that addresses here are mostly in.
    private static let countries: Set<String> = {
        let codes = Locale.Region.isoRegions.map(\.identifier).filter { $0.count == 2 && $0.allSatisfy(\.isLetter) }
        var out: Set<String> = ["usa", "uk"]
        for language in ["en", "it", "fr", "de", "es", "nl", "pt"] {
            let locale = Locale(identifier: language)
            for code in codes { if let name = locale.localizedString(forRegionCode: code) { out.insert(Words.split(name).joined(separator: " ")) } }
        }
        return out
    }()

    /// A house in a street. Its number can be written in several ways on the map, the likeliest first.
    struct House {
        var numbers: [String]
        var street: [String]
    }

    /// What a part can mean: "12 Rue du 8 Mai 1945" has its number at the start, and "Via 4 Novembre 12" at the end.
    static func houses(_ part: [String]) -> [House] {
        var out: [House] = []
        let isMore = { (w: String) in ["bis", "ter", "quater"].contains(w) || w.count == 1 && w.allSatisfy(\.isLetter) }
        if let first = part.first, isNumber(first), part.count > 1 {
            let more = part.count > 2 && isMore(part[1]) ? part[1] : nil
            out.append(House(numbers: numbers(first, more), street: Array(part.dropFirst(more == nil ? 1 : 2))))
        }
        if var i = part.lastIndex(where: isNumber), i > 0, part[(i + 1)...].allSatisfy(isMore), part.count - i <= 2 {
            // "33-35" and "33/2"
            if i > 1, isNumber(part[i - 1]) { i -= 1 }
            out.append(House(numbers: numbers(part[i], i + 1 < part.count ? part[i + 1] : nil), street: Array(part[..<i])))
        }
        return out
    }

    private static func numbers(_ word: String, _ more: String?) -> [String] {
        let digits = String(word.prefix(while: \.isNumber)), rest = word.count > digits.count ? String(word.dropFirst(digits.count)) : more
        guard let rest, !rest.isEmpty else { return [digits] }
        return [digits + "/" + rest] + (rest.allSatisfy(\.isLetter) ? [digits + rest] : []) + [digits + " " + rest, digits]
    }
}

extension MapSearch {
    /// The one place that an address is about. Nil when that isn't clear, or when no map has it.
    public func place(at address: String, from origin: Coordinate) -> Place? {
        guard let address = Address(address), let found = find(address, from: origin), found.isSure else { return nil }
        return found.hit.place
    }

    /// What is at an address, and whether it's exactly that. Else it's something like it, such as the street without the house.
    func find(_ address: Address, from origin: Coordinate) -> (hit: Hit, isSure: Bool)? {
        let parts = address.parts, towns = parts.enumerated().dropFirst().map { (part: $0.offset, places: self.towns(startingIn: $0.element)) }.filter { !$0.places.isEmpty }
        if parts.count == 1, !address.hasNumber, let town = self.towns(startingIn: parts[0]).max(by: { $0.weight < $1.weight }), Words.split(town.name).count >= parts[0].count - 1 {
            return (Hit(place: town, distance: town.coordinate.distance(to: origin), why: ""), true)
        }
        // The same street in another town is no help
        guard !towns.isEmpty || parts.count == 1 else { return nil }
        let names = towns.map { Set($0.places.map { Words.split($0.name) }) }
        /// Which of the towns has a place that an address's part is about. The first one is the smallest: "Calderino, Bologna".
        func town(of city: String, _ c: Coordinate, after part: Int) -> Int? {
            if towns.isEmpty { return 0 }
            let city = Words.split(city)
            return towns.indices.first { i in towns[i].part > part && (names[i].contains(city) || towns[i].places.contains { $0.coordinate.distance(to: c) < 3000 }) }
        }
        func away(_ c: Coordinate) -> Double { towns.flatMap(\.places).map { $0.coordinate.distance(to: c) }.min() ?? c.distance(to: origin) }
        func hit(_ p: Place) -> Hit { Hit(place: p, distance: p.coordinate.distance(to: origin), why: "") }

        /// "Piazza Verdi" is clear when Piazza Giuseppe Verdi is the town's only street with these words.
        func isOnlyStreet(_ words: [String], after part: Int) -> Bool {
            let streets = maps.flatMap { $0.streets(words) }.filter { town(of: $0.city, $0.coordinate, after: part) != nil }.map { Words.split($0.name) }
            return Set(streets).count == 1 && Set(words).isSubset(of: streets[0])
        }

        for (i, part) in parts.enumerated() {
            var best: (place: Place, street: [String], rank: (Int, Int, Int, Double))?
            for house in Address.houses(part) {
                for (n, number) in house.numbers.enumerated() {
                    for p in maps.flatMap({ $0.addresses(number, on: house.street) }) {
                        guard let t = town(of: p.city, p.coordinate, after: i) else { continue }
                        // The number comes right after the whole name: "Via Roma 5" isn't at Via Roma Antica 5
                        let name = Words.split(p.name), isWhole = name.starts(with: house.street) && name.dropFirst(house.street.count).first?.first?.isNumber == true
                        let rank = (t, isWhole ? 0 : 1, n, away(p.coordinate))
                        if best.map({ rank < $0.rank }) ?? true { best = (p, house.street, rank) }
                    }
                }
            }
            guard let best else { continue }
            // "Osteria del Sole, Vicolo Ranocchi 1": the place with the name, when it's there
            let there = i == 0 ? nil : maps.lazy.compactMap { map in
                map.named(parts[0], inName: true, count: 1) { -$1.distance(to: best.place.coordinate) }.first.flatMap { $0.coordinate.distance(to: best.place.coordinate) < 150 ? map.places(inRows: [$0.row]).first : nil }
            }.first
            return (hit(there ?? best.place), !towns.isEmpty && (best.rank.1 == 0 || isOnlyStreet(best.street, after: i)))
        }

        // No such house on the map: a place or a street with the name
        for (i, part) in parts.enumerated() {
            for words in [part] + Address.houses(part).map(\.street) {
                var found: [(place: Place, isWhole: Bool, rank: (Int, Int, Double))] = []
                for map in maps {
                    for p in map.places(inRows: map.named(words, inName: true, count: 50) { -away($1) }.map(\.row)) {
                        guard let t = town(of: p.city, p.coordinate, after: i) else { continue }
                        let isWhole = Words.split(p.name) == words
                        found.append((p, isWhole, (t, isWhole ? 0 : 1, away(p.coordinate))))
                    }
                }
                guard let best = found.min(by: { $0.rank < $1.rank }) else { continue }
                // "Café, Bologna" isn't about the one that's called just that, and a shop that the town has twice isn't clear
                let reading = PlaceIndex.read(words.joined(separator: " ")), isKind = reading.rest.isEmpty && !reading.kinds.isEmpty
                let isOnly = found.allSatisfy { !$0.isWhole || $0.place.coordinate.distance(to: best.place.coordinate) < 500 }
                return (hit(best.place), i == 0 && best.isWhole && words == part && isOnly && !isKind && !towns.isEmpty)
            }
        }
        return nil
    }

    /// The towns whose name a part of an address starts with, such as "Bologna BO". The world's towns know that Rome is Roma.
    private func towns(startingIn part: [String]) -> [Place] {
        guard !part.contains(where: { $0.first?.isNumber == true }) else { return [] }
        for n in stride(from: min(6, part.count), through: 1, by: -1) {
            let words = Array(part.prefix(n)), own = maps.flatMap { $0.towns(words.joined(separator: " ")) }
            if !own.isEmpty { return own }
            if let known = Towns.world?.town(named: words) { return [known.place] }
        }
        return []
    }
}

extension Towns {
    /// The largest town with exactly this name.
    func town(named words: [String], from origin: Coordinate? = nil) -> Hit? { search(words, from: origin).first { $0.isExact }?.hit }

    /// The town of an address that no map has.
    func town(of address: Address, from origin: Coordinate?) -> Hit? {
        for part in address.parts.dropFirst(address.parts.count > 1 ? 1 : 0) where !part.contains(where: { $0.first?.isNumber == true }) {
            for n in stride(from: min(6, part.count), through: 1, by: -1) { if let town = town(named: Array(part.prefix(n)), from: origin) { return town } }
        }
        return nil
    }
}
