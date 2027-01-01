import Foundation

/// A tile of the drawn map, in the Mapbox Vector Tile format, taken apart far enough to put several into one.
///
/// Each map's tiles end at the edge of its area, and a tile of a low zoom can hold more than one area. The drawn map
/// only takes one tile for a place, and in that only the first layer of a name.
struct MapTile {
    struct Layer {
        var name: [UInt8] = []
        var version = 2, extent = 4096
        var keys: [[UInt8]] = [], values: [[UInt8]] = []
        var features: [Feature] = []
    }

    struct Feature {
        /// Pairs of a key and a value, as places in the layer's lists.
        var tags: [Int] = []
        /// Everything else, as it was.
        var rest: [UInt8] = []
    }

    var layers: [Layer] = []

    /// - Parameter only: the layers that count, by their names, or nil for all.
    init?(_ data: Data, only: Set<String>? = nil) {
        guard let fields = Self.fields(of: [UInt8](data)) else { return nil }
        for f in fields where f.number == 3 {
            guard let inside = Self.fields(of: f.bytes) else { return nil }
            if let only, let name = inside.first(where: { $0.number == 1 })?.bytes, !only.contains(String(decoding: name, as: UTF8.self)) { continue }
            var layer = Layer()
            for g in inside {
                switch g.number {
                case 1: layer.name = g.bytes
                case 2:
                    guard let parts = Self.fields(of: g.bytes) else { return nil }
                    var feature = Feature()
                    for p in parts {
                        if p.number == 2 {
                            guard let tags = Self.numbers(in: p.bytes) else { return nil }
                            feature.tags += tags
                        } else { feature.rest += p.whole }
                    }
                    layer.features.append(feature)
                case 3: layer.keys.append(g.bytes)
                case 4: layer.values.append(g.bytes)
                case 5: layer.extent = g.value
                case 15: layer.version = g.value
                default: break
                }
            }
            layers.append(layer)
        }
    }

    /// Adds another map's layers, each to the one with the same name.
    mutating func add(_ other: MapTile) {
        for layer in other.layers {
            guard let i = layers.firstIndex(where: { $0.name == layer.name && $0.extent == layer.extent }) else { layers.append(layer); continue }
            let keys = layers[i].keys.count, values = layers[i].values.count
            layers[i].keys += layer.keys
            layers[i].values += layer.values
            layers[i].features += layer.features.map { f in
                Feature(tags: f.tags.enumerated().map { $0.offset.isMultiple(of: 2) ? $0.element + keys : $0.element + values }, rest: f.rest)
            }
        }
    }

    var data: Data {
        var out: [UInt8] = []
        for layer in layers {
            var inside: [UInt8] = []
            Self.write(layer.version, 15, to: &inside)
            Self.write(layer.name, 1, to: &inside)
            for f in layer.features {
                var tags: [UInt8] = []
                for t in f.tags { Self.write(t, to: &tags) }
                var feature: [UInt8] = []
                if !tags.isEmpty { Self.write(tags, 2, to: &feature) }
                Self.write(feature + f.rest, 2, to: &inside)
            }
            for k in layer.keys { Self.write(k, 3, to: &inside) }
            for v in layer.values { Self.write(v, 4, to: &inside) }
            Self.write(layer.extent, 5, to: &inside)
            Self.write(inside, 3, to: &out)
        }
        return Data(out)
    }

    // MARK: Protocol buffers

    /// A key's value, as a field with the number of its type.
    fileprivate static func value(_ bytes: [UInt8]) -> (text: String?, number: Int?) {
        guard let f = fields(of: bytes)?.first else { return (nil, nil) }
        return switch f.number {
        case 1: (String(decoding: f.bytes, as: UTF8.self), nil)
        // A double and a float, whose whole numbers can be read exactly
        case 3: (nil, f.whole.count == 9 ? Int(exactly: Double(bitPattern: f.whole.dropFirst().reversed().reduce(0) { $0 << 8 | UInt64($1) })) : nil)
        case 2: (nil, f.whole.count == 5 ? Int(exactly: Float(bitPattern: f.whole.dropFirst().reversed().reduce(0) { $0 << 8 | UInt32($1) })) : nil)
        case 6: (nil, f.value & 1 == 1 ? -(f.value >> 1) - 1 : f.value >> 1)
        default: (nil, f.value)
        }
    }

    /// A feature's lines, or the edges of its areas, in the layer's units.
    fileprivate static func lines(in rest: [UInt8]) -> [[(x: Int, y: Int)]] {
        guard let geometry = fields(of: rest)?.first(where: { $0.number == 4 }), let all = numbers(in: geometry.bytes) else { return [] }
        var out: [[(x: Int, y: Int)]] = [], x = 0, y = 0, i = 0
        func step(_ v: Int) -> Int { v & 1 == 1 ? -(v >> 1) - 1 : v >> 1 }
        while i < all.count {
            let command = all[i] & 7, count = all[i] >> 3
            i += 1
            if command == 7 {
                if let last = out.indices.last, let first = out[last].first { out[last].append(first) }
                continue
            }
            for _ in 0 ..< max(0, count) {
                guard i + 1 < all.count else { return out }
                (x, y) = (x &+ step(all[i]), y &+ step(all[i + 1]))
                i += 2
                if command == 1 { out.append([(x, y)]) } else if !out.isEmpty { out[out.count - 1].append((x, y)) }
            }
        }
        return out
    }

