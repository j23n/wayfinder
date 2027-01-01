import Foundation

/// A kind of place, such as a café or a pharmacy: how it's drawn, and the words people use for it.
/// Resources/kinds.json holds them all, and the pipeline sorts OpenStreetMap's places with the same file.
public struct Kind: Decodable, Hashable, Sendable, Identifiable {
    public let id: String
    public let label: String
    /// An SF Symbol.
    public let symbol: String
    public let group: String
    /// From 1, a landmark, to 10, a bench.
    public let rank: Int
    public let words: [String]

    public static let all: [Kind] = {
        guard let url = Bundle.module.url(forResource: "kinds", withExtension: "json"),
              let data = try? Data(contentsOf: url), let kinds = try? JSONDecoder().decode([Kind].self, from: data) else {
            assertionFailure("kinds.json is missing or broken")
            return []
        }
        return kinds + others
    }()

    private static let byID = Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })

    public static func named(_ id: String) -> Kind {
        byID[id] ?? Kind(id: id, label: "Place", symbol: "mappin", group: "place", rank: 9, words: [])
    }

    /// Settlements, streets and points that aren't in kinds.json, since nobody searches for them by kind.
    private static let others: [Kind] = [
        ("place:city", "City", "building.2"), ("place:town", "Town", "building.2"), ("place:village", "Village", "house"),
        ("place:borough", "District", "building.2"), ("place:suburb", "District", "building.2"), ("place:quarter", "District", "building.2"),
        ("place:neighbourhood", "Neighbourhood", "building.2"), ("place:hamlet", "Hamlet", "house"),
        ("place:locality", "Locality", "mappin"), ("place:square", "Square", "square.dashed"),
        ("street", "Street", "road.lanes"), ("address", "Address", "mappin"), ("point", "Point on the map", "mappin"),
    ].map { Kind(id: $0.0, label: $0.1, symbol: $0.2, group: "place", rank: 9, words: []) }
}

/// Something a person can ask of a place besides its kind, such as a terrace or being by the water.
public struct Trait: Sendable, Identifiable {
    public let id: String
    /// How a place that has it says so, such as "By the water".
    public let label: String
    let words: [String]
    /// The kinds it means on its own: "by the water" is a café, a bench or a park, not a dentist.
    let kinds: [String]
    let holds: @Sendable (Place) -> Bool

    static let nearWater = 1, inPark = 2, quiet = 4, view = 8

    static func flag(_ bit: Int) -> @Sendable (Place) -> Bool { { $0.flags & bit != 0 } }
    static func tag(_ key: String, _ values: String...) -> @Sendable (Place) -> Bool {
        { place in place.tags[key].map { v in values.contains { v.contains($0) } } ?? false }
    }

    private static let sitting = ["cafe", "restaurant", "bar", "pub", "ice_cream", "park", "picnic", "fast_food"]
    private static let eating = ["restaurant", "cafe", "fast_food"]

