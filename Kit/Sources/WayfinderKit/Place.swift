import Foundation

/// Something on the map that a person can look at, save or go to.
public struct Place: Codable, Hashable, Sendable, Identifiable {
    /// OpenStreetMap's object, such as "n123", or a position for a point without one. It's the place's identity
    /// in lists and reviews, whichever map it came from.
    public var id: String
    public var name: String
    public var kindID: String
    public var coordinate: Coordinate
    public var street: String
    public var city: String
    public var hours: String
    public var phone: String
    public var website: String
    public var tags: [String: String]
    public var flags: Int
    public var weight: Double

    public init(id: String, name: String, kind: String, coordinate: Coordinate, street: String = "", city: String = "", hours: String = "",
                phone: String = "", website: String = "", tags: [String: String] = [:], flags: Int = 0, weight: Double = 0) {
        (self.id, self.name, kindID, self.coordinate, self.street, self.city) = (id, name, kind, coordinate, street, city)
        (self.hours, self.phone, self.website, self.tags, self.flags, self.weight) = (hours, phone, website, tags, flags, weight)
    }

    /// A point that isn't a place on the map, such as where the person held their finger.
    public static func point(_ c: Coordinate, name: String = "") -> Place {
        Place(id: String(format: "p%.5f,%.5f", c.lat, c.lon), name: name.isEmpty ? "Dropped pin" : name, kind: "point", coordinate: c)
    }

    public var kind: Kind { Kind.named(kindID) }
    public var title: String { name.isEmpty ? kindLabel : name }
    /// What it is, such as "Café". Not every place of worship is a church.
    public var kindLabel: String {
        guard kindID == "church", let religion = tags["religion"] else { return kind.label }
        switch religion {
        case "christian": return kind.label
        case "muslim": return "Mosque"
        case "jewish": return "Synagogue"
        case "shinto": return "Shrine"
        case "buddhist", "hindu", "jain", "sikh", "taoist", "confucian", "chinese_folk", "bahai", "zoroastrian": return "Temple"
        default: return "Place of worship"
        }
    }
    public var address: String { [street, city].filter { !$0.isEmpty }.joined(separator: ", ") }
    public var isOnOpenStreetMap: Bool { ["n", "w", "r"].contains(id.prefix(1)) && Int(id.dropFirst()) != nil }
    public var openingHours: OpeningHours? { hours.isEmpty ? nil : OpeningHours(hours, at: coordinate) }
}

extension Place {
    /// The rows on a place's page besides its address, hours, phone and website.
    public var facts: [(label: String, value: String)] {
        var out: [(String, String)] = []
        func yes(_ key: String, _ label: String, _ words: [String: String]) {
            if let v = tags[key], let w = words[v] { out.append((label, w)) }
        }
        if let c = tags["cuisine"] {
            let names = c.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "_", with: " ") }
            out.append(("Food", names.joined(separator: ", ").capitalizedFirst))
        }
        let diet = [("diet:vegan", "Vegan"), ("diet:vegetarian", "Vegetarian")].filter { ["yes", "only"].contains(tags[$0.0] ?? "") }.map(\.1)
        if !diet.isEmpty { out.append(("Diet", diet.joined(separator: ", "))) }
        yes("outdoor_seating", "Seats outside", ["yes": "Yes", "no": "No", "terrace": "Terrace", "garden": "Garden", "sidewalk": "On the pavement", "pedestrian_zone": "In the pedestrian area"])
        yes("internet_access", "Wi-Fi", ["wlan": "Yes", "yes": "Yes", "wifi": "Yes", "no": "No"])
        yes("wheelchair", "Wheelchair access", ["yes": "Yes", "designated": "Yes", "limited": "Limited", "no": "No"])
        yes("dog", "Dogs", ["yes": "Allowed", "leashed": "On a lead", "no": "Not allowed"])
        yes("takeaway", "Takeaway", ["yes": "Yes", "only": "Only takeaway"])
        yes("reservation", "Booking", ["required": "Needed", "recommended": "Recommended", "yes": "Possible", "no": "Not possible"])
        yes("fee", "Entry", ["no": "Free", "yes": tags["charge"] ?? "Costs money"])
        yes("service:bicycle:repair", "Repairs", ["yes": "Yes", "no": "No"])
        yes("service:bicycle:pump", "Pump", ["yes": "Yes"])
        yes("service:bicycle:rental", "Bike hire", ["yes": "Yes"])
        if let s = tags["stars"] { out.append(("Stars", s)) }
        if let s = tags["capacity"], Int(s) != nil { out.append(("Spaces", s)) }
        if let e = tags["ele"].flatMap(Double.init) { out.append(("Height", "\(Int(e.rounded())) m")) }
        if let o = tags["operator"], o != name { out.append(("Run by", o)) }
        return out
    }
}

extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
