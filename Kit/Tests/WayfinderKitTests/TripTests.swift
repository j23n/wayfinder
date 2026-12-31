import Foundation
import Testing
@testable import WayfinderKit

/// Valhalla's real answers to a few questions about the maps that come with the app.
private func trip(_ name: String, _ mode: TravelMode) throws -> Trip {
    let url = try #require(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Answers"))
    let all = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    func text(_ key: String) throws -> String { String(decoding: try JSONSerialization.data(withJSONObject: try #require(all[key])), as: UTF8.self) }
    return try Directions.trip(from: text("route"), details: text("details"), mode: mode, to: "Giardini Margherita")
}

@Suite struct TripTests {
    @Test func readsAWalk() throws {
        let t = try trip("walk", .walk)
        #expect(abs(t.meters - 1965) < 20 && t.steps.count == 21)
        #expect(t.steps.first?.sign == .start && t.steps.last?.sign == .arrive && t.steps.last?.text == "Arrive at Giardini Margherita")
        #expect(t.steps.allSatisfy { !$0.text.hasSuffix(".") })
        #expect(t.ways.isEmpty && t.limits.isEmpty)
        // The steps follow each other without gaps
        for (a, b) in zip(t.steps, t.steps.dropFirst()) { #expect(abs(a.at + a.meters - b.at) < 0.5) }
    }

    @Test func saysWhatABikeRouteIsLike() throws {
        let t = try trip("bike", .bike)
        #expect(t.ways.first?.from == 0 && abs((t.ways.last?.to ?? 0) - t.meters) < 1)
        for (a, b) in zip(t.ways, t.ways.dropFirst()) { #expect(a.to == b.from && a.value != b.value) }
        #expect(Set(t.ways.map(\.value)).count > 1)
    }

    @Test func readsACarRoute() throws {
        let t = try trip("car", .car)
        #expect(t.steps.contains { $0.sign == .roundabout(exit: 2) })
        // Leaving the roundabout is the same step
        #expect(!t.steps.contains { $0.text.hasPrefix("Exit the roundabout") })
        #expect(t.limits.contains { $0.value == 30 || $0.value == 50 })
        #expect(t.steps.contains { !$0.lanes.isEmpty && $0.lanes.contains(where: \.isGood) })
        #expect(Set(t.steps.map(\.id)).count == t.steps.count)
        #expect((t.climb ?? 0) < 60)
    }

    @Test func noRouteIsAnError() {
        #expect(throws: DirectionsProblem.self) { try Directions.trip(from: "{}", details: nil, mode: .car, to: "") }
    }

    @Test func asksForWhatWasChosen() {
        var o = RouteOptions()
        o.avoidMotorways = true
        o.avoidStairs = true
        let c = Coordinate(lat: 1, lon: 2)
        #expect(Directions.request(from: c, to: c, mode: .car, options: o).contains(#""use_highways":0"#))
        #expect(Directions.request(from: c, to: c, mode: .walk, options: o).contains(#""step_penalty":3600"#))
        #expect(Directions.request(from: c, to: c, mode: .bike, options: o, heading: 90).contains(#""heading":90"#))
    }
}

@Suite struct GuideTests {
    /// Goes along a trip a few meters to one side of it, a position a second.
    private func go(_ t: Trip, speed: Double, side: Double = 4) -> (Guide, [String]) {
        var g = Guide(t), said: [String] = [], at = 0.0
        while at < t.meters + 5, !g.progress.hasArrived {
            let p = t.path.point(at: min(at, t.meters)).moved(side, bearing: t.path.bearing(at: min(at, t.meters)) + 90)
            if let s = g.update(p, speed: speed) { said.append(s) }
            #expect(!g.progress.isOff)
            at += speed
        }
        return (g, said)
    }

    @Test(arguments: [("walk", TravelMode.walk, 1.4), ("bike", .bike, 5), ("car", .car, 12), ("gordes-car", .car, 18)])
    func leadsAllTheWay(_ name: String, _ mode: TravelMode, _ speed: Double) throws {
        let t = try trip(name, mode)
        let (g, said) = go(t, speed: speed)
        #expect(g.progress.hasArrived && said.last == "You have arrived")
        // At most one warning and one instruction for each turn, and never the same twice in a row
        #expect(said.count <= t.steps.count * 2 && said.count >= t.steps.count - 2)
        for (a, b) in zip(said, said.dropFirst()) { #expect(a != b) }
        for s in said { print("PRINT", name, s) }
    }

    @Test func noticesALeftRoute() throws {
        let t = try trip("car", .car)
        var g = Guide(t)
        _ = g.update(t.path.point(at: 1000), speed: 10)
        let away = t.path.point(at: 1000).moved(200, bearing: t.path.bearing(at: 1000) + 90)
        for _ in 0 ..< 4 { _ = g.update(away) }
        #expect(g.progress.isOff && g.needsNewRoute)
        _ = g.update(t.path.point(at: 1100))
        #expect(!g.progress.isOff && !g.needsNewRoute)
    }

    @Test func skipsToTheEnd() throws {
        var g = Guide(try trip("walk", .walk))
        let first = g.next
        g.skip()
        #expect(g.current == first)
        for _ in 0 ..< 40 { g.skip() }
        #expect(g.progress.hasArrived)
    }
}

@Suite struct TimetableTests {
    let rome = TimeZone(identifier: "Europe/Rome")!

    private func ask(_ pack: Pack, _ a: (Double, Double), _ b: (Double, Double), _ at: String) throws -> [Journey] {
        try #require(pack.timetable).journeys(from: Coordinate(lat: a.0, lon: a.1), to: Coordinate(lat: b.0, lon: b.1), leaving: date(at))
    }

    private func check(_ all: [Journey], after: String, file: SourceLocation = #_sourceLocation) {
        for j in all {
            #expect(j.leave >= date(after).addingTimeInterval(-60) && j.arrive > j.leave && j.rides > 0, sourceLocation: file)
            var last = j.leave.addingTimeInterval(-2)
            for leg in j.legs {
                guard case .ride(_, _, let stops, let path) = leg else { continue }
                #expect(stops.count > 1 && path.count > 1, sourceLocation: file)
                for s in stops { #expect(s.time >= last, sourceLocation: file); last = s.time }
            }
            #expect(j.arrive >= last, sourceLocation: file)
        }
    }

    @Test func crossesBologna() throws {
        let p = try Packs.bologna.get()
        // Piazza Maggiore to the airport, and to the hospital Sant'Orsola
        for (name, to) in [("airport", (44.5308, 11.2927)), ("santorsola", (44.4917, 11.3622)), ("fiera", (44.5130, 11.3650))] {
            let all = try ask(p, (44.49381, 11.34293), to, "2027-01-13 09:00")
            #expect(!all.isEmpty, "\(name)")
            check(all, after: "2027-01-13 09:00")
            #expect((all.first?.duration ?? 9999) < 3600)
            for j in all { print("PRINT", name, describe(j)) }
        }
    }

    @Test func usesANormalWeekAfterTheLastDay() throws {
        let t = try #require(try Packs.bologna.get().timetable)
        #expect(t.isPast(date("2027-01-04 09:00")) && !t.isPast(date("2026-01-13 09:00")))
        let all = try ask(try Packs.bologna.get(), (44.49381, 11.34293), (44.4917, 11.3622), "2027-01-04 09:00")
        #expect(!all.isEmpty)
        check(all, after: "2027-01-04 09:00")
    }

    @Test func rollsOverMidnight() throws {
        check(try ask(try Packs.bologna.get(), (44.49381, 11.34293), (44.5130, 11.3650), "2027-01-13 23:50"), after: "2027-01-13 23:50")
    }

    @Test func goesFromAvignonToCavaillon() throws {
        let all = try ask(try Packs.gordes.get(), (43.9416, 4.8053), (43.8340, 5.0410), "2027-01-04 08:00")
        #expect(!all.isEmpty)
        check(all, after: "2027-01-04 08:00")
        for j in all { print("PRINT", "cavaillon", describe(j)) }
        let gordes = try ask(try Packs.gordes.get(), (43.91133, 5.20031), (43.8340, 5.0410), "2027-01-04 08:00")
        print("PRINT gordes", gordes.map(describe))
    }

    @Test func listsDepartures() throws {
        let t = try #require(try Packs.bologna.get().timetable)
        let d = t.departures(near: Coordinate(lat: 44.5056, lon: 11.3430), within: 150, after: date("2027-01-13 09:00"))
        #expect(d.count == 12)
        #expect(zip(d, d.dropFirst()).allSatisfy { $0.time <= $1.time })
        print("PRINT departures", d.map { "\($0.line.ref) \($0.headsign) \(Units.clock($0.time, in: rome))" })
    }

    @Test func aJourneyIsATrip() throws {
        let j = try #require(try ask(try Packs.bologna.get(), (44.49381, 11.34293), (44.5308, 11.2927), "2027-01-13 09:00").first)
        let t = Trip(j, to: "Airport", zone: rome)
        #expect(t.rides.count == j.rides && t.steps.last?.sign == .arrive)
        var g = Guide(t), at = 0.0, said: [String] = []
        while at < t.meters + 5, !g.progress.hasArrived { if let s = g.update(t.path.point(at: at), speed: 8) { said.append(s) }; at += 8 }
        #expect(g.progress.hasArrived)
        #expect(said.filter { $0.hasPrefix("Get off at the next stop") }.count == j.rides)
        print("PRINT trip", t.steps.map { $0.text + " | " + $0.detail }, said)
    }

    private func describe(_ j: Journey) -> String {
        "\(Units.clock(j.leave, in: rome))-\(Units.clock(j.arrive, in: rome)) " + j.legs.map { leg in
            switch leg {
            case .walk(_, _, let n, let m, _): "walk \(Int(m))m \(n)"
            case .ride(let l, let h, let s, _): "\(l.mode) \(l.ref)>\(h) \(s.first!.name) \(Units.clock(s.first!.time, in: rome))-\(s.last!.name) \(Units.clock(s.last!.time, in: rome))"
            }
        }.joined(separator: " / ")
    }
}

@Suite struct SavedTests {
    private let cafe = Place(id: "n1", name: "Café & Co", kind: "cafe", coordinate: Coordinate(lat: 44.5, lon: 11.3))

    @Test func aPlaceIsInOneList() {
        var s = Saved()
        s.save(cafe)
        #expect(s.list(of: "n1")?.name == "Want to go")
        let work = s.add(listNamed: " For work ")
        s.save(cafe, to: work)
        #expect(s.list(of: "n1")?.name == "For work" && s.all.count == 1 && s.places(in: Saved.first).isEmpty)
        #expect(s.add(listNamed: "for WORK")?.id == work?.id && s.lists.count == 2)
    }

    @Test func removesAListWithItsPlaces() {
        var s = Saved()
        s.save(cafe)
        s.remove(Saved.first)
        #expect(s.lists.count == 1 && s.all.count == 1)
        s.add(listNamed: "Other")
        s.remove(Saved.first)
        #expect(s.lists.map(\.name) == ["Other"] && s.all.isEmpty)
    }

    @Test func exportsWhatItImports() throws {
        var a = Saved(), b = Saved()
        a.save(cafe, to: a.add(listNamed: "Coffee"))
        a.save(.point(Coordinate(lat: 43.9, lon: 5.2), name: "Picnic spot"))
        let file = try a.geoJSON()
        #expect(try b.add(from: file) == 2)
        #expect(b.list(of: "n1")?.name == "Coffee" && b.places["n1"]?.place.kindID == "cafe")
        #expect(try b.add(from: file) == 0)
    }

    @Test func readsKML() throws {
        let kml = "<?xml version=\"1.0\"?><kml><Document><name>Trip</name><Folder><name>Bologna</name><Placemark><name>Neptune</name><Point><coordinates>11.3427,44.4943,0</coordinates></Point></Placemark></Folder></Document></kml>"
        var s = Saved()
        #expect(try s.add(from: Data(kml.utf8)) == 1)
        #expect(s.all.first?.place.name == "Neptune" && s.list(of: s.all[0].id)?.name == "Bologna")
        #expect(throws: (any Error).self) { try s.add(from: Data("hello".utf8)) }
    }
}
