import Foundation
import CoreLocation

/// Offline public-transit routing over the region's `transit.sqlite` (GTFS-derived).
///
/// PLAN (from the technical plan, section 2.4):
///
/// 1. Preferred: embed Mobroute (https://git.sr.ht/~mil/mobroute) via gomobile.
///    Mobroute ETLs GTFS into SQLite (Mobsql schema) and runs the CSA
///    (Connection Scan Algorithm) on-device. Transito proves it on mobile.
///    gomobile bind produces an iOS framework from the Go library; add it as a
///    binary target in project.yml. The Go API surface:
///      mobroute.RouteRequest{DBParams, From, To, Time, …} → RouteResponse
///
/// 2. Fallback (no Go toolchain): a native Swift CSA over the same SQLite schema.
///    CSA is simple: iterate connections (stop_times sorted by departure), maintain
///    earliest-arrival per stop, allow footpath transfers via walking legs from
///    Valhalla. ~300 lines of Swift for a first version, plus RAPTOR later for
///    multi-criteria (transfers vs. time).
///
/// 3. Mixed-mode itineraries: walk leg (Valhalla) → transit legs (CSA) → walk leg.
///    The itinerary model below supports that.
///
/// 4. Data: transit.sqlite is produced by `mobsql` at build time (see
///    scripts/build_region.sh --transit-only) from a MobilityData GTFS feed.

public struct TransitLeg: Codable, Hashable {
    public enum Kind: String, Codable { case walk, transit, wait }
    public var kind: Kind
    public var mode: String?          // "U8", "Bus 200", "Walk"
    public var headsign: String?      // "Hermannplatz"
    public var fromStop: String?
    public var toStop: String?
    public var stopsCount: Int?
    public var durationSeconds: Double
}

public struct TransitItinerary: Codable, Hashable {
    public var legs: [TransitLeg]
    public var departAt: Date
    public var arriveAt: Date
    public var transfers: Int
}

public protocol TransitRouter {
    func itineraries(from: CLLocationCoordinate2D, to: CLLocationCoordinate2D,
                     departAt: Date) async throws -> [TransitItinerary]
}

/// Stub until Mobroute is embedded (see plan above).
public final class StubTransitRouter: TransitRouter {
    public init() {}

    public func itineraries(from: CLLocationCoordinate2D, to: CLLocationCoordinate2D,
                            departAt: Date) async throws -> [TransitItinerary] {
        throw TransitError.notIntegrated
    }
}

public enum TransitError: LocalizedError {
    case notIntegrated, noFeed
    public var errorDescription: String? {
        switch self {
        case .notIntegrated: return "Transit routing not wired up yet (see TransitRouter.swift)"
        case .noFeed: return "No GTFS feed installed for this region"
        }
    }
}
