import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

/// What is in a GPX file: trails, or only places.
public struct GPX: Hashable, Sendable {
    /// Its tracks, or its planned routes when it has no track.
    public var trails: [Trail] = []
    /// Its single points. A file with one trail has them on the trail.
    public var places: [Place] = []

    public enum Problem: Error { case nothing }

    /// - Parameter name: what a trail without a name is called, such as the name of the file.
    public init(_ data: Data, name: String = "") throws {
        let reader = Reader(), parser = XMLParser(data: data)
        parser.delegate = reader
        // A file that breaks off still has the start of the trail
        _ = parser.parse()
        let lines = reader.tracks.contains { $0.count > 1 } ? reader.tracks : reader.routes
        trails = lines.filter { $0.count > 1 }.enumerated().compactMap { i, line in
            line.trail(name: line.name.isEmpty ? (reader.title.isEmpty ? name : reader.title) + (i > 0 ? " \(i + 1)" : "") : line.name)
        }
        // The same line twice is one trail
        var seen: Set<String> = []
        trails = trails.filter { seen.insert($0.id).inserted }
        places = reader.points.map { Place.point($0.coordinate, name: $0.name) }
        let named = reader.points.filter { !$0.name.isEmpty }
        if trails.count == 1, !named.isEmpty { trails[0].points = named }
        if trails.isEmpty, places.isEmpty { throw Problem.nothing }
    }
}

/// A track or a planned route, as the file has it.
private struct Line {
    var name = "", type = ""
    /// A track can have breaks. They're gaps only when they are wide.
    var parts: [[(at: Coordinate, height: Double?)]] = []

    var count: Int { parts.reduce(0) { $0 + $1.count } }

    func trail(name: String) -> Trail? {
        var joined: [[(at: Coordinate, height: Double?)]] = []
        for part in parts where !part.isEmpty {
            // A watch that was paused goes on close by
            if let last = joined.last?.last, let next = part.first, last.at.distance(to: next.at) < 200 { joined[joined.count - 1] += part } else { joined.append(part) }
        }
        joined.removeAll { $0.count < 2 }
        let all = joined.joined().map(\.at)
        guard let first = all.first, all.contains(where: { $0.distance(to: first) > 10 }) else { return nil }
        var trail = Trail(id: "g" + TrailLine.hash(all), name: name.trimmingCharacters(in: .whitespacesAndNewlines), kind: kind, line: TrailLine(joined.map { Self.simple($0.map(\.at)) }))
        if let heights = heights(joined) {
            let measured = TrailHeights.measure(heights)
            (trail.heights, trail.ascent, trail.descent) = (TrailHeights.few(measured.even), measured.up, measured.down)
        }
        return trail
    }

    private var kind: Trail.Kind {
        let type = type.lowercased()
        if type.contains("mtb") || type.contains("mountain") && type.contains("bik") { return .mountainBiking }
        return ["cycl", "bik", "rad", "vélo", "velo", "ride"].contains { type.contains($0) } ? .biking : .hiking
    }

    /// The heights at even distances. Nil when most points have none.
    private func heights(_ parts: [[(at: Coordinate, height: Double?)]]) -> [Double]? {
        var known: [(at: Double, height: Double)] = [], at = 0.0, count = 0
        for part in parts {
            for (i, p) in part.enumerated() {
                if i > 0 { at += part[i - 1].at.distance(to: p.at) }
                count += 1
                if let h = p.height { known.append((at, h)) }
            }
        }
        // Some apps write 0 for every point when they know none
        guard known.count > 1, known.count * 2 >= count, known.contains(where: { $0.height != 0 }) else { return nil }
        let steps = max(1, Int((at / TrailHeights.step(at)).rounded()))
        var i = 0
        return (0 ... steps).map { n in
            let m = at * Double(n) / Double(steps)
            while i < known.count - 2, known[i + 1].at < m { i += 1 }
            let (a, b) = (known[i], known[i + 1])
            return a.height + (b.height - a.height) * (b.at > a.at ? min(1, max(0, (m - a.at) / (b.at - a.at))) : 0)
        }
    }

    /// Without the points that are less than 3 m off the line between the others. A watch writes one each second.
    static func simple(_ points: [Coordinate]) -> [Coordinate] {
        guard points.count > 2 else { return points }
        let ky = 111_195.0, kx = ky * cos(points[0].lat * .pi / 180)
        var keeps = [Bool](repeating: false, count: points.count), open = [(0, points.count - 1)]
        (keeps[0], keeps[points.count - 1]) = (true, true)
        while let (a, b) = open.popLast() {
            guard b - a > 1 else { continue }
            let p = points[a], dx = (points[b].lon - p.lon) * kx, dy = (points[b].lat - p.lat) * ky, l2 = dx * dx + dy * dy
            var most = 0.0, at = a
            for i in a + 1 ..< b {
                let x = (points[i].lon - p.lon) * kx, y = (points[i].lat - p.lat) * ky, t = l2 > 0 ? min(1, max(0, (x * dx + y * dy) / l2)) : 0
                let off = hypot(x - dx * t, y - dy * t)
                if off > most { (most, at) = (off, i) }
            }
            if most > 3 { keeps[at] = true; open += [(a, at), (at, b)] }
        }
        return points.indices.filter { keeps[$0] }.map { points[$0] }
    }
}

