import Foundation

/// A place that the person adds to OpenStreetMap, because the map doesn't have it.
public struct NewPlace: Codable, Hashable, Sendable, Identifiable {
    public var id = UUID()
    /// The place as the app shows it. Its ID is a point's until OpenStreetMap gives it one.
    public private(set) var place: Place
    /// Everything that OpenStreetMap gets.
    public let tags: [String: String]
    public var date = Date()

    /// What the app can ask about a place, as OpenStreetMap's keys. pipeline/placetypes.py has the same ones.
    public static let asks = ["name", "opening_hours", "phone", "website", "outdoor_seating", "internet_access", "wheelchair"]

    /// - Parameter values: what the person knows, by OpenStreetMap's keys. Only what the type asks for counts.
    public init(_ type: PlaceType, at coordinate: Coordinate, values: [String: String], street: String = "", city: String = "") {
        var known: [String: String] = [:]
        for key in type.asks {
            var value = (values[key] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if key == "website", !value.isEmpty, !value.contains("://") { value = "https://" + value }
            // OpenStreetMap takes no longer ones
            if !value.isEmpty { known[key] = String(String.UnicodeScalarView(value.unicodeScalars.prefix(255))) }
        }
        tags = type.tags.merging(known) { fixed, _ in fixed }
        // OpenStreetMap keeps seven digits
        let at = Coordinate(lat: (coordinate.lat * 1e7).rounded() / 1e7, lon: (coordinate.lon * 1e7).rounded() / 1e7)
        let plain = Place(id: Place.point(at).id, name: "", kind: type.kindID, coordinate: at, street: street, city: city)
        place = Fix(place: plain, tags: tags).applied(to: plain)
    }

    public var isSent: Bool { place.isOnOpenStreetMap }

    /// OpenStreetMap has it now.
    /// - Parameter osm: its ID there, such as n42.
    public mutating func sent(as osm: String) { place.id = osm }

    /// A correction to it went to OpenStreetMap too.
    public mutating func apply(_ fix: Fix) { if fix.place.id == place.id { place = fix.applied(to: place) } }

    /// Whether a map with data from a day, such as 2027-01-01, must have it, unless someone took it out again. The day after
    /// isn't enough, because the two days can be in different time zones.
    public func isOlder(thanMapOf day: String) -> Bool {
        guard let map = try? Date(day, strategy: .iso8601.year().month().day()) else { return false }
        return map.timeIntervalSince(date) > 86400
    }

    /// Whether a search is for it: for its name, or for what it is. The last word may not be finished.
    public func isCalled(_ text: String) -> Bool {
        let question = PlaceIndex.read(text), name = Words.split(place.name)
        func has(_ words: [String]) -> Bool { words.allSatisfy { word in name.contains { $0.hasPrefix(word) } } }
        if !question.words.isEmpty, has(question.words) { return true }
        return question.kinds.contains(place.kindID) && has(question.rest) && Trait.all.allSatisfy { !question.traits.contains($0.id) || $0.holds(place) }
    }

    // MARK: OpenStreetMap's API 0.6

    public var comment: String {
        let kind = place.kindLabel.lowercased()
        return place.name.isEmpty ? "Add \(kind)" : "Add \(kind) \(place.name)"
    }

    public func element(changeset: String) -> String {
        "<osm><node changeset=\"\(Fix.escape(changeset))\" lat=\"\(Self.degrees(place.coordinate.lat))\" lon=\"\(Self.degrees(place.coordinate.lon))\">"
            + tags.sorted { $0.key < $1.key }.map { "<tag k=\"\(Fix.escape($0.key))\" v=\"\(Fix.escape($0.value))\"/>" }.joined() + "</node></osm>"
    }

    private static func degrees(_ d: Double) -> String { String(format: "%.7f", locale: Locale(identifier: "en_US_POSIX"), d) }

    /// The area to ask OpenStreetMap about before it goes there, as west, south, east and north.
    public var around: String {
        let c = place.coordinate, b = Box(west: c.lon, south: c.lat, east: c.lon, north: c.lat).grown(byMeters: 75)
        return [b.west, b.south, b.east, b.north].map(Self.degrees).joined(separator: ",")
    }

    /// Whether OpenStreetMap already has the place. The app's map can be weeks old, and when the connection ends too early, the
    /// app doesn't learn that the place arrived.
    ///
    /// - Parameter json: what OpenStreetMap has in the area `around` it.
    /// - Returns: its ID there, such as n42, and whether this person added it.
    public func twin(in json: Data, of user: String) -> (id: String, isOwn: Bool)? {
        guard let root = try? JSONSerialization.jsonObject(with: json) as? [String: Any], let all = root["elements"] as? [[String: Any]] else { return nil }
        let what = tags.filter { !Self.asks.contains($0.key) }, name = Words.fold(place.name)
        let found = all.compactMap { e -> (id: String, isOwn: Bool)? in
            guard let type = e["type"] as? String, let number = (e["id"] as? NSNumber)?.int64Value, let has = e["tags"] as? [String: String],
                  what.contains(where: { has[$0.key] == $0.value }), Words.fold(has["name"] ?? "") == name else { return nil }
            if name.isEmpty {
                // Two benches can be close together
                guard let lat = (e["lat"] as? NSNumber)?.doubleValue, let lon = (e["lon"] as? NSNumber)?.doubleValue,
                      Coordinate(lat: lat, lon: lon).distance(to: place.coordinate) < 3 else { return nil }
            }
            return (type.prefix(1) + String(number), e["user"] as? String == user)
        }
        return found.first { $0.isOwn } ?? found.first
    }
}
