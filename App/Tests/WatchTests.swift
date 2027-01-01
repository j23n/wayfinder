import Foundation
import Testing
import WayfinderKit
@testable import Wayfinder

/// What the iPhone answers the watch, with the real maps.
@MainActor @Suite(.serialized) struct WatchTests {
    private func model() throws -> AppModel {
        let name = "test-" + UUID().uuidString, support = URL.temporaryDirectory.appending(path: name)
        try TestMaps.put(in: support)
        return AppModel(support: support, defaults: try #require(UserDefaults(suiteName: name)), location: LocationService(isLive: false))
    }

    @Test func findsPlacesAndWays() async throws {
        let m = try model(), here = try #require(m.library.pack("bologna")).info.start.coordinate
        guard case .spots(let spots) = await m.answer(.search("café", near: here)), let spot = spots.first else { Issue.record("no cafés"); return }
        #expect(spots.count <= 12 && !spot.name.isEmpty && !spot.note.isEmpty)
        for mode in [TravelMode.walk, .bike, .car] {
            guard case .way(let trip) = await m.answer(.way(to: spot, from: here, mode: mode, heading: nil)) else { Issue.record("no way by \(mode)"); continue }
            #expect(trip.mode == mode && trip.steps.count > 1 && trip.steps.allSatisfy(\.lanes.isEmpty))
        }
    }

    @Test func findsTheNextDepartures() async throws {
        let m = try model(), here = Coordinate(lat: 44.49381, lon: 11.34293)
        let airport = Wrist.Spot(id: "a", name: "Airport", symbol: "airplane", group: "transport", coordinate: Coordinate(lat: 44.52953, lon: 11.29338), note: "")
        guard case .departures(let next) = await m.answer(.way(to: airport, from: here, mode: .transit, heading: nil)) else { Issue.record("no departures"); return }
        let leaves = next.trips.compactMap(\.leave)
        #expect(!leaves.isEmpty && leaves.count <= 6 && leaves == leaves.sorted() && next.zone == "Europe/Rome")
        #expect(next.trips.allSatisfy { $0.mode == .transit && !$0.rides.isEmpty && $0.parts.contains { $0.ride != nil } })
    }

    @Test func saysWhenThereIsNoMap() async throws {
        let m = try model(), here = try #require(m.library.pack("bologna")).info.start.coordinate
        let sea = Wrist.Spot(id: "p", name: "Sea", symbol: "mappin", group: "other", coordinate: here.moved(100_000, bearing: 90), note: "")
        #expect(await m.answer(.way(to: sea, from: here, mode: .walk, heading: nil)) == .problem(.noMap))
    }

    /// The watch has the last places and the saved ones before anyone asks.
    @Test func sendsTheLastAndTheSavedPlaces() throws {
        let m = try model(), here = try #require(m.library.pack("bologna")).info.start.coordinate
        let last = Place.point(here, name: "Last"), saved = Place.point(here.moved(100, bearing: 0), name: "Saved"), far = Place.point(Coordinate(lat: 0, lon: 0), name: "Far")
        for place in [saved, last] { m.settings.recents.add(place: place) }
        for place in [last, far, saved] { m.store.saved.save(place) }
        let other = Place.point(here.moved(200, bearing: 0), name: "Other")
        m.store.saved.save(other)
        #expect(m.known.spots.map(\.name) == ["Last", "Saved", "Other"])
        #expect(m.known.spots.map(\.note) == ["Recent", "Recent", "Want to go"])
    }
}