    private struct Field {
        var number: Int
        /// The number itself, when the field is one.
        var value = 0
        /// The content, when the field has a length.
        var bytes: [UInt8] = []
        /// The field with its head.
        var whole: [UInt8] = []
    }

    private static func fields(of b: [UInt8]) -> [Field]? {
        var out: [Field] = [], at = 0
        while at < b.count {
            let start = at
            guard let head = number(in: b, &at) else { return nil }
            var f = Field(number: head >> 3)
            switch head & 7 {
            case 0:
                guard let v = number(in: b, &at) else { return nil }
                f.value = v
            case 1: at += 8
            case 2:
                guard let size = number(in: b, &at), size >= 0, size <= b.count - at else { return nil }
                f.bytes = Array(b[at ..< at + size])
                at += size
            case 5: at += 4
            default: return nil
            }
            guard at <= b.count else { return nil }
            f.whole = Array(b[start ..< at])
            out.append(f)
        }
        return out
    }

    private static func number(in b: [UInt8], _ at: inout Int) -> Int? {
        var value: UInt64 = 0, shift: UInt64 = 0
        while at < b.count, shift < 64 {
            let byte = b[at]
            at += 1
            value |= UInt64(byte & 0x7F) << shift
            if byte < 0x80 { return Int(truncatingIfNeeded: value) }
            shift += 7
        }
        return nil
    }

    private static func numbers(in b: [UInt8]) -> [Int]? {
        var out: [Int] = [], at = 0
        while at < b.count {
            guard let v = number(in: b, &at) else { return nil }
            out.append(v)
        }
        return out
    }

    private static func write(_ value: Int, to out: inout [UInt8]) {
        var v = UInt64(bitPattern: Int64(value))
        while v >= 0x80 {
            out.append(UInt8(v & 0x7F) | 0x80)
            v >>= 7
        }
        out.append(UInt8(v))
    }

    private static func write(_ value: Int, _ field: Int, to out: inout [UInt8]) {
        write(field << 3, to: &out)
        write(value, to: &out)
    }

    private static func write(_ bytes: [UInt8], _ field: Int, to out: inout [UInt8]) {
        write(field << 3 | 2, to: &out)
        write(bytes.count, to: &out)
        out += bytes
    }
}

extension MapTile.Layer {
    /// What a feature says in words.
    func texts(of feature: MapTile.Feature) -> [String: String] {
        var out: [String: String] = [:]
        for i in stride(from: 0, to: feature.tags.count - 1, by: 2) {
            guard keys.indices.contains(feature.tags[i]), values.indices.contains(feature.tags[i + 1]), let text = MapTile.value(values[feature.tags[i + 1]]).text else { continue }
            out[String(decoding: keys[feature.tags[i]], as: UTF8.self)] = text
        }
        return out
    }

    /// A feature's whole number under a key.
    func number(_ key: String, of feature: MapTile.Feature) -> Int? {
        for i in stride(from: 0, to: feature.tags.count - 1, by: 2) where keys.indices.contains(feature.tags[i]) && keys[feature.tags[i]] == Array(key.utf8) {
            return values.indices.contains(feature.tags[i + 1]) ? MapTile.value(values[feature.tags[i + 1]]).number : nil
        }
        return nil
    }
}

extension MapTile.Feature {
    var lines: [[(x: Int, y: Int)]] { MapTile.lines(in: rest) }
}

extension [Pack] {
    /// The tile that these maps have together, or nil when none has anything there.
    public func tile(z: Int, x: Int, y: Int) -> Data? {
        let all = filter { $0.covers(z: z, x: x, y: y) }.compactMap { $0.tile(z: z, x: x, y: y) }
        guard all.count > 1, var first = all.first.flatMap({ MapTile($0) }) else { return all.first }
        for other in all.dropFirst().compactMap({ MapTile($0) }) { first.add(other) }
        return first.data
    }
}

/// The tiles of the world around the maps: land and sea in steps of height, forests, sand, ice, roads and borders.
public final class WorldTiles: Sendable {
    private let tiles: Database

    public init(file: URL) throws { tiles = try Database(readOnly: file) }

    /// A tile, unpacked, or nil when it has none of these.
    public func tile(z: Int, x: Int, y: Int) -> Data? {
        let found = try? tiles.rows("SELECT tile_data FROM tiles WHERE zoom_level=? AND tile_column=? AND tile_row=?", [.int(z), .int(x), .int((1 << z) - 1 - y)]) { $0.bytes(0) }
        return found?.first.flatMap { Data($0).unpacked() }
    }
}
