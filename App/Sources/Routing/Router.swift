import CoreLocation

/// Travel modes supported offline.
public enum TravelProfile: String, CaseIterable, Codable {
    case walk, bike, car

    public var label: String {
        switch self {
        case .walk: "Walk"
        case .bike: "Bike"
        case .car: "Car"
        }
    }
}

/// One maneuver in a route.
public struct RouteStep: Codable, Hashable {
    public enum Maneuver: String, Codable {
        case depart, turnLeft, turnRight, straight, slightLeft, slightRight, uTurn, arrive
    }
    public var maneuver: Maneuver
    public var instruction: String   // already localized by the engine ("Turn left onto Torstraße")
    public var distanceMeters: Double
    public var durationSeconds: Double
    public var location: CLLocationCoordinate2D?
}

/// A complete route between two points.
public struct RouteResult: Codable, Hashable {
    public var profile: TravelProfile
    public var distanceMeters: Double
    public var durationSeconds: Double
    public var steps: [RouteStep]
    /// Polyline of the route geometry, [lat, lon] pairs.
    public var geometry: [CLLocationCoordinate2D]

    public var summary: String {
        let km = distanceMeters / 1000
        let mins = Int(durationSeconds / 60)
        return String(format: "%.1f km · %d min", km, max(mins, 1))
    }
}

public enum RoutingError: LocalizedError {
    case regionMissing
    case notIntegrated
    case noRoute
    public var errorDescription: String? {
        switch self {
        case .regionMissing: return "The offline map for this area isn't installed"
        case .notIntegrated: return "Routing engine not wired up yet (see ValhallaRouter.swift)"
        case .noRoute: return "No route found"
        }
    }
}

/// The routing contract the UI depends on. ValhallaRouter is the real implementation;
/// a `StubRouter` keeps the app runnable before integration.
public protocol Router {
    func route(from: CLLocationCoordinate2D, to: CLLocationCoordinate2D,
               profile: TravelProfile) async throws -> RouteResult
    /// Elevation samples along a path (for bike/hike profiles).
    func elevation(along: [CLLocationCoordinate2D]) async throws -> [Double]
}

/// CLLocationCoordinate2D is not Codable; encode as [lat, lon] pairs.
extension CLLocationCoordinate2D: Codable, Hashable {
    public init(from decoder: Decoder) throws {
        var container = try decoder.unkeyedContainer()
        let lat = try container.decode(Double.self)
        let lon = try container.decode(Double.self)
        self.init(latitude: lat, longitude: lon)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.unkeyedContainer()
        try container.encode(latitude)
        try container.encode(longitude)
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(latitude)
        hasher.combine(longitude)
    }

    public static func == (lhs: CLLocationCoordinate2D, rhs: CLLocationCoordinate2D) -> Bool {
        lhs.latitude == rhs.latitude && lhs.longitude == rhs.longitude
    }
}
