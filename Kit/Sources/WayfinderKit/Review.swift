import Foundation

/// What someone wrote about a place. It's a record in their own AT Protocol account (lexicons/).
public struct Review: Codable, Hashable, Sendable, Identifiable {
    public static let collection = "com.j23n.wayfinder.review"

    /// at://did/collection/key, or empty before it's posted.
    public var id: String
    /// The author's permanent ID, and the name they go by now.
    public var author: String
    public var handle: String
    public var place: String
    public var placeName: String
    public var rating: Int
    public var text: String
    public var date: Date

    public init(id: String = "", author: String, handle: String, place: Place, rating: Int, text: String, date: Date = Date()) {
        (self.id, self.author, self.handle, self.place, placeName) = (id, author, handle, place.id, place.title)
        (self.rating, self.text, self.date) = (min(5, max(1, rating)), String(text.prefix(3000)), date)
    }

    public var key: String { id.split(separator: "/").last.map(String.init) ?? "" }

    /// A place's web address on OpenStreetMap. Reviews name their place by it, so other apps understand them, and
    /// an index of links can find all reviews of a place.
    public static func subject(_ place: String) -> String? {
        guard let first = place.first, Int(place.dropFirst()) != nil, let kind = ["n": "node", "w": "way", "r": "relation"][first] else { return nil }
        return "https://www.openstreetmap.org/\(kind)/\(place.dropFirst())"
    }

    private static func place(_ subject: String) -> String? {
        let parts = subject.split(separator: "/")
        guard subject.hasPrefix("https://www.openstreetmap.org/"), parts.count == 4, Int(parts[3]) != nil else { return nil }
        return ["node": "n", "way": "w", "relation": "r"][parts[2]].map { $0 + parts[3] }
    }

    private struct Record: Codable {
        var type = Review.collection
        var subject: String
        var subjectName: String?
        var rating: Int
        var text: String?
        var createdAt: String
        enum CodingKeys: String, CodingKey { case type = "$type", subject, subjectName, rating, text, createdAt }
    }

    /// The record, as JSON.
    public func record() throws -> Data {
        guard let subject = Self.subject(place) else { throw Problem.notAPlace }
        let style = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        return try JSONEncoder().encode(Record(subject: subject, subjectName: placeName, rating: rating, text: text.isEmpty ? nil : text, createdAt: date.formatted(style)))
    }

    public enum Problem: Error { case notAPlace }

    /// Reads a record that anyone could have written, so nothing in it can be taken for granted.
    public init?(id: String, record: Data, author: String, handle: String) {
        guard let r = try? JSONDecoder().decode(Record.self, from: record), r.type == Self.collection, let place = Self.place(r.subject), (1 ... 5).contains(r.rating) else { return nil }
        let date = (try? Date(r.createdAt, strategy: .iso8601.year().month().day().time(includingFractionalSeconds: true))) ?? (try? Date(r.createdAt, strategy: .iso8601)) ?? .distantPast
        (self.id, self.author, self.handle, self.place) = (id, author, handle, place)
        (placeName, rating, text, self.date) = (r.subjectName ?? "", r.rating, String((r.text ?? "").prefix(3000)), min(date, Date()))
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
