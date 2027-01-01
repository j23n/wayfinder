import Foundation

/// The streets, water and green around a way, from which the watch draws its own small map.
public struct Sketch: Hashable, Sendable {
    /// In the order to draw them.
    public enum Kind: Int, CaseIterable, Sendable {
        case green, water, stream, path, rail, street, road
        public var isArea: Bool { self == .green || self == .water }
    }

    public struct Shape: Hashable, Sendable {
        public let kind: Kind
        /// One line, or an area's edges with those of its holes.
        public let lines: [[Coordinate]]
        public let box: Box

        /// Nil without any point.
        public init?(_ kind: Kind, _ lines: [[Coordinate]]) {
            guard let box = Box(lines.joined()) else { return nil }
            (self.kind, self.lines, self.box) = (kind, lines, box)
        }
    }

    public var shapes: [Shape]

    public init(_ shapes: [Shape] = []) { self.shapes = shapes }

    /// How many meters to each side of the way it has streets.
    public static func reach(_ mode: TravelMode) -> Double {
        switch mode {
        case .walk, .transit: 300
        case .bike: 450
        case .car: 800
        }
    }
}

/// Sent as the steps from each point to the next one, about a meter exact, because a city has thousands of points.
extension Sketch: Codable {
    private static let scale = 1e5

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        var bytes = Reader(bytes: [UInt8](try container.decode(Data.self))), lat = 0, lon = 0
        shapes = []
        while !bytes.isAtEnd {
            guard let kind = bytes.next().flatMap(Kind.init), let count = bytes.next() else { throw DecodingError.dataCorruptedError(in: container, debugDescription: "No shape") }
            var lines: [[Coordinate]] = []
            for _ in 0 ..< count {
                guard let points = bytes.next() else { throw DecodingError.dataCorruptedError(in: container, debugDescription: "No line") }
                var line: [Coordinate] = []
                for _ in 0 ..< points {
                    guard let y = bytes.step(), let x = bytes.step() else { throw DecodingError.dataCorruptedError(in: container, debugDescription: "No point") }
                    (lat, lon) = (lat &+ y, lon &+ x)
                    line.append(Coordinate(lat: Double(lat) / Self.scale, lon: Double(lon) / Self.scale))
                }
                lines.append(line)
            }
            if let shape = Shape(kind, lines) { shapes.append(shape) }
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var out: [UInt8] = [], lat = 0, lon = 0
        func write(_ value: Int) {
            var v = UInt(value)
            while v >= 0x80 {
                out.append(UInt8(v & 0x7F) | 0x80)
                v >>= 7
            }
            out.append(UInt8(v))
        }
        for shape in shapes {
            write(shape.kind.rawValue)
            write(shape.lines.count)
            for line in shape.lines {
                write(line.count)
                for p in line {
                    let y = Int((p.lat * Self.scale).rounded()), x = Int((p.lon * Self.scale).rounded())
                    for d in [y - lat, x - lon] { write(d < 0 ? -d * 2 - 1 : d * 2) }
                    (lat, lon) = (y, x)
                }
            }
        }
        var container = encoder.singleValueContainer()
        try container.encode(Data(out))
    }

    private struct Reader {
        let bytes: [UInt8]
        var at = 0
        var isAtEnd: Bool { at >= bytes.count }

        mutating func next() -> Int? {
            var value: UInt = 0, shift: UInt = 0
            while at < bytes.count, shift < 56 {
                let byte = bytes[at]
                at += 1
                value |= UInt(byte & 0x7F) << shift
                if byte < 0x80 { return Int(value) }
                shift += 7
            }
            return nil
        }

        mutating func step() -> Int? { next().map { $0 & 1 == 1 ? -($0 / 2) - 1 : $0 / 2 } }
    }
}

extension Trip {
    /// The parts of the way for which the watch gets the streets, one after another, in meters from the start. By public
    /// transport, only the walks: on a train, nobody needs the streets.
    public var sketched: [ClosedRange<Double>] {
        let walks: [(Double, Double)] = mode == .transit ? steps.filter { $0.ride == nil && $0.meters > 0 }.map { ($0.at, min(path.length, $0.at + $0.meters)) } : [(0, path.length)]
        return walks.flatMap { from, to -> [ClosedRange<Double>] in
            let count = max(1, Int(((to - from) / 5000).rounded(.up))), part = (to - from) / Double(count)
            return to > from ? (0 ..< count).map { from + Double($0) * part ... from + Double($0 + 1) * part } : []
        }
    }
}
