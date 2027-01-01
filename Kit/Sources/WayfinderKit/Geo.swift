import Foundation

/// A point on the earth, in degrees.
public struct Coordinate: Codable, Hashable, Sendable {
    public var lat: Double
    public var lon: Double

    public init(lat: Double, lon: Double) {
        self.lat = lat
        self.lon = lon
    }

    /// Meters to another point.
    public func distance(to other: Coordinate) -> Double {
        let dLat = (other.lat - lat) * .pi / 180, dLon = (other.lon - lon) * .pi / 180
        let a = sin(dLat / 2) * sin(dLat / 2) + cos(lat * .pi / 180) * cos(other.lat * .pi / 180) * sin(dLon / 2) * sin(dLon / 2)
        return 12_742_000 * atan2(sqrt(a), sqrt(max(0, 1 - a)))
    }

    /// The compass direction to another point, 0 for north and 90 for east.
    public func bearing(to other: Coordinate) -> Double {
        let x = (other.lon - lon) * cos((lat + other.lat) / 2 * .pi / 180), y = other.lat - lat
        let degrees = atan2(x, y) * 180 / .pi
        return degrees < 0 ? degrees + 360 : degrees
    }

    /// "northeast", for the direction to another point.
    public func compass(to other: Coordinate) -> String {
        ["north", "northeast", "east", "southeast", "south", "southwest", "west", "northwest"][Int((bearing(to: other) / 45).rounded()) % 8]
    }

    /// Where a straight line of so many meters in a compass direction ends.
    public func moved(_ meters: Double, bearing: Double) -> Coordinate {
        let r = bearing * .pi / 180
        return Coordinate(lat: lat + meters * cos(r) / 111_195, lon: lon + meters * sin(r) / (111_195 * cos(lat * .pi / 180)))
    }

    /// The point part of the way to another one.
    public func toward(_ other: Coordinate, _ fraction: Double) -> Coordinate {
        Coordinate(lat: lat + (other.lat - lat) * fraction, lon: lon + (other.lon - lon) * fraction)
    }
}

/// A box of latitudes and longitudes.
public struct Box: Hashable, Sendable {
    public var west, south, east, north: Double

    public init(west: Double, south: Double, east: Double, north: Double) {
        (self.west, self.south, self.east, self.north) = (west, south, east, north)
    }

    /// The smallest box around some points, or nil without any.
    public init?(_ points: some Sequence<Coordinate>) {
        var box: Box?
        for p in points {
            guard let b = box else { box = Box(west: p.lon, south: p.lat, east: p.lon, north: p.lat); continue }
            box = Box(west: min(b.west, p.lon), south: min(b.south, p.lat), east: max(b.east, p.lon), north: max(b.north, p.lat))
        }
        guard let box else { return nil }
        self = box
    }

    public func contains(_ p: Coordinate) -> Bool {
        p.lon >= west && p.lon <= east && p.lat >= south && p.lat <= north
    }

    public func overlaps(_ other: Box) -> Bool { west <= other.east && east >= other.west && south <= other.north && north >= other.south }

    /// Meters from its edge to a point, or 0 for a point inside.
    public func distance(to p: Coordinate) -> Double {
        p.distance(to: Coordinate(lat: min(max(p.lat, south), north), lon: min(max(p.lon, west), east)))
    }

    public var center: Coordinate { Coordinate(lat: (south + north) / 2, lon: (west + east) / 2) }

    public func grown(byMeters m: Double) -> Box {
        let dLat = m / 111_195, dLon = m / (111_195 * cos(center.lat * .pi / 180))
        return Box(west: west - dLon, south: south - dLat, east: east + dLon, north: north + dLat)
    }
}

/// Valhalla's and our timetables' line format: Google's encoded polyline with six decimals.
public enum Polyline {
    public static func decode(_ text: String) -> [Coordinate] {
        var out: [Coordinate] = []
        var lat = 0, lon = 0, value = 0, shift = 0, isLat = true
        for byte in text.utf8 {
            let chunk = Int(byte) - 63
            value |= (chunk & 0x1F) << shift
            shift += 5
            guard chunk < 0x20 else { continue }
            let delta = value & 1 == 1 ? ~(value >> 1) : value >> 1
            if isLat { lat += delta } else {
                lon += delta
                out.append(Coordinate(lat: Double(lat) / 1e6, lon: Double(lon) / 1e6))
            }
            isLat.toggle()
            value = 0
            shift = 0
        }
        return out
    }