extension TrailLine {
    /// The same for the same line on every device and in every version, whatever is left out of the line later. Never change it.
    static func hash(_ points: [Coordinate]) -> String {
        // FNV-1a
        var hash: UInt64 = 0xCBF2_9CE4_8422_2325
        for p in points {
            for v in [p.lat, p.lon] {
                var bits = UInt32(bitPattern: Int32((v * 1e5).rounded()))
                for _ in 0 ..< 4 { hash = (hash ^ UInt64(bits & 0xFF)) &* 0x0000_0100_0000_01B3; bits >>= 8 }
            }
        }
        let hex = String(hash, radix: 16)
        return String(repeating: "0", count: 16 - hex.count) + hex
    }
}

private final class Reader: NSObject, XMLParserDelegate {
    var title = "", tracks: [Line] = [], routes: [Line] = [], points: [Trail.Point] = []
    private var path: [String] = [], text = ""

    func parser(_ parser: XMLParser, didStartElement element: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
        let element = Self.plain(element)
        path.append(element)
        text = ""
        let at = attributes["lat"].flatMap(Double.init).flatMap { lat in
            attributes["lon"].flatMap(Double.init).flatMap { lon in abs(lat) <= 90 && abs(lon) <= 180 ? Coordinate(lat: lat, lon: lon) : nil }
        }
        switch element {
        case "trk": tracks.append(Line())
        case "trkseg": if !tracks.isEmpty { tracks[tracks.count - 1].parts.append([]) }
        case "rte": routes.append(Line(parts: [[]]))
        case "trkpt": if let at, let t = tracks.indices.last, let s = tracks[t].parts.indices.last { tracks[t].parts[s].append((at, nil)) } else { path[path.count - 1] = "" }
        case "rtept": if let at, let r = routes.indices.last { routes[r].parts[0].append((at, nil)) } else { path[path.count - 1] = "" }
        case "wpt": if let at { points.append(Trail.Point(name: "", coordinate: at)) } else { path[path.count - 1] = "" }
        default: break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }
    func parser(_ parser: XMLParser, foundCDATA block: Data) { text += String(decoding: block, as: UTF8.self) }

    func parser(_ parser: XMLParser, didEndElement element: String, namespaceURI: String?, qualifiedName: String?) {
        _ = path.popLast()
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        text = ""
        // Only what is right inside of these. Extensions have names and types of their own.
        switch (path.last, Self.plain(element)) {
        case ("metadata", "name"): title = value
        case ("trk", "name"): tracks[tracks.count - 1].name = value
        case ("trk", "type"): tracks[tracks.count - 1].type = value
        case ("rte", "name"): routes[routes.count - 1].name = value
        case ("rte", "type"): routes[routes.count - 1].type = value
        case ("wpt", "name"): points[points.count - 1].name = value
        case ("trkpt", "ele"):
            let t = tracks.count - 1, s = tracks[t].parts.count - 1, p = tracks[t].parts[s].count - 1
            tracks[t].parts[s][p].height = Self.height(value)
        case ("rtept", "ele"):
            let r = routes.count - 1, p = routes[r].parts[0].count - 1
            routes[r].parts[0][p].height = Self.height(value)
        default: break
        }
    }

    private static func height(_ text: String) -> Double? { Double(text).flatMap { $0 > -500 && $0 < 9000 ? $0 : nil } }
    private static func plain(_ element: String) -> String { element.split(separator: ":").last.map(String.init) ?? element }
}

extension Trail {
    /// The trail as a GPX file, for other apps.
    public func gpx(name: String? = nil) -> Data {
        let safe = { (s: String) in
            s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
        }
        let at = { (c: Coordinate) in String(format: "lat=\"%.6f\" lon=\"%.6f\"", c.lat, c.lon) }
        var out = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<gpx version=\"1.1\" creator=\"Wayfinder\" xmlns=\"http://www.topografix.com/GPX/1/1\">\n"
        if !isFromFile { out += "<metadata><copyright author=\"OpenStreetMap contributors\"><license>https://www.openstreetmap.org/copyright</license></copyright></metadata>\n" }
        for p in points ?? [] { out += "<wpt \(at(p.coordinate))><name>\(safe(p.name))</name></wpt>\n" }
        let type = switch kind { case .hiking: "hiking"; case .biking: "cycling"; case .mountainBiking: "mtb" }
        out += "<trk><name>\(safe(name ?? title))</name><type>\(type)</type>\n"
        let length = length, high = heights.flatMap { $0.count > 1 && length > 0 ? $0 : nil }
        var before = 0.0
        for part in line.parts {
            out += "<trkseg>\n"
            // A straight stretch has few points, but it goes up and down too
            var ms = Set(part.meters)
            if let high { ms.formUnion(stride(from: 0, to: part.length, by: max(10, length / Double(high.count - 1)))) }
            for m in ms.sorted() {
                let height = high.map { h -> Double in
                    let x = (before + m) / length * Double(h.count - 1), i = min(h.count - 2, Int(x))
                    return Double(h[i]) + Double(h[i + 1] - h[i]) * (x - Double(i))
                }
                out += "<trkpt \(at(part.point(at: m)))>" + (height.map { String(format: "<ele>%.1f</ele>", $0) } ?? "") + "</trkpt>\n"
            }
            out += "</trkseg>\n"
            before += part.length
        }
        return Data((out + "</trk>\n</gpx>\n").utf8)
    }
}
