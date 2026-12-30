import Foundation
import CoreLocation

/// On-device routing via Valhalla, embedded through the `valhalla-mobile`
/// Swift package (https://github.com/Rallista/valhalla-mobile).
///
/// It builds Valhalla 3.9.x as a static iOS library and exposes the `route`,
/// `trace_route`, `trace_attributes`, `height` and `sources_to_targets` actions
/// against pre-parsed tiles stored on the device — exactly our region bundle's
/// `routing.tar` (Valhalla graph tiles, built by scripts/valhalla/build_tiles.sh).
///
/// TODO(integration): the valhalla-mobile Swift API surface. The package exposes
/// a route action taking (a) the path to the tileset directory and (b) a Valhalla
/// JSON request (costing model + locations). Check `docs/` in the valhalla-mobile
/// repo for the exact Swift function names and initialization (they ship a
/// `Valhalla` module with a `RouteController`-style entry point; API names may
/// differ per release). The shape below is the integration point:
///
///   let request: [String: Any] = [
///       "costing": profile.valhallaCosting,        // "auto" | "bicycle" | "pedestrian"
///       "costing_options": profile.valhallaCostingOptions,
///       "locations": [
///           ["lat": from.latitude, "lon": from.longitude],
///           ["lat": to.latitude, "lon": to.longitude]
///       ],
///       "directions_options": ["language": locale.identifier]
///   ]
///   let result = try Valhalla.route(requestJSON, tilePath: region.routingTilePath)
///   → parse result["trip"]["legs"][0]["maneuvers"] into [RouteStep]
///
public final class ValhallaRouter: Router {
    private let routingTilePath: String   // directory containing valhalla tiles ("routing/")

    public init(region: InstalledRegion) {
        // The region pack stores tiles in routing.tar; extract once at install time.
        self.routingTilePath = region.directoryURL
            .appendingPathComponent("routing", isDirectory: true).path
    }

    public func route(from: CLLocationCoordinate2D, to: CLLocationCoordinate2D,
                      profile: TravelProfile) async throws -> RouteResult {
        // TODO(integration): replace body with the valhalla-mobile call sketched above.
        throw RoutingError.notIntegrated
    }

    public func elevation(along: [CLLocationCoordinate2D]) async throws -> [Double] {
        // TODO(integration): valhalla-mobile `height` action against the same tiles.
        throw RoutingError.notIntegrated
    }
}

/// Keeps the app runnable before the Valhalla wiring is done: straight-line route.
public final class StubRouter: Router {
    public init() {}

    public func route(from: CLLocationCoordinate2D, to: CLLocationCoordinate2D,
                      profile: TravelProfile) async throws -> RouteResult {
        let d = from.distanceApprox(to)
        let speed: Double = profile == .car ? 13.0 : profile == .bike ? 4.5 : 1.4 // m/s
        return RouteResult(
            profile: profile,
            distanceMeters: d,
            durationSeconds: d / speed,
            steps: [
                RouteStep(maneuver: .depart, instruction: "Head toward your destination",
                          distanceMeters: d, durationSeconds: d / speed, location: from),
                RouteStep(maneuver: .arrive, instruction: "Arrive at destination",
                          distanceMeters: 0, durationSeconds: 0, location: to),
            ],
            geometry: [from, to]
        )
    }

    public func elevation(along: [CLLocationCoordinate2D]) async throws -> [Double] {
        along.map { _ in 0 }
    }
}

extension TravelProfile {
    var valhallaCosting: String {
        switch self {
        case .walk: "pedestrian"
        case .bike: "bicycle"
        case .car: "auto"
        }
    }
}

extension CLLocationCoordinate2D {
    /// Haversine distance in meters.
    func distanceApprox(_ other: CLLocationCoordinate2D) -> Double {
        let r = 6_371_000.0
        let dLat = (other.latitude - latitude) * .pi / 180
        let dLon = (other.longitude - longitude) * .pi / 180
        let a = sin(dLat / 2) * sin(dLat / 2)
            + cos(latitude * .pi / 180) * cos(other.latitude * .pi / 180)
            * sin(dLon / 2) * sin(dLon / 2)
        return r * 2 * atan2(sqrt(a), sqrt(1 - a))
    }
}
