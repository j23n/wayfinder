import Foundation

extension [Pack] {
    /// What the watch draws around a part of a way, from the same tiles as the iPhone's map.
    public func sketch(along path: Path, mode: TravelMode) -> Sketch {
        guard let near = Near(path, reach: Sketch.reach(mode)) else { return Sketch() }
        let drawn = near.tiles.flatMap { tile in
            filter { $0.covers(z: Near.zoom, x: tile.x, y: tile.y) }.flatMap { pack -> [Sketch.Shape] in
                guard let data = pack.tile(z: Near.zoom, x: tile.x, y: tile.y), let map = MapTile(data, only: MapTile.sketched) else { return [] }
                return map.shapes(at: tile, near: near, mode: mode)
            }
        }
        return Sketch(drawn)
    }
}

/// A point in units of the tiles of `Near.zoom`, of which each has `Near.side`.
private struct Spot { var x, y: Double }

private struct Tile: Hashable { var x, y: Int }

/// The squares of a grid that are close to a way.
private struct Near {
    static let zoom = 14
    static let side = 4096.0
    private static let all = Double(1 << zoom) * side
    /// Of a square, in the tiles' units.
    private let size: Double
    private var squares: Set<Tile> = []
    /// How many units a meter has here.
    let meter: Double

    init?(_ path: Path, reach: Double) {
        guard let middle = path.points.isEmpty ? nil : path.point(at: path.length / 2) else { return nil }
        meter = Self.all / (40_075_017 * cos(middle.lat * .pi / 180))
        size = 50 * meter
        let wide = Int((reach / 50).rounded(.up))
        var last: Tile?
        for m in stride(from: 0, through: path.length, by: 25) {
            let here = square(Self.spot(path.point(at: m)))
            guard here != last else { continue }
            last = here
            for dx in -wide ... wide { for dy in -wide ... wide where dx * dx + dy * dy <= wide * wide { squares.insert(Tile(x: here.x + dx, y: here.y + dy)) } }
        }
    }

    /// From west to east and north to south, so that one shape isn't far from the next.
    var tiles: [Tile] {
        let n = size / Self.side
        let all = Set(squares.map { Tile(x: Int((Double($0.x) * n).rounded(.down)), y: Int((Double($0.y) * n).rounded(.down))) })
        return all.sorted { ($0.x, $0.y) < ($1.x, $1.y) }
    }

    private func square(_ s: Spot) -> Tile { Tile(x: Int((s.x / size).rounded(.down)), y: Int((s.y / size).rounded(.down))) }

    func has(_ s: Spot) -> Bool { squares.contains(square(s)) }

    /// Whether any of a line is close, also between two points far from each other.
    func has(_ a: Spot, _ b: Spot) -> Bool {
        let count = max(1, Int((hypot(b.x - a.x, b.y - a.y) / size).rounded(.up)))
        return (0 ... count).contains { has(Spot(x: a.x + (b.x - a.x) * Double($0) / Double(count), y: a.y + (b.y - a.y) * Double($0) / Double(count))) }
    }

    /// Whether the box around an area has anything close in it.
    func hasBox(around line: [Spot]) -> Bool {
        guard let first = line.first else { return false }
        var (low, high) = (first, first)
        for s in line { (low, high) = (Spot(x: min(low.x, s.x), y: min(low.y, s.y)), Spot(x: max(high.x, s.x), y: max(high.y, s.y))) }
        let a = square(low), b = square(high)
        return (a.x ... b.x).contains { x in (a.y ... b.y).contains { squares.contains(Tile(x: x, y: $0)) } }
    }

    static func spot(_ c: Coordinate) -> Spot {
        let lat = c.lat * .pi / 180
        return Spot(x: (c.lon + 180) / 360 * all, y: (1 - asinh(tan(lat)) / .pi) / 2 * all)
    }

    static func coordinate(_ s: Spot) -> Coordinate { Coordinate(lat: atan(sinh(.pi * (1 - 2 * s.y / all))) * 180 / .pi, lon: s.x / all * 360 - 180) }
}

extension MapTile {
    fileprivate static let sketched: Set<String> = ["ground", "land", "area", "water", "waterway", "road"]

