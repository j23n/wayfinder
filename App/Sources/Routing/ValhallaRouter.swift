import Foundation
import CoreLocation
import Valhalla
import ValhallaModels
import ValhallaConfigModels

/// On-device routing via Valhalla, embedded through the `valhalla-mobile`
/// Swift package (https://github.com/Rallista/valhalla-mobile).
///
/// The region pack ships `routing.tar` (Valhalla graph tiles, built by
/// scripts/valhalla/build_tiles.sh). valhalla-mobile memory-maps that tar
/// directly via `ValhallaConfig(tileExtractTar:)` — no extraction needed.
/// One graph serves the auto, bicycle and pedestrian costing models.
public final class ValhallaRouter: Router {
    private let engine: Valhalla

    public init(region: InstalledRegion) throws {
        let tarURL = region.directoryURL.appendingPathComponent("routing.tar")
        guard FileManager.default.fileExists(atPath: tarURL.path) else {
            throw RoutingError.regionMissing
        }
        let config = try ValhallaConfig(tileExtractTar: tarURL)
        self.engine = try Valhalla(config, configName: "wayfinder-\(region.id).json")
    }

    public func route(from: CLLocationCoordinate2D, to: CLLocationCoordinate2D,
                      profile: TravelProfile) async throws -> RouteResult {
        let request = RouteRequest(
            locations: [
                RoutingWaypoint(lat: from.latitude, lon: from.longitude),
                RoutingWaypoint(lat: to.latitude, lon: to.longitude),
            ],
            costing: profile.costingModel,
            units: .km
        )
        // The engine is synchronous and serialized behind an internal lock;
        // keep it off the main thread.
        let response: RouteResponse = try await run {
            try self.engine.route(request: request)
        }
        return try Self.routeResult(from: response, profile: profile)
    }

    public func elevation(along: [CLLocationCoordinate2D]) async throws -> [Double] {
        guard !along.isEmpty else { return [] }
        let request = HeightRequest(
            shape: along.map { Coordinate(lat: $0.latitude, lon: $0.longitude) }
        )
        let response: HeightResponse = try await run {
            try self.engine.height(request: request)
        }
        return (response.height ?? []).compactMap { $0 }
    }

    private func run<T>(_ body: @escaping () throws -> T) async throws -> T {
        try await Task.detached(priority: .userInitiated) { try body() }.value
    }

    // MARK: - Response mapping

    private static func routeResult(from response: RouteResponse, profile: TravelProfile) throws -> RouteResult {
        let trip = response.trip
        guard trip.status == 0 else { throw RoutingError.noRoute }

        var steps: [RouteStep] = []
        var geometry: [CLLocationCoordinate2D] = []

        for leg in trip.legs {
            let shape = ValhallaPolyline.decode6(leg.shape)
            geometry.append(contentsOf: shape)
            for maneuver in leg.maneuvers {
                let location = shape.indices.contains(maneuver.beginShapeIndex)
                    ? shape[maneuver.beginShapeIndex]
                    : shape.last
                steps.append(RouteStep(
                    maneuver: RouteStep.Maneuver(valhallaType: maneuver.type),
                    instruction: maneuver.instruction,
                    distanceMeters: maneuver.length * 1000,   // leg units are km
                    durationSeconds: maneuver.time,
                    location: location
                ))
            }
        }

        return RouteResult(
            profile: profile,
            distanceMeters: trip.summary.length * 1000,       // km → m
            durationSeconds: trip.summary.time,
            steps: steps,
            geometry: geometry
        )
    }
}

// MARK: - Valhalla maneuver type mapping

extension RouteStep.Maneuver {
    /// Valhalla's numeric maneuver types (valhalla/docs/api/turn-by-turn):
    /// 1 depart, 2 arrive, 4 continue, 5 slight right, 6 right, 7 sharp right,
    /// 8 reverse, 9 sharp left, 10 left, 11 slight left, 12 stay straight,
    /// 13 stay right, 14 stay left, 15 merge, 16/17 roundabout, 18/19 ferry.
    init(valhallaType: Int) {
        switch valhallaType {
        case 1: self = .depart
        case 2: self = .arrive
        case 5, 13: self = .slightRight
        case 6, 7: self = .turnRight
        case 8: self = .uTurn
        case 9, 10: self = .turnLeft
        case 11, 14: self = .slightLeft
        default: self = .straight
        }
    }
}

extension TravelProfile {
    var costingModel: CostingModel {
        switch self {
        case .walk: .pedestrian
        case .bike: .bicycle
        case .car: .auto
        }
    }
}

// MARK: - Encoded polyline (6-digit precision)

enum ValhallaPolyline {
    /// Decodes a Google-style encoded polyline with 1e6 precision (polyline6).
    static func decode6(_ encoded: String) -> [CLLocationCoordinate2D] {
        decode(encoded, precision: 1_000_000)
    }

    /// Google's ASCII-safe encoded polyline: 5-bit chunks offset by 63, zigzag
    /// deltas. `precision` is 1e5 (polyline5) or 1e6 (polyline6).
    static func decode(_ encoded: String, precision: Double) -> [CLLocationCoordinate2D] {
        var coordinates: [CLLocationCoordinate2D] = []
        let bytes = Array(encoded.utf8)
        var index = 0
        var lat = 0.0, lon = 0.0

        while index < bytes.count {
            guard let (dLat, next) = decodeValue(bytes, from: index) else { break }
            lat += dLat
            guard let (dLon, next2) = decodeValue(bytes, from: next) else { break }
            lon += dLon
            coordinates.append(CLLocationCoordinate2D(
                latitude: lat / precision, longitude: lon / precision))
            index = next2
        }
        return coordinates
    }

    /// One zigzagged varint in Google's ASCII-safe encoding: chunks of 5 bits
    /// offset by 63, bit 0x20 (after the offset) marks continuation.
    private static func decodeValue(_ bytes: [UInt8], from index: Int) -> (Double, Int)? {
        var result = 0
        var shift = 0
        var i = index
        while i < bytes.count {
            let chunk = Int(bytes[i]) - 63
            i += 1
            result |= (chunk & 0x1F) << shift
            shift += 5
            if chunk < 0x20 {
                let value = (result & 1) == 1 ? ~(result >> 1) : (result >> 1)
                return (Double(value), i)
            }
        }
        return nil
    }
}

/// Keeps the app runnable before a region is installed: straight-line route.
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
