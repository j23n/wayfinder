import Foundation

/// What a new place can be, such as a bakery or a bench, with OpenStreetMap's tags for it. There are more of them than
/// kinds: a florist and a toy store are both a `Kind` "shop". pipeline/placetypes.py makes Resources/types.json from
/// the presets of OpenStreetMap's own editor.
public struct PlaceType: Codable, Hashable, Sendable, Identifiable {
    public let id: String
    public let label: String
    public let kindID: String
    public let tags: [String: String]
    /// The keys that the app asks for, of `NewPlace.asks`.
    public let asks: [String]
    let words: [String]

    enum CodingKeys: String, CodingKey { case id, label, kindID = "kind", tags, asks, words }

    public var kind: Kind { Kind.named(kindID) }

    /// Whether it can't be added without a name. A shop has one, but a playground may not.
    public var needsName: Bool { asks.contains("name") && ["food", "shop", "culture", "lodging", "health"].contains(kind.group) }

    public static let all: [PlaceType] = {
        guard let url = Bundle.module.url(forResource: "types", withExtension: "json"),
              let data = try? Data(contentsOf: url), let types = try? JSONDecoder().decode([PlaceType].self, from: data) else {
            assertionFailure("types.json is missing or broken")
            return []
        }
        return types
    }()

    /// What people add most, for before they search.
    public static let common: [PlaceType] = [
        "amenity/cafe", "amenity/restaurant", "amenity/bar", "shop/bakery", "shop/supermarket", "shop/hairdresser", "amenity/pharmacy",
        "amenity/toilets", "amenity/drinking_water", "amenity/bench", "amenity/bicycle_parking",
    ].compactMap { id in all.first { $0.id == id } }

    private static let folded: [(type: PlaceType, label: [String], words: [[String]])] = all.map { ($0, Words.split($0.label), $0.words.map(Words.split)) }

    /// The types whose label or other words have all the words of a text. The last one may not be finished.
    public static func search(_ text: String) -> [PlaceType] {
        let asked = Words.split(text)
        guard !asked.isEmpty else { return common }
        func has(_ all: [String]) -> Bool { asked.allSatisfy { word in all.contains { $0.hasPrefix(word) } } }
        return folded.enumerated().compactMap { i, one -> (rank: Int, at: Int, type: PlaceType)? in
            let isLabel = has(one.label)
            guard isLabel || one.words.contains(where: has) else { return nil }
            // First what is called that, then what starts with it, then what has it somewhere. Among those, plain ones first
            let rank = one.label == asked ? 0 : isLabel && one.label.first?.hasPrefix(asked[0]) == true ? 1 : one.words.contains(asked) ? 2 : isLabel ? 3 : 4
            return (rank * 10 + min(9, one.type.tags.count), i, one.type)
        }.sorted { ($0.rank, $0.at) < ($1.rank, $1.at) }.map(\.type)
    }
}
