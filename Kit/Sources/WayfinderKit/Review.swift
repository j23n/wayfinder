import Foundation

/// What someone wrote about a place. It's signed with the key of their own account, in one of two open formats that
/// other people's apps read and write too: that of cartes.app or that of Mangrove.
public struct Review: Codable, Hashable, Sendable, Identifiable {
    public enum Source: String, Codable, Hashable, Sendable, CaseIterable {
        /// A record in an AT Protocol account. It has a text and a place's ID, but no stars.
        case cartes = "cartes.app"
        /// Text, stars and pictures, about a name at a position. `Mangrove` has its format.
        case mangrove = "Mangrove"
    }

    public static let collection = "app.cartes.comment"

    public var source: Source
    /// at://did/collection/key, or the signature on Mangrove. Empty before it's posted.
    public var id: String
    /// The author's permanent ID, where it's known, and the name they go by.
    public var author: String
    public var handle: String
    /// The place on OpenStreetMap, such as n42. Not every review on Mangrove says it.
    public var place: String
    /// What the place is called, where that's known.
    public var placeName: String
    /// Where the place is, for Mangrove, and how many meters it can be off.
    public var coordinate: Coordinate?
    public var within: Double
    /// From 1 to 5.
    public var stars: Int?
    public var text: String
    public var pictures: [URL]
    public var date: Date
    /// Where it isn't the license that its source usually has.
    public var license: String?

    public init(source: Source = .cartes, author: String = "", handle: String, place: Place, stars: Int? = nil, text: String, pictures: [URL] = [], date: Date = Date()) {
        self.init(source: source, id: "", author: author, handle: handle, place: place.id, text: text, date: date)
        placeName = place.title
        if source == .mangrove { (coordinate, self.stars, self.pictures) = (place.coordinate, stars.map { min(5, max(1, $0)) }, pictures) }
    }

    init(source: Source, id: String, author: String = "", handle: String, place: String, text: String, date: Date) {
        (self.source, self.id, self.author, self.handle, self.place) = (source, id, author, handle, place)
        (placeName, coordinate, within, stars, pictures, license) = ("", nil, 30, nil, [], nil)
        (self.text, self.date) = (String(text.trimmingCharacters(in: .whitespacesAndNewlines).unicodeScalars.prefix(source.longest)), min(date, Date()))
    }

    /// Anyone could have written this, so nothing in it can be taken for granted.
    init?(cartes id: String, handle: String, place: String, text: String, date: String) {
        let parts = id.split(separator: "/")
        guard id.hasPrefix("at://"), parts.count == 4, parts[2] == Self.collection, Self.canHave(place) else { return nil }
        self.init(source: .cartes, id: id, author: String(parts[1]), handle: handle, place: place, text: text, date: Self.date(date))
        guard !self.text.isEmpty else { return nil }
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        source = try c.decodeIfPresent(Source.self, forKey: .source) ?? .cartes
        id = try c.decode(String.self, forKey: .id)
        author = try c.decode(String.self, forKey: .author)
        handle = try c.decode(String.self, forKey: .handle)
        place = try c.decode(String.self, forKey: .place)
        placeName = try c.decode(String.self, forKey: .placeName)
        coordinate = try c.decodeIfPresent(Coordinate.self, forKey: .coordinate)
        within = try c.decodeIfPresent(Double.self, forKey: .within) ?? 30
        stars = try c.decodeIfPresent(Int.self, forKey: .stars)
        text = try c.decode(String.self, forKey: .text)
        pictures = try c.decodeIfPresent([URL].self, forKey: .pictures) ?? []
        date = try c.decode(Date.self, forKey: .date)
        license = try c.decodeIfPresent(String.self, forKey: .license)
    }

    /// The last part of the address of its record.
    public var key: String { id.split(separator: "/").last.map(String.init) ?? "" }
    /// What everyone's list calls it, which has only the start of Mangrove's signatures.
    public var listID: String { source == .mangrove ? String(id.prefix(12)) : id }

    /// Only what's on OpenStreetMap has reviews, such as n42.
    public static func canHave(_ place: String) -> Bool {
        place.first.map { "nwr".contains($0) } == true && place.count > 1 && place.dropFirst().allSatisfy { $0.isASCII && $0.isNumber }
    }

    static func date(_ text: String) -> Date {
        (try? text.contains(".") ? Date(text, strategy: .iso8601.year().month().day().time(includingFractionalSeconds: true)) : Date(text, strategy: .iso8601)) ?? .distantPast
    }

    // MARK: The record of cartes.app

