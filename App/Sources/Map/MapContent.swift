import SwiftUI
import UIKit
import WayfinderKit

/// A place that the map shows a pin or a dot for.
struct MapMark: Hashable {
    var place: Place
    /// The picture's name in MapImages.
    var icon: String
    var name: String
    var isPin: Bool
    /// Pins with a higher number are in front.
    var order: Int

    init(_ place: Place, icon: String, name: String = "", isPin: Bool = true, order: Int = 0) {
        (self.place, self.icon, self.name, self.isPin, self.order) = (place, icon, name, isPin, order)
    }
}

/// A piece of a route.
struct MapLine: Hashable {
    var points: [Coordinate]
    var color: String
    var isDotted: Bool

    /// The part of a trip that's still to come, with dots for walking.
    /// - Parameters:
    ///   - until: where it ends, or nil for the whole rest.
    ///   - isPlanning: shows a bike's way in the colors of what it's like.
    static func lines(of trip: Trip, from at: Double, to until: Double? = nil, isPlanning: Bool) -> [MapLine] {
        func line(_ a: Double, _ b: Double, _ color: String, dotted: Bool = false) -> MapLine? {
            let from = max(a, at), to = min(b, until ?? b)
            guard to > from else { return nil }
            return MapLine(points: trip.path.slice(from: from, to: to), color: color, isDotted: dotted)
        }
        let end = trip.path.length
        // A trail is a line that people know from signs and maps
        if trip.isTrail { return [line(0, end, Theme.accentHex)].compactMap { $0 } }
        switch trip.mode {
        case .walk: return [line(0, end, Theme.accentHex, dotted: true)].compactMap { $0 }
        case .car: return [line(0, end, Theme.accentHex)].compactMap { $0 }
        case .bike:
            guard isPlanning, !trip.ways.isEmpty else { return [line(0, end, Theme.accentHex)].compactMap { $0 } }
            return trip.ways.compactMap { line($0.from, $0.to, Theme.wayHex($0.value)) }
        case .transit:
            var out: [MapLine?] = [], last = 0.0
            for ride in trip.rides {
                out.append(line(last, ride.from, Theme.accentHex, dotted: true))
                out.append(line(ride.from, ride.to, Theme.lineHex(ride.value)))
                last = ride.to
            }
            out.append(line(last, end, Theme.accentHex, dotted: true))
            return out.compactMap { $0 }
        }
    }
}

/// Where the map should look. Each has a number, so that the same place twice is two moves.
struct CameraMove: Equatable {
    enum Kind: Equatable {
        case none
        /// To a point. Without a zoom, only as close as is needed to see it well.
        case go(Coordinate, zoom: Double?)
        /// Only as far as a place's card needs, so that it doesn't cover the point. Mostly nowhere.
        case uncover(Coordinate)
        /// So that all points fit next to the panel.
        case show([Coordinate], maxZoom: Double)
        /// With the person on their way: turned in their direction, and seen from behind.
        /// `down` says how far down the free part of the map they are, from 0 to 1.
        case ride(Coordinate, heading: Double, zoom: Double, pitch: Double, down: Double, seconds: Double)
        case zoom(by: Double)
    }

    var id: Int
    var kind: Kind
    var animated: Bool
}