    public static let all: [Trait] = [
        Trait(id: "water", label: "By the water", words: ["by the water", "near the water", "near water", "by the river", "on the river", "riverside", "by the lake", "waterside", "waterfront", "by the canal", "au bord de l eau", "sul fiume", "am wasser"], kinds: sitting + ["swimming", "camping", "playground"], holds: flag(nearWater)),
        Trait(id: "park", label: "In a park", words: ["in a park", "in the park", "in the green", "in nature"], kinds: sitting + ["playground"], holds: flag(inPark)),
        Trait(id: "quiet", label: "Away from big roads", words: ["quiet", "calm", "peaceful", "tranquil", "calme", "tranquillo", "ruhig", "relaxing", "read", "reading", "work", "study"], kinds: ["cafe", "library", "park", "bookshop", "coworking"], holds: flag(quiet)),
        Trait(id: "view", label: "Has a view", words: ["with a view", "with view", "nice view", "great view", "vue", "avec vue", "con vista", "vista", "romantic"], kinds: ["viewpoint", "restaurant", "bar", "cafe"], holds: { $0.flags & view != 0 || $0.kind.id == "viewpoint" }),
        Trait(id: "terrace", label: "Seats outside", words: ["terrace", "terrasse", "terrazza", "outside", "outdoor", "outdoors", "outdoor seating", "sunny", "in the sun", "dehors", "all aperto", "dehor", "patio"], kinds: ["cafe", "restaurant", "bar"], holds: { ["yes", "terrace", "garden", "sidewalk", "pedestrian_zone", "patio"].contains($0.tags["outdoor_seating"] ?? "") }),
        Trait(id: "wifi", label: "Wi-Fi", words: ["wifi", "wi fi", "internet", "wlan"], kinds: ["cafe", "library", "coworking"], holds: tag("internet_access", "wlan", "yes", "wifi")),
        Trait(id: "wheelchair", label: "Wheelchair access", words: ["wheelchair", "accessible", "step free", "wheelchair accessible"], kinds: eating + ["museum", "toilets"], holds: tag("wheelchair", "yes", "designated")),
        Trait(id: "vegan", label: "Vegan food", words: ["vegan", "vegano", "vegana", "plant based"], kinds: eating, holds: { ["yes", "only"].contains($0.tags["diet:vegan"] ?? "") || $0.tags["cuisine"]?.contains("vegan") == true }),
        Trait(id: "vegetarian", label: "Vegetarian food", words: ["vegetarian", "veggie", "vegetarien", "vegetariano", "vegetarisch"], kinds: eating, holds: { ["yes", "only"].contains($0.tags["diet:vegetarian"] ?? "") || ["yes", "only"].contains($0.tags["diet:vegan"] ?? "") || $0.tags["cuisine"]?.contains("veg") == true }),
        Trait(id: "organic", label: "Organic", words: ["organic", "bio", "biologico"], kinds: ["greengrocer", "supermarket", "deli", "convenience", "restaurant"], holds: tag("organic", "yes", "only")),
        Trait(id: "dog", label: "Dogs allowed", words: ["dog", "dogs", "dog friendly", "with my dog", "chien", "cane"], kinds: sitting, holds: tag("dog", "yes", "leashed")),
        Trait(id: "free", label: "Free", words: ["free", "gratis", "gratuit", "gratuito", "for free", "no charge"], kinds: ["museum", "car_parking", "toilets", "swimming"], holds: tag("fee", "no")),
        Trait(id: "cool", label: "Air conditioned", words: ["air conditioned", "air conditioning", "aircon", "cool inside"], kinds: ["cafe", "restaurant", "library"], holds: tag("air_conditioning", "yes")),
    ] + [
        ("pizza", "Pizza", ["pizza", "pizzeria", "pizzas"]), ("japanese|sushi|ramen", "Japanese food", ["sushi", "japanese", "ramen", "japonais", "giapponese"]),
        ("indian", "Indian food", ["indian", "curry", "indiano", "indien"]), ("chinese", "Chinese food", ["chinese", "chinois", "cinese"]),
        ("thai", "Thai food", ["thai"]), ("vietnamese", "Vietnamese food", ["vietnamese", "pho"]), ("burger", "Burgers", ["burger", "burgers", "hamburger"]),
        ("fish|seafood", "Fish and seafood", ["fish", "seafood", "poisson", "pesce", "oysters"]), ("crepe", "Crêpes", ["crepe", "crepes", "creperie", "pancakes"]),
        ("french|regional|provencal", "French food", ["french", "provencal", "provencale"]), ("italian|pasta|regional|bolognese", "Italian food", ["italian", "pasta", "tagliatelle", "tortellini", "lasagne", "lasagna", "bolognese", "ragu"]),
        ("kebab|turkish", "Kebab", ["kebab", "doner", "turkish", "falafel"]), ("mexican|tacos", "Mexican food", ["mexican", "tacos", "burrito"]),
        ("greek", "Greek food", ["greek", "gyros"]), ("lebanese|arab|moroccan", "Middle Eastern food", ["lebanese", "moroccan", "couscous", "hummus", "arabic"]),
        ("steak|grill|barbecue|meat", "Grill", ["steak", "grill", "barbecue", "bbq", "bistecca"]), ("sandwich|piadina", "Sandwiches", ["sandwich", "sandwiches", "piadina", "panini", "panino"]),
    ].map { row in
        let cuisines = row.0.split(separator: "|").map(String.init)
        return Trait(id: "cuisine:" + cuisines[0], label: row.1, words: row.2, kinds: ["restaurant", "fast_food"], holds: { place in
            if let c = place.tags["cuisine"] { return cuisines.contains { c.contains($0) } }
            let name = Words.fold(place.name)
            return row.2.contains { name.contains($0) }
        })
    }
}

