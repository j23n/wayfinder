import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

/// A list of saved places, such as "Want to go".
public struct SavedList: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var added: Date
    /// The name of its pins' color. Nothing for a list that nobody chose one for. A newer version may know more colors.
    public var color: String?

    public init(id: String = UUID().uuidString.lowercased(), name: String, added: Date = Date(), color: String? = nil) {
        (self.id, self.name, self.added, self.color) = (id, name, added, color)
    }

    public var pin: PinColor { color.flatMap(PinColor.init) ?? .magenta }
}

/// The colors that a list's pins can have. Their names are in the person's saved places, so never rename one.
public enum PinColor: String, CaseIterable, Sendable {
    case magenta, orange, yellow, green, teal, blue, violet, gray

    public var hex: String {
        switch self {
        case .magenta: "B3126B"
        case .orange: "D9730D"
        case .yellow: "A88500"
        case .green: "1F7A4D"
        case .teal: "0E8A9A"
        case .blue: "2B55A3"
        case .violet: "7C4DD0"
        case .gray: "4A5560"
        }
    }
}

public struct SavedPlace: Codable, Hashable, Sendable, Identifiable {
    public var place: Place
    public var list: String
    public var added: Date
    /// The person's own name for the place. Empty once they took it away, and nothing if there never was one: only
    /// then does sync leave alone what another device wrote.
    public var ownName: String?
    public var id: String { place.id }

    public init(place: Place, list: String, added: Date, ownName: String? = nil) {
        self.place = place
        self.list = list
        self.added = added
        self.ownName = ownName
    }

    public var isRenamed: Bool { ownName?.isEmpty == false }
    public var title: String { ownName.flatMap { $0.isEmpty ? nil : $0 } ?? place.title }
}

/// Everything a person saved. A place is in one list at a time.
public struct Saved: Codable, Hashable, Sendable {
    public static let first = SavedList(id: "want-to-go", name: "Want to go", added: Date(timeIntervalSince1970: 0))

    public var lists: [SavedList]
    public private(set) var places: [String: SavedPlace]

    public init() {
        lists = [Self.first]
        places = [:]
    }

    public func list(of id: String) -> SavedList? {
        guard let saved = places[id] else { return nil }
        return lists.first { $0.id == saved.list } ?? lists.first
    }

    public func places(in list: SavedList) -> [SavedPlace] {
        places.values.filter { self.list(of: $0.id)?.id == list.id }.sorted { $0.added > $1.added }
    }

    /// Newest first.
    public var all: [SavedPlace] { places.values.sorted { ($0.added, $0.id) > ($1.added, $1.id) } }

    public mutating func save(_ place: Place, to list: SavedList? = nil, at now: Date = Date()) {
        let list = list ?? lists.first ?? Self.first
        if !lists.contains(where: { $0.id == list.id }) { lists.append(list) }
        places[place.id] = SavedPlace(place: place, list: list.id, added: places[place.id]?.added ?? now, ownName: places[place.id]?.ownName)
    }

    /// What the person calls a place, or its name on the map.
    public func title(of place: Place) -> String { places[place.id].flatMap { $0.isRenamed ? $0.title : nil } ?? place.title }

