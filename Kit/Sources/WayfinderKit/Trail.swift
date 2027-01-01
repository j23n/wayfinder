import Foundation

/// A marked trail or bike route from the map, or one from a GPX file. The map's trails.sqlite, the person's saved trails
/// and sync hold it as the same JSON, so a field keeps its meaning forever.
public struct Trail: Codable, Hashable, Sendable, Identifiable {
    public enum Kind: String, Codable, Sendable, CaseIterable {
        case hiking, biking, mountainBiking = "mtb"

        public var isBike: Bool { self != .hiking }
    }

    /// One day of a long trail.
    public struct Stage: Codable, Hashable, Sendable, Identifiable {
        public var id: String
        public var name: String
        public var meters: Int
        public var ascent: Int?

        public init(id: String, name: String, meters: Int, ascent: Int? = nil) { (self.id, self.name, self.meters, self.ascent) = (id, name, meters, ascent) }
    }

    /// A point that a GPX file names, such as a hut.
    public struct Point: Codable, Hashable, Sendable {
        public var name: String
        public var coordinate: Coordinate

        public init(name: String, coordinate: Coordinate) { (self.name, self.coordinate) = (name, coordinate) }
    }

    /// "r" and the number of OpenStreetMap's relation, or "g" and a hash of the line for one from a file.
    public var id: String
    public var name: String
    /// The number or letters on its signs.
    public var ref: String?
    public var kind: Kind
    public var line: TrailLine
    /// Meters above the sea, at even distances from its start to its end.
    public var heights: [Int]?
    /// Meters up and down, all together.
    public var ascent: Int?
    public var descent: Int?
    /// From 1, across countries, to 4, local. 5 is a path between two signposts.
    public var rank: Int?
    public var from: String?
    public var to: String?
    /// How its signs look, such as "red and white".
    public var marks: String?
    public var runBy: String?
    public var website: String?
    public var about: String?
    /// The day somebody last checked it on the spot, such as 2026-05-01.
    public var checked: String?
    /// How hard its hardest path is, from 1 to 6 by the Swiss Alpine Club's scale.
    public var hard: Int?
    /// The meters on each kind of way: path, mountain, alpine, track, cycleway, quiet and road.
    public var ways: [String: Int]?
    /// The meters that are paved and unpaved. The rest isn't known.
    public var surface: [String: Int]?
    public var stages: [Stage]?
    /// Whether it goes on beyond the map it's from.
    public var isCut: Bool?
    public var points: [Point]?

    public init(id: String, name: String, ref: String? = nil, kind: Kind, line: TrailLine) {
        (self.id, self.name, self.ref, self.kind, self.line) = (id, name, ref, kind, line)
    }

    public func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

/// Where a trail goes. It's in several parts when the map has gaps, and is written as a polyline for each.
public struct TrailLine: Codable, Hashable, Sendable {
    public let parts: [Path]

    public init(_ parts: [[Coordinate]]) {
        // As exact as it's written, so that nothing changes by writing it
        let round = { (v: Double) in (v * 1e6).rounded() / 1e6 }
        self.parts = parts.map { Path($0.map { Coordinate(lat: round($0.lat), lon: round($0.lon)) }) }.filter { $0.points.count > 1 }
    }

    public init(from decoder: any Decoder) throws {
        self.init(try decoder.singleValueContainer().decode([String].self).map(Polyline.decode))
    }

    public func encode(to encoder: any Encoder) throws {
        var values = encoder.singleValueContainer()
        try values.encode(parts.map { Polyline.encode($0.points) })
    }

    public var length: Double { parts.reduce(0) { $0 + $1.length } }
    public var start: Coordinate? { parts.first?.points.first }
    public var end: Coordinate? { parts.last?.points.last }
    public var box: Box? { Box(parts.lazy.flatMap(\.points)) }

    /// The closest position on it to a point, in meters from the start without the gaps, and how far off it the point is.
    public func nearest(to p: Coordinate) -> (at: Double, off: Double)? {
        var before = 0.0, best: (at: Double, off: Double)?
        for part in parts {
            if let hit = part.nearest(to: p), hit.off < best?.off ?? .infinity { best = (before + hit.at, hit.off) }
            before += part.length
        }
        return best
    }
}

extension Trail {
    public var title: String { name.isEmpty ? (ref ?? "").isEmpty ? label : label + " " + (ref ?? "") : name }
    public var length: Double { line.length }
    public var isFromFile: Bool { id.hasPrefix("g") }

    /// "Hiking trail"
    public var label: String {
        switch kind {
        case .hiking: "Hiking trail"
        case .biking: "Bike route"
        case .mountainBiking: "Mountain bike trail"
        }
    }

