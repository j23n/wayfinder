import Foundation

/// What someone wrote about a place. It's a record in their own AT Protocol account, in the format of cartes.app, so
/// both apps show the same reviews. A place has the same ID there as here.
public struct Review: Codable, Hashable, Sendable, Identifiable {
    public static let collection = "app.cartes.comment"
    public static let longest = 3000

    /// at://did/collection/key, or empty before it's posted.
    public var id: String
    /// The author's permanent ID, and the name they go by now.
    public var author: String
    public var handle: String
    public var place: String
    /// What the place is called, where that's known. It isn't in the record.
    public var placeName: String
    public var text: String
    public var date: Date

    public init(author: String = "", handle: String, place: Place, text: String, date: Date = Date()) {
        (id, self.author, self.handle, self.place, placeName) = ("", author, handle, place.id, place.title)
        (self.text, self.date) = (String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(Self.longest)), date)
    }

    public var key: String { id.split(separator: "/").last.map(String.init) ?? "" }

    /// Anyone could have written this, so nothing in it can be taken for granted.
    private init?(id: String, handle: String, place: String, text: String, date: String) {
        let parts = id.split(separator: "/"), text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard id.hasPrefix("at://"), parts.count == 4, parts[2] == Self.collection, Self.canHave(place), !text.isEmpty else { return nil }
        let date = (try? Date(date, strategy: .iso8601.year().month().day().time(includingFractionalSeconds: true))) ?? (try? Date(date, strategy: .iso8601)) ?? .distantPast
        (self.id, author, self.handle, self.place, placeName) = (id, String(parts[1]), handle, place, "")
        (self.text, self.date) = (String(text.prefix(Self.longest)), min(date, Date()))
    }

    /// Only what's on OpenStreetMap has reviews, such as n42.
    public static func canHave(_ place: String) -> Bool {
        place.first.map { "nwr".contains($0) } == true && place.count > 1 && place.dropFirst().allSatisfy { $0.isASCII && $0.isNumber }
    }

    // MARK: The record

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

    public enum Problem: Error { case notAPlace, noText }

    /// The record, as JSON.
    public func record(server: URL) throws -> Data {
        guard Self.canHave(place) else { throw Problem.notAPlace }
        guard !text.isEmpty else { throw Problem.noText }
        let style = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        return try JSONEncoder().encode(Record(osmCode: place, text: text, createdAt: date.formatted(style), endpoint: server.absoluteString, license: "ODbL"))
    }

    public init?(id: String, record: Data, handle: String) {
        guard let r = try? JSONDecoder().decode(Record.self, from: record), r.type == Self.collection else { return nil }
        self.init(id: id, handle: handle, place: r.osmCode, text: r.text, date: r.createdAt)
    }

    // MARK: Everyone's

    private struct List: Decodable {
        struct One: Decodable { var id: String; var handle: String; var place: String; var text: String; var date: String }
        var reviews: [One]
    }

    /// Everyone's reviews by their place, newest first, from the list that pipeline/reviews.py makes.
    public static func all(in list: Data) throws -> [String: [Review]] {
        let all = try JSONDecoder().decode(List.self, from: list).reviews.compactMap { Review(id: $0.id, handle: $0.handle, place: $0.place, text: $0.text, date: $0.date) }
        return Dictionary(grouping: all, by: \.place).mapValues { $0.sorted { $0.date > $1.date } }
    }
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
