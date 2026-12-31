import CoreLocation
import Foundation
import Testing
import UIKit
import WayfinderKit
@testable import Wayfinder

@MainActor @Suite struct AppTests {
    private func model() throws -> AppModel {
        let name = "test-" + UUID().uuidString
        return AppModel(support: .temporaryDirectory.appending(path: name), defaults: try #require(UserDefaults(suiteName: name)))
    }

    private func wait(_ seconds: Double = 20, until done: () -> Bool) async throws {
        let end = Date().addingTimeInterval(seconds)
        while !done() {
            try #require(Date() < end, "took too long")
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    @Test func comesWithTwoMaps() throws {
        let m = try model()
        #expect(Set(m.library.packs.map(\.id)) == ["gordes", "bologna"])
        #expect(m.library.problems.isEmpty && m.library.packs.allSatisfy { $0.isBuiltIn && $0.timetable != nil })
    }

    @Test func theMapFindsItsFiles() async throws {
        _ = try model()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [PackProtocol.self]
        let session = URLSession(configuration: configuration)
        for path in ["tiles/14/8708/5926.mvt", "glyphs/Noto%20Sans%20Regular/0-255.pbf", "world.json", "heights/5/16/11.webp"] {
            let url = try #require(URL(string: "http://wayfinder.map/" + path))
            let (data, response) = try await session.data(from: url)
            #expect((response as? HTTPURLResponse)?.statusCode == 200 && data.count > 1000, "\(path)")
        }
    }

    @Test(arguments: ["bologna", "gordes"])
    func findsWaysOffline(_ id: String) async throws {
        let m = try model()
        m.look(at: try #require(m.library.pack(id)))
        let to = m.center.moved(1500, bearing: 100)
        m.directions(to: .point(to, name: "There"))
        try await wait { TravelMode.allCases.allSatisfy { m.ways[$0] != nil && m.ways[$0] != .looking } }
        for mode in [TravelMode.walk, .bike, .car] {
            guard case .found(let trips)? = m.ways[mode], let trip = trips.first else { Issue.record("no way for \(mode)"); continue }
            #expect(trip.meters > 1400 && trip.meters < 9000 && trip.steps.count > 1)
        }
    }

    /// The timetable's journeys, with walks from the directions engine: the main square to the airport's terminal by
    /// bus and people mover, and the central station to Pianoro by train.
    @Test(arguments: [(44.49381, 11.34293, 44.52953, 11.29338, "tram"), (44.5059, 11.3431, 44.3806, 11.3407, "train")])
    func findsJourneysOffline(_ a: Double, _ b: Double, _ c: Double, _ d: Double, _ mode: String) async throws {
        let pack = try #require(try model().library.pack("bologna")), leaving = Date(timeIntervalSince1970: 1_799_827_200)  // January 13, 2027, 9:00
        var q = DirectionsEngine.Question(from: Coordinate(lat: a, lon: b), to: Coordinate(lat: c, lon: d), name: "There", mode: .transit)
        q.leaving = leaving
        let trips = try await DirectionsEngine().trips(q, in: pack)
        #expect(trips.count >= 3 && trips.contains { $0.rides.contains { $0.value.mode == mode } })
        for t in trips {
            let leave = try #require(t.leave), arrive = try #require(t.arrive)
            #expect(leave >= leaving.addingTimeInterval(-60) && arrive > leave)
        }
    }

    @Test func leadsToTheEnd() async throws {
        let m = try model()
        m.look(at: try #require(m.library.pack("bologna")))
        m.settings.mode = .bike
        m.directions(to: .point(m.center.moved(300, bearing: 100), name: "There"))
        try await wait { m.trip != nil }
        #expect(!m.startsHere)
        m.startGuiding()
        #expect(m.isPreview && m.guide != nil && m.follows)
        for _ in 0 ..< 40 { m.skipStep() }
        #expect(m.guide?.progress.hasArrived == true)
        m.goHome()
        #expect(m.guide == nil && m.screen == .home)
    }

    @Test func savesAndUndoes() throws {
        let m = try model()
        let p = Place(id: "n1", name: "Café", kind: "cafe", coordinate: m.center)
        m.toggleSaved(p)
        #expect(m.store.saved.list(of: "n1")?.name == "Want to go" && m.notice?.text == "Saved to Want to go")
        m.unsave(p)
        #expect(m.store.saved.all.isEmpty)
        m.noticeTapped()
        #expect(m.store.saved.all.count == 1)
    }

    @Test func searchesAsThePersonTypes() async throws {
        let m = try model()
        m.look(at: try #require(m.library.pack("bologna")))
        m.query = "quiet café"
        try await wait { !m.hits.isEmpty }
        #expect(m.hits.first?.place.kindID == "cafe" && !m.marks.isEmpty)
    }

    @Test func drawsAPictureForEveryKind() {
        for kind in Kind.all { #expect(UIImage(systemName: kind.symbol) != nil, "\(kind.id): \(kind.symbol)") }
        for name in ["saved", "target", "stop", "start", "oneway", "shield-motorway", "shield-road", "pin-12", "poi-cafe"] { #expect(MapImages.image(named: name) != nil) }
    }

    @Test func everySignHasAPicture() {
        let signs: [Sign] = [.straight, .slightLeft, .left, .sharpLeft, .slightRight, .right, .sharpRight, .uTurn, .merge, .ferry, .start, .arrive, .roundabout(exit: 2)]
        for s in signs + ["bus", "tram", "train", "ferry", "cable"].map(Sign.ride) { #expect(UIImage(systemName: s.symbol) != nil, "\(s.symbol)") }
        for a in Lane.Arrow.allCases { #expect(UIImage(systemName: a.symbol) != nil) }
    }
}
