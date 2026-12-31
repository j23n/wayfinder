import Foundation

/// What the person looked for last, the newest first. It stays on the device and isn't synced.
public struct Recents: Codable, Hashable, Sendable {
    public private(set) var searches: [String] = []
    public private(set) var places: [Place] = []
    private static let limit = 10

    public init() {}

    public mutating func add(search text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        searches.removeAll { $0.caseInsensitiveCompare(text) == .orderedSame }
        searches = Array(([text] + searches).prefix(Self.limit))
    }

    public mutating func add(place: Place) {
        places.removeAll { $0.id == place.id }
        places = Array(([place] + places).prefix(Self.limit))
    }
}