    /// What a feature is on the watch's map, or nil when it isn't there. Each mode has the streets that count for it.
    private static func kind(in layer: String, _ tags: [String: String], _ mode: TravelMode) -> Sketch.Kind? {
        let name = tags["class"] ?? "", isInTunnel = tags["level"] == "tunnel"
        switch layer {
        case "water": return .water
        case "waterway": return name == "ditch" ? nil : .stream
        case "land": return name == "wood" || name == "grass" ? .green : nil
        case "area": return ["park", "cemetery", "pitch"].contains(name) ? .green : nil
        case "road":
            switch name {
            case "motorway", "trunk", "primary", "secondary": return isInTunnel && mode != .car ? nil : .road
            case "tertiary", "minor": return isInTunnel && mode != .car ? nil : .street
            case "pedestrian", "service": return isInTunnel || mode == .car ? nil : .street
            case "path", "steps", "cycleway", "track": return isInTunnel || mode == .car ? nil : .path
            case "rail", "tram": return isInTunnel ? nil : .rail
            default: return nil
            }
        default: return nil
        }
    }

    fileprivate func shapes(at tile: Tile, near: Near, mode: TravelMode) -> [Sketch.Shape] {
        // What nobody can see on such a small screen
        let least = (mode == .car ? 4 : 2) * near.meter
        return layers.flatMap { layer -> [Sketch.Shape] in
            let name = String(decoding: layer.name, as: UTF8.self), unit = Near.side / Double(max(1, layer.extent))
            return layer.features.flatMap { feature -> [Sketch.Shape] in
                let kind: Sketch.Kind?
                // Only the sea has a number here, and it isn't text
                if name == "ground" { kind = layer.number("sea", of: feature) == 1 ? .water : nil } else { kind = Self.kind(in: name, layer.texts(of: feature), mode) }
                guard let kind else { return [] }
                let lines = feature.lines.map { $0.map { Spot(x: Double(tile.x) * Near.side + Double($0.x) * unit, y: Double(tile.y) * Near.side + Double($0.y) * unit) } }
                if kind.isArea {
                    guard lines.contains(where: near.hasBox), lines.contains(where: { Self.width(of: $0) > 10 * least }) else { return [] }
                    return [Sketch.Shape(kind, lines.map { Self.simpler($0, least) }.filter { $0.count > 2 }.map { $0.map(Near.coordinate) })].compactMap(\.self)
                }
                return lines.flatMap { Self.parts(of: $0, near: near) }.compactMap { Sketch.Shape(kind, [Self.simpler($0, least).map(Near.coordinate)]) }
            }
        }
    }

    private static func width(of line: [Spot]) -> Double {
        let x = line.map(\.x), y = line.map(\.y)
        return max((x.max() ?? 0) - (x.min() ?? 0), (y.max() ?? 0) - (y.min() ?? 0))
    }

    /// The parts of a line that are close to the way.
    private static func parts(of line: [Spot], near: Near) -> [[Spot]] {
        var out: [[Spot]] = [], isOpen = false
        for (a, b) in zip(line, line.dropFirst()) {
            guard near.has(a, b) else { isOpen = false; continue }
            if isOpen { out[out.count - 1].append(b) } else { out.append([a, b]) }
            isOpen = true
        }
        return out
    }

    /// The line without the points that are closer to it than `least` (Douglas and Peucker's way).
    private static func simpler(_ line: [Spot], _ least: Double) -> [Spot] {
        guard line.count > 2 else { return line }
        var keeps = [Bool](repeating: false, count: line.count), open = [(0, line.count - 1)]
        (keeps[0], keeps[line.count - 1]) = (true, true)
        while let (i, j) = open.popLast() {
            guard j > i + 1 else { continue }
            let a = line[i], b = line[j], dx = b.x - a.x, dy = b.y - a.y, l2 = dx * dx + dy * dy
            var far = (at: i, off: 0.0)
            for k in i + 1 ..< j {
                let p = line[k], t = l2 > 0 ? min(1, max(0, ((p.x - a.x) * dx + (p.y - a.y) * dy) / l2)) : 0
                let off = hypot(p.x - a.x - t * dx, p.y - a.y - t * dy)
                if off > far.off { far = (k, off) }
            }
            guard far.off > least else { continue }
            keeps[far.at] = true
            open += [(i, far.at), (far.at, j)]
        }
        return zip(line, keeps).filter(\.1).map(\.0)
    }
}