    private struct Record: Codable {
        var type = Review.collection
        var osmCode: String
        var text: String
        var createdAt: String
        /// The server that the account is on.
        var endpoint: String?
        var license: String?
        enum CodingKeys: String, CodingKey { case type = "$type", osmCode, text, createdAt, endpoint, license }
    }

    public enum Problem: Error { case notAPlace, nothingInIt }

    /// The record, as JSON.
    public func record(server: URL) throws -> Data {
        guard Self.canHave(place) else { throw Problem.notAPlace }
        guard !text.isEmpty else { throw Problem.nothingInIt }
        let style = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        return try JSONEncoder().encode(Record(osmCode: place, text: text, createdAt: date.formatted(style), endpoint: server.absoluteString, license: "ODbL"))
    }

    public init?(id: String, record: Data, handle: String) {
        guard let r = try? JSONDecoder().decode(Record.self, from: record), r.type == Self.collection else { return nil }
        self.init(cartes: id, handle: handle, place: r.osmCode, text: r.text, date: r.createdAt)
    }
}

extension Review.Source {
    /// How long a text can be, in Unicode's code points.
    public var longest: Int { self == .mangrove ? 1000 : 3000 }
}

/// A correction to a place's information, for OpenStreetMap.
public struct Fix: Codable, Hashable, Sendable, Identifiable {
    public var id = UUID()
    public var place: Place
    /// OpenStreetMap's keys with their new values. An empty value removes the key.
    public var tags: [String: String]
    /// The place isn't there any more. That goes to a mapper as a note, who checks it.
    public var isClosed: Bool
    public var date = Date()

    public init(place: Place, tags: [String: String] = [:], isClosed: Bool = false) {
        (self.place, self.tags, self.isClosed) = (place, tags, isClosed)
    }

    /// The place as it is with the correction.
    public func applied(to place: Place) -> Place {
        var p = place
        for (key, value) in tags {
            switch key {
            case "name": p.name = value
            case "opening_hours": p.hours = value
            case "phone", "contact:phone": p.phone = value
            case "website", "contact:website": p.website = value
            default: p.tags[key] = value.isEmpty ? nil : value
            }
        }
        return p
    }

    public var note: String { "\(place.title) seems to have closed for good. Reported with Wayfinder." }

    // MARK: OpenStreetMap's API 0.6

    public static func changeset(comment: String, version: String) -> String {
        "<osm><changeset><tag k=\"created_by\" v=\"\(escape("Wayfinder " + version))\"/><tag k=\"comment\" v=\"\(escape(comment))\"/></changeset></osm>"
    }

    /// The element with the correction in it, from what OpenStreetMap has now. Nil when it's gone, or nothing would change.
    public func element(from json: Data, changeset: String) -> String? {
        guard let root = try? JSONSerialization.jsonObject(with: json) as? [String: Any], let e = (root["elements"] as? [[String: Any]])?.first,
              let type = e["type"] as? String, let id = (e["id"] as? NSNumber)?.int64Value, let version = (e["version"] as? NSNumber)?.intValue, e["visible"] as? Bool ?? true else { return nil }
        let old = e["tags"] as? [String: String] ?? [:]
        var new = old
        for (key, value) in tags {
            // Keep to the key that's in use already
            let used = ["phone", "website"].contains(key) && old[key] == nil && old["contact:" + key] != nil ? "contact:" + key : key
            new[used] = value.isEmpty ? nil : value
        }
        guard new != old else { return nil }
        var out = "<osm><\(type) id=\"\(id)\" version=\"\(version)\" changeset=\"\(Self.escape(changeset))\""
        if type == "node", let lat = e["lat"] as? NSNumber, let lon = e["lon"] as? NSNumber { out += " lat=\"\(lat.decimalValue)\" lon=\"\(lon.decimalValue)\"" }
        out += ">"
        for n in e["nodes"] as? [NSNumber] ?? [] { out += "<nd ref=\"\(n.int64Value)\"/>" }
        for m in e["members"] as? [[String: Any]] ?? [] {
            guard let t = m["type"] as? String, let ref = m["ref"] as? NSNumber else { return nil }
            out += "<member type=\"\(t)\" ref=\"\(ref.int64Value)\" role=\"\(Self.escape(m["role"] as? String ?? ""))\"/>"
        }
        for (k, v) in new.sorted(by: { $0.key < $1.key }) { out += "<tag k=\"\(Self.escape(k))\" v=\"\(Self.escape(v))\"/>" }
        return out + "</\(type)></osm>"
    }

    private static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "\n", with: "&#10;")
    }
}