/// Comparing what people type with what the map says: no accents, no capitals, no punctuation.
public enum Words {
    private static let english = Locale(identifier: "en")

    public static func fold(_ s: String) -> String {
        // Most names are plain, and Foundation takes many times as long
        if s.utf8.allSatisfy({ $0 < 128 }) { return s.lowercased() }
        return s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: english).lowercased().replacingOccurrences(of: "ß", with: "ss")
    }

    public static func split(_ s: String) -> [String] {
        fold(s).split { !($0.isLetter || $0.isNumber) }.map(String.init)
    }

    /// Whether a town is called this, in words that `split` made and a space between them. Where people speak two languages,
    /// a name is often both: "Bolzano - Bozen", "Aosta / Aoste".
    static func isTown(_ name: String, called asked: String) -> Bool {
        let isIt = { (s: String) in split(s).joined(separator: " ") == asked }
        return isIt(name) || name.replacingOccurrences(of: " - ", with: "/").split(separator: "/").contains { isIt(String($0)) }
    }

    /// The question to a map's index for places that have all the words.
    ///
    /// - Parameter prefix: whether the last word may not be finished.
    static func match(_ words: [String], prefix: Bool) -> String {
        words.enumerated().map { i, word in
            let isOpen = prefix && i == words.count - 1
            let all = spellings(word.replacingOccurrences(of: "\"", with: ""), isOpen: isOpen).map { "\"\($0)\"" + (isOpen ? "*" : "") }
            return all.count == 1 ? all[0] : "(" + all.joined(separator: " OR ") + ")"
        }.joined(separator: " AND ")
    }

    /// An index has "straße" as it's written, and `fold` makes it "strasse". An unfinished "stras" can become either.
    private static func spellings(_ word: String, isOpen: Bool) -> [String] {
        var all = [word], i = 0
        if isOpen, word.count > 1, word.hasSuffix("s") { all.append(word.dropLast() + "ß") }
        // No real word has more of them than that
        while i < all.count, all.count < 8 {
            let one = all[i]
            var at = one.startIndex
            while let ss = one.range(of: "ss", range: at ..< one.endIndex) {
                let sharp = one.replacingCharacters(in: ss, with: "ß")
                if !all.contains(sharp) { all.append(sharp) }
                at = one.index(after: ss.lowerBound)
            }
            i += 1
        }
        return all
    }

    /// Words that carry no meaning of their own here.
    static let empty: Set<String> = [
        "a", "an", "the", "to", "in", "at", "on", "of", "by", "for", "with", "and", "or", "my", "me", "i", "im", "we", "us", "some", "any", "is", "it", "that", "can", "could", "want", "need",
        "where", "what", "which", "find", "show", "get", "go", "near", "nearby", "nearest", "closest", "close", "around", "here", "place", "places", "somewhere", "something", "spot", "good", "best", "nice", "great", "lovely", "cheap",
        "le", "la", "les", "un", "une", "des", "du", "de", "d", "l", "il", "lo", "gli", "i", "al", "alla", "con", "per", "di", "der", "die", "das", "ein", "eine", "ou", "où", "dove", "wo", "avec", "pour", "s", "re", "not", "far", "away", "from",
    ]
}
