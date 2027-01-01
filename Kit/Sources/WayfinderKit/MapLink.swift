import Foundation

/// A link that iOS gives the default navigation app, such as geo-navigation:///place?coordinate=44.4938,11.3387.
/// Apple describes them in "Preparing your app to be the default navigation app".
public enum MapLink: Hashable, Sendable {
    /// The system passes coordinates, an address or a name, and doesn't say which.
    public enum Point: Hashable, Sendable {
        case at(Coordinate, name: String)
        case text(String)
    }

    case place(Point)
    /// Without a start, the way starts where the person is.
    case directions(from: Point?, stops: [Point], to: Point)

    /// The addresses and names in it.
    public var texts: [String] {
        let points: [Point] = switch self {
        case .place(let p): [p]
        case .directions(let from, let stops, let to): [from].compactMap(\.self) + stops + [to]
        }
        return points.compactMap { if case .text(let text) = $0 { text } else { nil } }
    }

    public static let scheme = "geo-navigation"

    /// Nil for a link that isn't one of these or doesn't say where to.
    public init?(_ url: URL) {
        guard url.scheme?.lowercased() == Self.scheme, let parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        // A plus is a space, unless it's encoded
        let items = (parts.percentEncodedQueryItems ?? []).compactMap { item -> (name: String, value: String)? in
            guard let value = item.value?.replacingOccurrences(of: "+", with: " ").removingPercentEncoding?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
            return (item.name.lowercased(), value)
        }
        func all(_ name: String) -> [String] { items.filter { $0.name == name }.map(\.value) }
        // "geo-navigation://place" has the action where other links have their server
        let action = [parts.host ?? "", parts.path].joined(separator: "/").split(separator: "/").first?.lowercased()
        switch action {
        case "place":
            let address = all("address").first
            if let c = all("coordinate").lazy.compactMap(Self.coordinate).first { self = .place(.at(c, name: address ?? "")) } else if let address { self = .place(Self.point(address)) } else { return nil }
        case "directions":
            guard let to = all("destination").first else { return nil }
            self = .directions(from: all("source").first.map(Self.point), stops: all("waypoint").map(Self.point), to: Self.point(to))
        default: return nil
        }
    }

    private static func point(_ text: String) -> Point { coordinate(text).map { .at($0, name: "") } ?? .text(text) }

    /// "44.4938, 11.3387". Nil for anything else, such as "12, Main Street" or a latitude of 95.
    private static func coordinate(_ text: String) -> Coordinate? {
        let parts = text.split(separator: ",", omittingEmptySubsequences: false).map { Double($0.trimmingCharacters(in: .whitespaces)) }
        guard parts.count == 2, let lat = parts[0], let lon = parts[1], abs(lat) <= 90, abs(lon) <= 180 else { return nil }
        return Coordinate(lat: lat, lon: lon)
    }
}
