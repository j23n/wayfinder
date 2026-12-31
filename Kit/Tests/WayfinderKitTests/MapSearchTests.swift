import Foundation
import Testing
@testable import WayfinderKit

/// Search with the maps of Bologna and Gordes, 490 km apart, on the device.
@Suite struct MapSearchTests {
    let both: MapSearch, bologna: Coordinate, gordes: Coordinate

    init() throws {
        let packs = [try Packs.bologna.get(), try Packs.gordes.get()]
        both = MapSearch(packs.map(\.places))
        (bologna, gordes) = (packs[0].info.start.coordinate, packs[1].info.start.coordinate)
    }

    /// What many places are called or are: only the ones around the person, also when there are few.
    @Test(arguments: ["café", "restaurants", "pizza", "quiet café with a terrace", "pharmacy", "university", "books", "caf", "church", "supermarket"])
    func kindsAreNearby(_ text: String) {
        for origin in [bologna, gordes] {
            let hits = both.search(text, from: origin)
            #expect(!hits.isEmpty && hits.allSatisfy { $0.distance < 60_000 }, "\(text)")
        }
    }

    @Test func aNameNearbyComesFirst() {
        for (text, origin) in [("piazza", bologna), ("san", bologna), ("place", gordes), ("rue de la", gordes)] {
            #expect(both.search(text, from: origin).prefix(10).allSatisfy { $0.distance < 60_000 }, "\(text)")
        }
    }

    /// A name that only another map has is what the person means.
    @Test func findsANameFarAway() {
        #expect(both.search("Piazza Maggiore", from: gordes).first?.place.city == "Bologna")
        #expect(both.search("via zamboni 33", from: gordes).first?.place.title == "Via Zamboni 33")
        #expect(both.search("abbaye de senanque", from: bologna).first?.place.name.contains("Sénanque") == true)
        #expect(both.search("Gordes", from: bologna).first?.place.kindID == "place:village")
    }

    @Test func looksInATownOfAnotherMap() {
        let hits = both.search("café in Bologna", from: gordes)
        #expect(hits.count == 40 && hits.prefix(10).allSatisfy { $0.place.kindID == "cafe" && $0.place.coordinate.distance(to: bologna) < 5000 })
    }

    @Test func aKindThatIsOnlyFarAwayIsBetterThanNothing() {
        // From Milan, both maps are far, and Bologna is closer
        let milan = Coordinate(lat: 45.4642, lon: 9.19), hits = both.search("café", from: milan)
        #expect(hits.count == 40 && hits.allSatisfy { $0.place.coordinate.distance(to: bologna) < 60_000 })
    }

    @Test func theOrderOfTheMapsDoesNotMatter() throws {
        let other = MapSearch([try Packs.gordes.get().places, try Packs.bologna.get().places])
        for text in ["café", "san pietro", "via zamboni 33", "museum", "gordes", "restaurant in Roussillon"] {
            #expect(both.search(text, from: bologna).map(\.id) == other.search(text, from: bologna).map(\.id), "\(text)")
        }
    }

    /// Thousands of streets have "Via" in their name and "Bologna" in their address.
    @Test func aStreetWithTheTownsNameIsFound() throws {
        let hits = both.search("via bologna", from: bologna)
        #expect(hits.prefix(3).contains { Words.split($0.place.name) == ["via", "bologna"] })
    }

    @Test func onlyOneOfEachHouse() {
        let houses = both.search("via zamboni 33", from: bologna).filter { $0.place.kindID == "address" }
        #expect(Set(houses.map { $0.place.name + $0.place.city }).count == houses.count)
    }

    @Test func aCancelledSearchStops() async {
        let (both, bologna) = (both, bologna)
        let task = Task { () -> [Hit] in
            while !Task.isCancelled { await Task.yield() }
            return both.search("restaurant", from: bologna)
        }
        task.cancel()
        #expect(await task.value.isEmpty)
    }

    @Test func foldsPlainAndAccentedNames() {
        #expect(Words.split("Caffè Straße, 12") == ["caffe", "strasse", "12"] && Words.split("CAFE Bar") == ["cafe", "bar"])
    }
}
