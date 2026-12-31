import Foundation

/// Everyone's reviews, from the list that pipeline/reviews.py makes.
public struct Reviews: Sendable {
    /// About 2 km from south to north.
    private struct Cell: Hashable {
        var y: Int, x: Int
        init(_ c: Coordinate) { (y, x) = (Int((c.lat * 50).rounded(.down)), Int((c.lon * 50).rounded(.down))) }
        var around: [Cell] { (-1 ... 1).flatMap { dy in (-1 ... 1).map { dx in var c = self; c.y += dy; c.x += dx; return c } } }
    }

    private var byPlace: [String: [Review]] = [:]
    /// The ones that say where their place is.
    private var byCell: [Cell: [Review]] = [:]

    public init() {}

    private struct List: Decodable {
        struct Cartes: Decodable { var id: String; var handle: String; var place: String; var text: String; var date: String; var pictures: [String]? }
        struct Mangrove: Decodable {
            var id: String; var at: [Double]; var name: String; var within: Double; var date: String
            var handle: String?; var place: String?; var stars: Int?; var text: String?; var pictures: [String]?; var license: String?
        }
        var reviews: [Cartes]
        var mangrove: [Mangrove]?
    }

    public init(list: Data) throws {
        let list = try JSONDecoder().decode(List.self, from: list.unpacked() ?? list)
        byPlace = Dictionary(grouping: list.reviews.compactMap { one in
            var review = Review(cartes: one.id, handle: one.handle, place: one.place, text: one.text, date: one.date)
            review?.pictures = (one.pictures ?? []).compactMap(URL.init(string:)).filter { $0.scheme == "https" }
            return review
        }, by: \.place)
        for one in list.mangrove ?? [] where one.at.count == 2 && abs(one.at[0]) <= 90 && abs(one.at[1]) <= 180 {
            var review = Review(source: .mangrove, id: one.id, handle: one.handle ?? "", place: one.place.flatMap { Review.canHave($0) ? $0 : nil } ?? "", text: one.text ?? "", date: Review.date(one.date))
            let c = Coordinate(lat: one.at[0], lon: one.at[1])
            (review.placeName, review.coordinate, review.within, review.license) = (one.name, c, one.within, one.license)
            review.stars = one.stars.map { min(5, max(1, $0)) }
            review.pictures = (one.pictures ?? []).compactMap(Mangrove.picture)
            byCell[Cell(c), default: []].append(review)
        }
    }

    /// The reviews of a place, newest first. One that its author sent twice is there once.
    public func about(_ place: Place) -> [Review] {
        guard place.isOnOpenStreetMap else { return [] }
        let near = Cell(place.coordinate).around.flatMap { byCell[$0] ?? [] }.filter { $0.isAbout(place) }
        // The one on Mangrove has the stars
        let others = (byPlace[place.id] ?? []).filter { r in !near.contains { !$0.text.isEmpty && $0.text == r.text.prefix($0.source.longest) } }
        var seen = Set<[String]>()
        return (near + others).sorted { $0.date > $1.date }.filter { $0.text.isEmpty || seen.insert([$0.handle, $0.text]).inserted }
    }

    /// The average of the stars and how many gave some, or nil when nobody did.
    public static func average(_ reviews: [Review]) -> (stars: Double, count: Int)? {
        let stars = reviews.compactMap(\.stars)
        return stars.isEmpty ? nil : (Double(stars.reduce(0, +)) / Double(stars.count), stars.count)
    }
}

extension Review {
    /// Whether it's about this place. A review on Mangrove is about a name at a position, and only some say the ID on
    /// OpenStreetMap. Better none than one of the place next door.
    public func isAbout(_ place: Place) -> Bool {
        guard let coordinate else { return self.place == place.id }
        let meters = coordinate.distance(to: place.coordinate)
        // A large place's middle can be far from where someone was. An ID can also be wrong
        if self.place == place.id { return meters < 1000 }
        guard meters < min(within, 300) + 100, !place.name.isEmpty else { return false }
        let here = Words.split(place.name), there = Words.split(placeName)
        if here.joined() == there.joined() { return !here.isEmpty }
        // “Pizzeria da Remo” is “Pizzeria Remo a Testaccio”, but neither “Hotel Remo” nor any other “Pizzeria”
        guard self.place.isEmpty, meters < 60 else { return false }
        let a = Set(here.filter { $0.count > 2 }).subtracting(Words.empty), b = Set(there.filter { $0.count > 2 }).subtracting(Words.empty)
        let (short, long) = a.count < b.count ? (a, b) : (b, a)
        return short.isSubset(of: long) && short.contains { !Words.kinds.contains($0) }
    }
}

extension Words {
    /// The words for kinds of places, such as “pizzeria”, which are no place's own name.
    static let kinds: Set<String> = Set(Kind.all.flatMap { [$0.label] + $0.words }.flatMap(split) + Trait.all.flatMap { Words.split($0.label) } + ["pizzeria", "ristorante", "trattoria", "osteria", "albergo", "auberge", "gelateria", "boulangerie", "camping"])
}