    /// Whether it ends where it starts, as the line says. Tags are often wrong about it.
    public var isLoop: Bool {
        guard line.parts.count == 1, length > 400, let start = line.start, let end = line.end else { return false }
        return start.distance(to: end) < 100
    }

    /// Whether the app can lead along it.
    public var canFollow: Bool { line.parts.count == 1 }

    /// About how long it takes, without breaks. On foot by the rule of DIN 33466, which signs in the Alps use: 4 km, 300 m
    /// up and 500 m down take an hour each, and the shorter of the two times counts half.
    public var seconds: Double {
        let km = length / 1000, up = Double(ascent ?? 0), down = Double(descent ?? 0)
        switch kind {
        case .hiking:
            let flat = km / 4, steep = up / 300 + down / 500
            return (max(flat, steep) + min(flat, steep) / 2) * 3600
        case .biking: return (km / 18 + up / 600) * 3600
        case .mountainBiking: return (km / 12 + up / 500) * 3600
        }
    }

    /// The part of a bike route away from cars, from 0 to 1.
    public var away: Double? {
        guard let ways, case let all = ways.values.reduce(0, +), all > 0 else { return nil }
        return Double(["path", "mountain", "alpine", "track", "cycleway"].reduce(0) { $0 + (ways[$1] ?? 0) }) / Double(all)
    }

    /// Its start, as a place to go to or to put a pin on.
    public var place: Place {
        var p = Place.point(line.start ?? Coordinate(lat: 0, lon: 0), name: title)
        p.id = id
        return p
    }

    // MARK: Going along it

    /// The way that someone at a place walks it: a loop from where they are, and any other from the end that is closer.
    public func path(from here: Coordinate?) -> Path? {
        guard canFollow, let path = line.parts.first else { return nil }
        guard let here, let near = path.nearest(to: here), let first = path.points.first, let last = path.points.last else { return path }
        if isLoop {
            guard near.off < 200, near.at > 100, near.at < path.length - 100 else { return path }
            return Path(path.slice(from: near.at, to: path.length) + path.slice(from: 0, to: near.at))
        }
        return here.distance(to: last) < min(300, here.distance(to: first)) ? Path(path.points.reversed()) : path
    }

    /// Going along the trail, for the guide. It has no turns: the line on the map and the signs show them.
    public func trip(from here: Coordinate?) -> Trip? {
        guard let path = path(from: here) else { return nil }
        let isBack = !isLoop && path.points.first != line.start
        let step = Step(sign: .start, text: "Follow " + title, at: 0, meters: path.length, seconds: seconds)
        let end = isLoop ? "the start" : (isBack ? from : to) ?? "the end of the trail"
        var trip = Trip(mode: kind.isBike ? .bike : .walk, path: path, seconds: seconds,
                        steps: [step, Step(sign: .arrive, text: "Arrive at " + end, at: path.length, meters: 0, seconds: 0)])
        trip.ascent = (isBack ? descent : ascent).map(Double.init)
        trip.isTrail = true
        trip.heights = heights.map { isBack ? $0.reversed() : $0 }
        // A loop that starts somewhere else has its heights from there on
        if isLoop, let start = path.points.first, start != line.start, let heights, let near = line.nearest(to: start) {
            let i = min(heights.count - 1, Int((near.at / path.length * Double(heights.count)).rounded(.down)))
            trip.heights = Array(heights[i...] + heights[..<i])
        }
        return trip
    }
}

/// The heights along a trail. pipeline/trails.py measures in the same way.
public enum TrailHeights {
    /// How far apart the measured heights are, in meters.
    static func step(_ length: Double) -> Double { max(5, min(50, length / 40)) }

    /// Evens out heights at ``step``, because those of a map or a watch jump, and gives the meters up and down. Only what
    /// goes on for 5 m counts.
    static func measure(_ heights: [Double]) -> (even: [Double], up: Int, down: Int) {
        guard let first = heights.first, let last = heights.last else { return ([], 0, 0) }
        let wide = [first, first] + heights + [last, last]
        let even = heights.indices.map { i in wide[i ... i + 4].reduce(0, +) / 5 }
        var from = even[0], up = 0.0, down = 0.0
        for h in even {
            if h - from > 5 { up += h - from; from = h } else if from - h > 5 { down += from - h; from = h }
        }
        return (even, Int(up.rounded()), Int(down.rounded()))
    }

    /// As many as a picture of the way up and down needs.
    static func few(_ heights: [Double], most: Int = 120) -> [Int] {
        guard heights.count > most else { return heights.map { Int($0.rounded()) } }
        return (0 ..< most).map { Int(heights[Int((Double($0) / Double(most - 1) * Double(heights.count - 1)).rounded())].rounded()) }
    }
}
