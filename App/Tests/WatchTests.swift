import CoreLocation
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

    @Test func sendsTheStreetsAlongAWay() async throws {
        let m = try model(), here = try #require(m.library.pack("bologna")).info.start.coordinate
        guard case .streets(let found) = await m.answer(.streets(along: Path([here, here.moved(500, bearing: 90)]), mode: .walk)) else { Issue.record("no streets"); return }
        #expect(found.shapes.count { $0.kind == .street } > 20)
    }

    /// The watch hears about a trip on the iPhone, gets it, and can end it. It hears nothing about a preview.
    @Test func handsATripToTheWatch() async throws {
        let m = try model(), here = try #require(m.library.pack("bologna")).info.start.coordinate
        #expect(await m.answer(.led) == .led(nil))
        m.location.received(CLLocation(latitude: here.lat, longitude: here.lon))
        m.look(at: try #require(m.library.pack("bologna")))
        m.settings.mode = .walk
        m.directions(to: .point(here.moved(600, bearing: 45), name: "Goal"))
        for _ in 0 ..< 200 where m.trip == nil { try await Task.sleep(for: .milliseconds(100)) }
        m.startGuiding()
        let leading = try #require(m.leading)
        guard case .led(let led?) = await m.answer(.led) else { Issue.record("no trip"); return }
        #expect(led.id == leading.id && led.spot.name == "Goal" && leading.name == "Goal" && led.trip.path == m.guide?.trip.path && led.passed == 0)
        // An old trip doesn't end the one that came after it
        _ = await m.answer(.end(UUID()))
        #expect(m.guide != nil)
        #expect(await m.answer(.end(led.id)) == .led(nil))
        #expect(m.guide == nil && m.leading == nil && m.ended == led.id)

        m.directions(to: .point(here.moved(600, bearing: 45), name: "Goal"))
        m.set(.from, to: .place(.point(here.moved(900, bearing: 180), name: "Elsewhere")))
        for _ in 0 ..< 200 where m.trip == nil { try await Task.sleep(for: .milliseconds(100)) }
        m.startGuiding()
        #expect(m.isPreview && m.leading == nil)
    }
}