    /// Gives a place the person's own name. An empty one, or the place's own, takes it away.
    public mutating func rename(_ id: String, to name: String) {
        guard let saved = places[id] else { return }
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines), new = name == saved.place.title ? "" : name
        if new != saved.ownName ?? "" { places[id]?.ownName = new }
    }

    /// The places whose own name has every word of a text, also when it only begins like that. Newest first.
    public func renamed(matching text: String) -> [SavedPlace] {
        let asked = Words.split(text)
        guard !asked.isEmpty else { return [] }
        return all.filter { saved in
            guard saved.isRenamed else { return false }
            let words = Words.split(saved.title)
            return asked.allSatisfy { a in words.contains { $0.hasPrefix(a) } }
        }
    }

    public mutating func remove(_ id: String) { places[id] = nil }

    public mutating func put(back saved: SavedPlace) { places[saved.id] = saved }

    @discardableResult
    public mutating func add(listNamed name: String) -> SavedList? {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return nil }
        if let known = lists.first(where: { Words.fold($0.name) == Words.fold(name) }) { return known }
        let list = SavedList(name: name, color: nextColor.rawValue)
        lists.append(list)
        return list
    }

    /// A color that no list has yet.
    public var nextColor: PinColor {
        let used = Set(lists.map(\.pin))
        return PinColor.allCases.first { !used.contains($0) } ?? PinColor.allCases[lists.count % PinColor.allCases.count]
    }

    public mutating func color(_ list: SavedList, _ color: PinColor) {
        guard let i = lists.firstIndex(where: { $0.id == list.id }), lists[i].pin != color else { return }
        lists[i].color = color.rawValue
    }

    public mutating func rename(_ list: SavedList, to name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, let i = lists.firstIndex(where: { $0.id == list.id }) else { return }
        lists[i].name = name
    }

    /// Where places can go when a list is deleted: the first other one.
    public func list(besides list: SavedList) -> SavedList? { lists.first { $0.id != list.id } }

    /// Removes a list, and what is in it unless that goes to another list. The last list stays.
    public mutating func remove(_ list: SavedList, movingPlacesTo other: SavedList? = nil) {
        guard lists.count > 1, other?.id != list.id else { return }
        for saved in places(in: list) { if let other { places[saved.id]?.list = other.id } else { places[saved.id] = nil } }
        lists.removeAll { $0.id == list.id }
    }

    // MARK: Taking places in and out

    /// GeoJSON, which other map apps read too.
    public func geoJSON() throws -> Data {
        let features: [[String: Any]] = all.map { s in
            var p: [String: Any] = ["name": s.title, "list": list(of: s.id)?.name ?? "", "kind": s.place.kindID, "added": ISO8601DateFormatter().string(from: s.added)]
            if s.isRenamed { p["original_name"] = s.place.title }
            if s.place.isOnOpenStreetMap { p["osm"] = s.place.id }
            if !s.place.address.isEmpty { p["address"] = s.place.address }
            return ["type": "Feature", "properties": p, "geometry": ["type": "Point", "coordinates": [s.place.coordinate.lon, s.place.coordinate.lat]]]
        }
        return try JSONSerialization.data(withJSONObject: ["type": "FeatureCollection", "features": features], options: [.prettyPrinted, .sortedKeys])
    }

    /// Reads GeoJSON or KML, from this app or another. Gives the number of places that are new.
    public mutating func add(from data: Data, now: Date = Date()) throws -> Int {
        let found = data.first == UInt8(ascii: "{") ? try Self.readGeoJSON(data) : KMLReader.read(data)?.map { ($0.0, $0.1, "") }
        guard let found, !found.isEmpty else { throw ReadError.noPlaces }
        var new = 0
        for (place, listName, ownName) in found where places[place.id] == nil {
            save(place, to: listName.isEmpty ? nil : add(listNamed: listName), at: now)
            rename(place.id, to: ownName)
            new += 1
        }
        return new
    }

    public enum ReadError: Error { case noPlaces }

    private static func readGeoJSON(_ data: Data) throws -> [(Place, String, String)]? {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any], let features = root["features"] as? [[String: Any]] else { return nil }
        return features.compactMap { f in
            guard let g = f["geometry"] as? [String: Any], g["type"] as? String == "Point", let c = g["coordinates"] as? [Any], c.count >= 2,
                  let lon = (c[0] as? NSNumber)?.doubleValue, let lat = (c[1] as? NSNumber)?.doubleValue, abs(lat) <= 90, abs(lon) <= 180 else { return nil }
            let p = f["properties"] as? [String: Any] ?? [:]
            let location = p["location"] as? [String: Any]
            let name = p["name"] as? String ?? p["title"] as? String ?? p["Title"] as? String ?? location?["name"] as? String ?? ""
            let original = p["original_name"] as? String
            var place = Place.point(Coordinate(lat: lat, lon: lon), name: original ?? name)
            if let osm = p["osm"] as? String { place.id = osm }
            if let kind = p["kind"] as? String { place.kindID = kind }
            return (place, p["list"] as? String ?? "", original == nil ? "" : name)
        }
    }
}

/// Placemarks with a point, and the folder they are in.
private final class KMLReader: NSObject, XMLParserDelegate {
    private var found: [(Place, String)] = []
    private var folders: [String] = [], text = "", name = "", point = "", inPlace = false

    static func read(_ data: Data) -> [(Place, String)]? {
        let reader = KMLReader(), parser = XMLParser(data: data)
        parser.delegate = reader
        return parser.parse() || !reader.found.isEmpty ? reader.found : nil
    }

    func parser(_ parser: XMLParser, didStartElement element: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
        text = ""
        if element == "Placemark" { inPlace = true; name = ""; point = "" }
        if element == "Folder" { folders.append("") }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }
    func parser(_ parser: XMLParser, foundCDATA block: Data) { text += String(decoding: block, as: UTF8.self) }

    func parser(_ parser: XMLParser, didEndElement element: String, namespaceURI: String?, qualifiedName: String?) {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        switch element {
        case "name": if inPlace { name = value } else if !folders.isEmpty { folders[folders.count - 1] = value }
        case "coordinates": point = value
        case "Folder": folders.removeLast()
        case "Placemark":
            let c = point.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
            if c.count >= 2, !point.contains(" "), abs(c[1]) <= 90, abs(c[0]) <= 180 { found.append((Place.point(Coordinate(lat: c[1], lon: c[0]), name: name), folders.last ?? "")) }
            inPlace = false
        default: break
        }
        text = ""
    }
}