    public static func encode(_ points: [Coordinate]) -> String {
        var bytes: [UInt8] = [], lastLat = 0, lastLon = 0
        for p in points {
            let lat = Int((p.lat * 1e6).rounded()), lon = Int((p.lon * 1e6).rounded())
            for delta in [lat - lastLat, lon - lastLon] {
                var v = delta < 0 ? ~(delta << 1) : delta << 1
                while v >= 0x20 {
                    bytes.append(UInt8((0x20 | (v & 0x1F)) + 63))
                    v >>= 5
                }
                bytes.append(UInt8(v + 63))
            }
            (lastLat, lastLon) = (lat, lon)
        }
        return String(decoding: bytes, as: UTF8.self)
    }
}

/// A line with the distance from its start to each of its points, so a position on it is a number of meters.
public struct Path: Hashable, Sendable {
    public let points: [Coordinate]
    public let meters: [Double]

    public var length: Double { meters.last ?? 0 }

    public init(_ points: [Coordinate]) {
        self.points = points
        var sum = 0.0, all: [Double] = []
        all.reserveCapacity(points.count)
        for (i, p) in points.enumerated() {
            if i > 0 { sum += points[i - 1].distance(to: p) }
            all.append(sum)
        }
        meters = all
    }

    /// The index of the segment that holds a position.
    private func segment(at m: Double) -> Int {
        var low = 0, high = max(0, points.count - 2)
        while low < high {
            let mid = (low + high + 1) / 2
            if meters[mid] <= m { low = mid } else { high = mid - 1 }
        }
        return low
    }

    public func point(at m: Double) -> Coordinate {
        guard points.count > 1 else { return points.first ?? Coordinate(lat: 0, lon: 0) }
        let i = segment(at: m), span = meters[i + 1] - meters[i]
        return points[i].toward(points[i + 1], span > 0 ? min(1, max(0, (m - meters[i]) / span)) : 0)
    }

    /// The direction of travel at a position, evened out over a few meters.
    public func bearing(at m: Double, over span: Double = 12) -> Double {
        let a = point(at: max(0, min(m, length - span))), b = point(at: min(length, max(span, m + span)))
        return a.bearing(to: b)
    }

    /// The part between two positions.
    public func slice(from a: Double, to b: Double) -> [Coordinate] {
        guard points.count > 1, b > a else { return [] }
        var out = [point(at: a)]
        for i in points.indices where meters[i] > a && meters[i] < b { out.append(points[i]) }
        out.append(point(at: b))
        return out
    }

    /// The closest position on the line to a point, and how far off it the point is. Looks only between two
    /// positions when asked, so a route that crosses itself doesn't jump.
    public func nearest(to p: Coordinate, from a: Double = 0, to b: Double = .infinity) -> (at: Double, off: Double)? {
        guard points.count > 1 else { return nil }
        let kx = 111_195 * cos(p.lat * .pi / 180), ky = 111_195.0
        var best: (at: Double, off: Double)?
        for i in 0 ..< points.count - 1 where meters[i + 1] >= a && meters[i] <= b {
            let ax = (points[i].lon - p.lon) * kx, ay = (points[i].lat - p.lat) * ky
            let bx = (points[i + 1].lon - p.lon) * kx, by = (points[i + 1].lat - p.lat) * ky
            let dx = bx - ax, dy = by - ay, l2 = dx * dx + dy * dy
            let span = meters[i + 1] - meters[i]
            // The first and the last segment only count from a and up to b
            let first = span > 0 ? min(1, max(0, (a - meters[i]) / span)) : 0, last = span > 0 ? min(1, max(0, (b - meters[i]) / span)) : 1
            let t = l2 > 0 ? min(last, max(first, -(ax * dx + ay * dy) / l2)) : 0
            let off = hypot(ax + dx * t, ay + dy * t)
            if best == nil || off < best!.off { best = (meters[i] + span * t, off) }
        }
        return best
    }
}

/// Saved as its points alone, and as text, because that is a tenth as long.
extension Path: Codable {
    public init(from decoder: any Decoder) throws { self.init(Polyline.decode(try decoder.singleValueContainer().decode(String.self))) }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(Polyline.encode(points))
    }
}

/// The turn from one compass direction to another, between -180 (left) and 180 (right).
public func turn(from a: Double, to b: Double) -> Double {
    let d = (b - a).truncatingRemainder(dividingBy: 360)
    return d > 180 ? d - 360 : d <= -180 ? d + 360 : d
}
