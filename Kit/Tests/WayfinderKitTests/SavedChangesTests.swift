import Foundation
import Testing
@testable import WayfinderKit

@Suite struct SavedChangesTests {
    private let day = Date(timeIntervalSince1970: 1_800_000_000)

    private func place(_ id: String) -> Place { Place(id: id, name: "Place " + id, kind: "cafe", coordinate: Coordinate(lat: 43.9, lon: 5.2)) }

    @Test func aFreshDeviceHasNothingToTell() {
        #expect(Saved().changes(since: Saved(lists: [], places: [])).isEmpty)
        #expect(Saved(lists: [], places: []).completed == Saved())
    }

    @Test func changesLeadFromOneVersionToTheOther() throws {
        var old = Saved()
        old.save(place("n1"), at: day)
        old.save(place("n2"), at: day)
        var new = old
        new.remove("n1")
        let added = new.add(listNamed: "Food")
        let food = try #require(added)
        new.save(place("n3"), to: food, at: day)
        new.rename(Saved.first, to: "Someday")
        let changes = new.changes(since: old)
        #expect(changes.removedPlaces == ["n1"])
        #expect(changes.places.map(\.id) == ["n3"])
        #expect(Set(changes.lists.map(\.name)) == ["Food", "Someday"])
        #expect(old.applying(changes) == new)
        #expect(new.changes(since: new).isEmpty)
    }

    @Test func whatHappensMeanwhileIsKept() {
        var handed = Saved()
        handed.save(place("n1"), at: day)
        // Another device added a place, and the person removed one here at the same time.
        var arrived = handed
        arrived.save(place("n2"), at: day)
        var here = handed
        here.remove("n1")
        let both = arrived.applying(here.changes(since: handed))
        #expect(both.all.map(\.id) == ["n2"])
    }

    @Test func aPlaceWhoseListIsGoneMovesToTheFirst() {
        let saved = Saved(lists: [SavedList(id: "a", name: "A", added: day)], places: [SavedPlace(place: place("n1"), list: "gone", added: day)])
        #expect(saved.list(of: "n1")?.name == "A")
        #expect(saved.places(in: saved.lists[0]).count == 1)
    }
}
