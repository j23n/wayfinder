import Foundation
import Testing
@testable import WayfinderKit

@Suite struct MapTileTests {
    private func names(_ tile: MapTile, _ layer: String) -> [String] {
        guard let l = tile.layers.first(where: { $0.name == Array(layer.utf8) }), let key = l.keys.indices.first(where: { l.keys[$0] == Array("name".utf8) }) else { return [] }
        // A text's value has two bytes in front: its kind and its length
        let keys: [Int] = l.keys.indices.filter { l.keys[$0] == l.keys[key] }
        var out: [String] = []
        for f in l.features {
            for i in stride(from: 0, to: f.tags.count - 1, by: 2) where keys.contains(f.tags[i]) {
                out.append(String(decoding: l.values[f.tags[i + 1]].dropFirst(2), as: UTF8.self))
                break
            }
        }
        return out
    }

    private func count(_ tile: MapTile) -> Int {
        var all = 0
        for layer in tile.layers { all += layer.features.count }
        return all
    }

    @Test func putsTwoMapsIntoOneTile() throws {
        // The tiles of zoom 8 around Avignon and Bologna, as if they were one place
        let gordes = try #require(try Packs.gordes.get().tile(z: 8, x: 131, y: 93)), bologna = try #require(try Packs.bologna.get().tile(z: 8, x: 136, y: 92))
        let a = try #require(MapTile(gordes)), b = try #require(MapTile(bologna))
        #expect(!names(a, "place").isEmpty && !names(b, "place").isEmpty)
        var both = a
        both.add(b)
        let read = try #require(MapTile(both.data))
        let places: [String] = names(a, "place") + names(b, "place")
        #expect(names(read, "place") == places)
        let layers = Set(read.layers.map(\.name))
        #expect(layers.count == read.layers.count)
        #expect(count(read) == count(a) + count(b))
    }

    @Test func tellsWhatIsNoTile() { #expect(MapTile(Data([0x1A, 0x7F, 1])) == nil) }

    @Test func endsAtTheEdgeOfTheArea() throws {
        // Ferrara and Modena are on Bologna's tiles, but not in its area
        for x in 135 ... 136 { for y in 91 ... 92 {
            guard let data = try Packs.bologna.get().tile(z: 8, x: x, y: y) else { continue }
            let places = names(try #require(MapTile(data)), "place")
            #expect(!places.contains("Ferrara") && !places.contains("Modena"))
        } }
    }
}
