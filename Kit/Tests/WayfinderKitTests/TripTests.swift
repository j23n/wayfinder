import Foundation
import Testing
@testable import WayfinderKit

/// Valhalla's real answers to a few questions about the maps in TestMaps.
func trip(_ name: String, _ mode: TravelMode) throws -> Trip {
    let url = try #require(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Answers"))
    let all = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    func text(_ key: String) throws -> String { String(decoding: try JSONSerialization.data(withJSONObject: try #require(all[key])), as: UTF8.self) }
    return try Directions.trip(from: text("route"), details: text("details"), mode: mode, to: "Giardini Margherita")
}

@Suite struct TripTests {
    @Test func readsAWalk() throws {
        let t = try trip("walk", .walk)
        #expect(abs(t.meters - 1965) < 20 && t.steps.count == 20)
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
        #expect((t.ascent ?? 0) < 60)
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
        #expect(Directions.request(from: c, to: c, mode: .car).contains(#""use_highways":0.5"#))
        #expect(Directions.request(from: c, to: c, mode: .walk, options: o).contains(#""step_penalty":3600"#))
        // The timetable has the boats. Valhalla doesn't know when they leave, and would take one as a walk
        #expect(Directions.request(from: c, to: c, mode: .transit).contains(#""exclude_ferries":true"#) && Directions.walksRequest(c, [c], back: false).contains(#""exclude_ferries":true"#))
        #expect(!Directions.request(from: c, to: c, mode: .walk).contains("exclude_ferries"))
        // Nor does a walk begin on the water. But a way from one map into the next can cross the border on a ferry
        #expect(Directions.request(from: c, to: c, mode: .walk).contains(#""search_filter":{"exclude_ferry":true}"#))
        #expect(!Directions.request(from: c, to: c, mode: .walk, trip: []).contains("search_filter") && !Directions.request(from: c, to: c, mode: .car).contains("search_filter"))
        #expect(Directions.request(from: c, to: c, mode: .bike, options: o, heading: 90).contains(#""heading":90"#))
        // A crossing stays on its road, also where that soon ends. An end of the trip doesn't have to
        let end = Coordinate(lat: 2, lon: 2)
        #expect(!Directions.timesRequest(from: [c], to: [end], mode: .car).contains("reach") && !Directions.timesRequest(from: [c], to: [end], mode: .car, trip: [c, end]).contains("reach"))
        #expect(Directions.timesRequest(from: [c], to: [end], mode: .car, trip: [end]).contains(#""sources":[{"lat":\(c.lat),"lon":\(c.lon),"minimum_reachability":0}]"#) || Directions.timesRequest(from: [c], to: [end], mode: .car, trip: [end]).contains(#""minimum_reachability":0}],"targets""#))
        // Only an end may move to another street
        let wide = Directions.request(from: c, to: end, mode: .car, trip: [end], within: 200)
        #expect(wide.contains(#""radius":200"#) && wide.contains(#""minimum_reachability":0"#) && !Directions.request(from: c, to: end, mode: .car).contains("radius"))
        // For a walk only one of them does
        let counts = [(true, true), (true, false), (false, true)].map { Directions.request(from: c, to: end, mode: .walk, within: 200, atStart: $0.0, atEnd: $0.1).components(separatedBy: "radius").count - 1 }
        #expect(counts == [2, 1, 1])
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

    /// Between tall houses the position can be far off, and the device says so.
    @Test func staysOnTheRouteWhenThePositionIsVague() throws {
        let t = try trip("car", .car), side = t.path.point(at: 1000).moved(55, bearing: t.path.bearing(at: 1000) + 90)
        var vague = Guide(t), sure = Guide(t)
        for _ in 0 ..< 4 { _ = vague.update(side, accuracy: 30); _ = sure.update(side, accuracy: 5) }
        #expect(!vague.progress.isOff && sure.needsNewRoute)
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

@Suite struct StopTests {
    /// The same walk there and back, with stops on the way.
    private func round() throws -> Trip {
        let out = try trip("walk", .walk)
        var back = Trip(mode: .walk, path: Path(out.path.points.reversed()), seconds: out.seconds, steps: [
            Step(sign: .start, text: "Walk back", at: 0, meters: out.meters, seconds: out.seconds), Step(sign: .arrive, text: "Arrive at Home", at: out.meters, meters: 0, seconds: 0)])
        back.ascent = 10
        return try #require(Trip([out, back, out], stops: ["Giardini Margherita", "Home"]))
    }

    @Test func joinsLegs() throws {
        let one = try trip("walk", .walk), t = try round()
        #expect(abs(t.meters - one.meters * 3) < 1 && abs(t.seconds - one.seconds * 3) < 1)
        #expect(t.stops.map(\.number) == [1, 2] && t.stops.map(\.step.text) == ["Giardini Margherita", "Home"])
        #expect(abs((t.stops.last?.after ?? 0) - one.seconds * 2) < 1)
        #expect(t.steps.filter { $0.sign == .arrive }.count == 1 && Set(t.steps.map(\.id)).count == t.steps.count)
        for (a, b) in zip(t.steps, t.steps.dropFirst()) { #expect(abs(a.at + a.meters - b.at) < 0.5) }
        #expect(Trip([one, one], stops: []) == nil && Trip([one], stops: []) == one)
        #expect(Trip([one, one], stops: ["A"], from: 3)?.stops.first?.number == 3)
    }

    @Test func joinsWhatTheWayIsLike() throws {
        let one = try trip("bike", .bike), t = try #require(Trip([one, one], stops: ["A"]))
        #expect(t.ways.count == one.ways.count * 2 && abs((t.ways.last?.to ?? 0) - t.meters) < 1)
        #expect(abs((t.ascent ?? 0) - (one.ascent ?? 0) * 2) < 0.1)
    }

    /// The way back is on the same streets, so the stop is all that keeps the guide on the way there.
    @Test func waitsAtEachStop() throws {
        let t = try round()
        var g = Guide(t), said: [String] = [], at = 0.0, stops: [Int] = []
        while at < t.meters + 5, !g.progress.hasArrived {
            let p = t.path.point(at: min(at, t.meters)).moved(3, bearing: 90)
            if let s = g.update(p, speed: 1.4) { said.append(s) }
            #expect(!g.progress.isOff && abs(g.progress.at - at) < 30, "\(at)")
            if let stop = g.progress.stop {
                stops.append(stop)
                #expect(g.next?.sign == .stop(stop) && g.passed == stop - 1)
                // Standing there says nothing more and leads nowhere
                for _ in 0 ..< 5 { #expect(g.update(p) == nil && g.progress.stop == stop) }
                #expect(!g.goOn().isEmpty && g.progress.stop == nil && g.passed == stop)
                at = t.stops[stop - 1].step.at
            }
            at += 1.4
        }
        #expect(stops == [1, 2] && g.progress.hasArrived)
        #expect(said.contains("You are at Giardini Margherita") && said.contains("You are at Home") && said.last == "You have arrived")
        #expect(said.contains { $0.hasSuffix("you will arrive at Giardini Margherita") })
    }

    @Test func goesOnWhenThePersonDoes() throws {
        let one = try trip("car", .car), t = try #require(Trip([one, Trip(mode: .car, path: Path(one.path.points.reversed()), seconds: 100, steps: [
            Step(sign: .start, text: "Drive back", at: 0, meters: one.meters, seconds: 100), Step(sign: .arrive, text: "Arrive at Home", at: one.meters, meters: 0, seconds: 0)])], stops: ["A"]))
        var g = Guide(t), at = 0.0
        while at < t.meters, !g.progress.hasArrived { _ = g.update(t.path.point(at: at), speed: 12); at += 12 }
        #expect(g.passed == 1 && g.progress.hasArrived || t.meters - g.progress.at < 40)
    }

    @Test func skipsToAStop() throws {
        var g = Guide(try round()), stops = 0
        for _ in 0 ..< 80 where !g.progress.hasArrived {
            g.skip()
            if g.progress.stop != nil { stops += 1 }
        }
        #expect(stops == 2 && g.progress.hasArrived)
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
        }
    }

    @Test func usesTheLastWeekAfterTheLastDay() throws {
        let p = try Packs.bologna.get(), t = try #require(p.timetable)
        #expect(t.isPast(date("2028-08-02 09:00")) && !t.isPast(date("2027-01-13 09:00")))
        let all = try ask(p, (44.49381, 11.34293), (44.4917, 11.3622), "2028-08-02 09:00")
        #expect(!all.isEmpty)
        check(all, after: "2028-08-02 09:00")
        #expect(!t.departures(near: Coordinate(lat: 44.5056, lon: 11.3430), within: 150, after: date("2028-08-02 09:00")).isEmpty)
    }

    /// The app goes on without a timetable that another version of nigiri wrote, or that is empty.
    @Test func leavesOutATimetableThatItCantRead() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString), file = folder.appendingPathComponent("tt.bin")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        for data in [Data(), Data(repeating: 7, count: 4096)] {
            try data.write(to: file)
            #expect(throws: Pack.Problem.self) { try Timetable(folder: folder, feeds: [], timezone: .gmt) }
        }
    }

    @Test func looksBackOnlyToTheFirstDay() throws {
        let pack = try Packs.bologna.get(), stop = Coordinate(lat: 44.5056, lon: 11.3430), day = 86400.0
        func leaves(_ t: Timetable, _ time: Date) -> Bool { !t.departures(near: stop, within: 150, after: time).isEmpty }
        // The first morning with buses
        let all = try #require(pack.timetable), data = date("\(pack.info.date) 08:00")
        let first = try #require((0..<60).map { data.addingTimeInterval(Double($0) * day) }.first { leaves(all, $0) })
        let name = String(ISO8601DateFormatter().string(from: first).prefix(10))
        // One operator's file ends that day already, and a week before the days after it there is nothing yet
        let t = try Timetable(folder: pack.folder.appendingPathComponent("timetable"), feeds: [.init(name: "Bus", last: name)], from: name,
                              timezone: try #require(TimeZone(identifier: pack.info.timezone)))
        #expect(!t.isPast(first))
        for days in [1.0, 6, 7, 20] {
            let time = first.addingTimeInterval(days * day)
            #expect(t.isPast(time) && leaves(t, time), "\(days) days later")
        }
        // One whose last weeks are repeated has no need to look back
        let on = try Timetable(folder: pack.folder.appendingPathComponent("timetable"), feeds: [.init(name: "Bus", last: name, repeated: "2027-05-31")],
                               timezone: try #require(TimeZone(identifier: pack.info.timezone)))
        #expect(on.isPast(first.addingTimeInterval(day)) && leaves(on, first.addingTimeInterval(day)) && on.last == name)
    }

    @Test func rollsOverMidnight() throws {
        check(try ask(try Packs.bologna.get(), (44.49381, 11.34293), (44.5130, 11.3650), "2027-01-13 23:50"), after: "2027-01-13 23:50")
    }

    private func lines(_ all: [Journey]) -> [Journey.Line] {
        all.flatMap(\.legs).compactMap { if case .ride(let line, _, _, _) = $0 { line } else { nil } }
    }

    @Test func goesFromAvignonToCavaillon() throws {
        let all = try ask(try Packs.gordes.get(), (43.9416, 4.8053), (43.8340, 5.0410), "2027-01-11 08:00")
        check(all, after: "2027-01-11 08:00")
        #expect(lines(all).contains { $0.mode == "train" })
    }

    @Test func leavesGordesByBus() throws {
        let all = try ask(try Packs.gordes.get(), (43.91133, 5.20031), (43.8340, 5.0410), "2027-01-11 06:00")
        check(all, after: "2027-01-11 06:00")
        #expect(lines(all).contains { $0.ref == "917" && $0.mode == "bus" })
    }

    @Test func takesTheTrainFromBologna() throws {
        // The central station to Pianoro, up the valley
        let all = try ask(try Packs.bologna.get(), (44.5059, 11.3431), (44.3806, 11.3407), "2027-01-13 08:00")
        check(all, after: "2027-01-13 08:00")
        #expect(lines(all).contains { $0.mode == "train" })
        // Trenitalia's file has no signs, so the train goes to its last stop
        #expect(all.flatMap(\.legs).allSatisfy { if case .ride(_, let headsign, _, _) = $0 { !headsign.isEmpty } else { true } })
    }

    @Test func staysInATrainThatGoesOnAsAnother() {
        func stop(_ name: String, _ lat: Double, _ minute: Double) -> Journey.Stop { .init(name: name, coordinate: Coordinate(lat: lat, lon: 11), time: Date(timeIntervalSince1970: minute * 60)) }
        func ride(_ ref: String, _ sign: String, _ stops: Journey.Stop...) -> Journey.Leg { .ride(line: .init(ref: ref, name: "", mode: "train", color: ""), headsign: sign, stops: stops, path: stops.map(\.coordinate)) }
        let walk = Journey.Leg.walk(from: Coordinate(lat: 47, lon: 11), to: Coordinate(lat: 47, lon: 11), toName: "", meters: 0, seconds: 0)
        func legs(_ second: Journey.Leg) -> [Journey.Leg] { Timetables.seated([walk, ride("RJ 87", "Bologna", stop("Munich", 48, 0), stop("Kufstein", 47, 60)), walk, second, walk]) }
        let one = legs(ride("RJ 87", "Bologna", stop("Kufstein", 47, 62), stop("Brenner", 46, 120)))
        #expect(one.count == 3 && { if case .ride(_, _, let stops, let path) = one[1] { stops.map(\.name) == ["Munich", "Kufstein", "Brenner"] && path.count == 4 } else { false } }())
        // Another train, one to somewhere else, and one that is much later
        for other in [ride("RJ 89", "Bologna", stop("Kufstein", 47, 62), stop("Brenner", 46, 120)), ride("RJ 87", "Venice", stop("Kufstein", 47, 62), stop("Brenner", 46, 120)),
                      ride("RJ 87", "Bologna", stop("Kufstein", 47, 100), stop("Brenner", 46, 120))] {
            #expect(legs(other).count == 5)
        }
        // Each country's timetable has its own name for a train, and its own point for a long station
        func over(_ first: String, _ second: String, _ lat: Double = 47.001) -> [Journey.Leg] {
            Timetables.seated([walk, ride(first, "Zurich", stop("Vienna", 48, 0), stop("Buchs", 47, 60)), walk, ride(second, "Zurich", stop("Buchs SG", lat, 65), stop("Zurich", 46, 120)), walk])
        }
        for (first, second) in [("RJX 162", "RJX"), ("RJX", "RJX 162")] {
            #expect({ if case .ride(let line, _, let stops, _) = over(first, second)[1] { line.ref == "RJX 162" && stops.count == 3 } else { false } }())
        }
        #expect(over("RJX 162", "RJX 164").count == 5 && over("RJX 162", "RJ").count == 5 && over("RJX 162", "RJX", 47.01).count == 5)
    }

    /// Every platform is a stop, and a city's main station can have the last ones within reach.
    @Test func walksToEveryStopThatIsClose() throws {
        let t = try #require(try Packs.bologna.get().timetable), station = Coordinate(lat: 44.505, lon: 11.343)
        let all = t.stopsToWalkTo(station)
        #expect(all.count > 60 && all.count == t.stops(around: station, within: 1000, limit: 1000).count)
    }

    @Test func listsDepartures() throws {
        let t = try #require(try Packs.bologna.get().timetable)
        let d = t.departures(near: Coordinate(lat: 44.5056, lon: 11.3430), within: 150, after: date("2027-01-13 09:00"))
        #expect(d.count == 12)
        #expect(zip(d, d.dropFirst()).allSatisfy { $0.time <= $1.time })
        // They began somewhere in the region, and the trains not all at the same place
        #expect(d.allSatisfy { $0.from.distance(to: Coordinate(lat: 44.5, lon: 11.34)) < 1_500_000 } && Set(d.map(\.from)).count > 1)
    }

    @Test func walksTakeTheTimeTheyReallyTake() throws {
        let j = try #require(try ask(try Packs.bologna.get(), (44.49381, 11.34293), (44.5308, 11.2927), "2027-01-13 09:00").first)
        let lastWalk = j.legs.count - 1
        let same = try #require(j.timed(walks: [lastWalk: 600]))
        guard case .ride(_, _, let stops, _) = same.legs[lastWalk - 1], let off = stops.last else { Issue.record("no ride before the last walk"); return }
        #expect(same.arrive == off.time.addingTimeInterval(600))
        #expect(abs(Trip(same, to: "Airport").steps.reduce(0) { $0 + $1.seconds } - same.duration) < 1)
    }

    /// The search asks how long the walks take, and leaves out stops that can't be reached.
    @Test func asksForWalks() throws {
        let t = try #require(try Packs.bologna.get().timetable), now = date("2027-01-13 09:00")
        let a = Coordinate(lat: 44.49381, lon: 11.34293), b = Coordinate(lat: 44.5308, lon: 11.2927)
        let slow = t.journeys(from: a, to: b, leaving: now) { place, others, back in back ? Timetable.estimate(place, others, back) : others.map { $0 == b ? nil : 1200 } }
        #expect(!slow.isEmpty)
        for j in slow {
            guard case .ride(_, _, let stops, _)? = j.legs.first(where: { if case .ride = $0 { true } else { false } }) else { continue }
            #expect(stops[0].time >= now.addingTimeInterval(1200))
        }
        #expect(t.journeys(from: a, to: b, leaving: now) { _, others, _ in others.map { _ in nil } }.isEmpty)
    }

    /// From the evening of a Saturday in Gordes, where no bus goes on Sundays.
    @Test func findsTheNextJourneyDaysLater() throws {
        let t = try #require(try Packs.gordes.get().timetable), saturday = date("2027-01-09 20:00")
        let gordes = Coordinate(lat: 43.91133, lon: 5.20031), cavaillon = Coordinate(lat: 43.8340, lon: 5.0410)
        #expect(t.journeys(from: gordes, to: cavaillon, leaving: saturday).isEmpty)
        let next = t.nextJourneys(from: gordes, to: cavaillon, leaving: saturday)
        check(next, after: "2027-01-11 00:00")
        let first = try #require(next.first)
        #expect(first.leave < date("2027-01-12 00:00"))
        // The same as someone finds who asks on Monday
        #expect(first == t.journeys(from: gordes, to: cavaillon, leaving: date("2027-01-11 00:00")).first)
        // In the day, both find the same
        let morning = date("2027-01-11 06:00")
        #expect(t.nextJourneys(from: gordes, to: cavaillon, leaving: morning) == t.journeys(from: gordes, to: cavaillon, leaving: morning))
    }

    @Test func findsARideThatWalkingBeats() throws {
        let t = try #require(try Packs.bologna.get().timetable), now = date("2027-01-13 09:00")
        // Down Via dell'Indipendenza
        let a = Coordinate(lat: 44.4951, lon: 11.3430), b = Coordinate(lat: 44.4990, lon: 11.3437)
        #expect(t.journeys(from: a, to: b, leaving: now).isEmpty)
        let next = t.nextJourneys(from: a, to: b, leaving: now)
        #expect(!next.isEmpty)
        check(next, after: "2027-01-13 09:00")
    }

    @Test func leavesOutWhatNobodyWouldTake() {
        func journey(_ leave: Double, _ arrive: Double) -> Journey { Journey(leave: Date(timeIntervalSince1970: leave), arrive: Date(timeIntervalSince1970: arrive), legs: []) }
        #expect(journey(10, 20).beats(journey(0, 20)) && journey(0, 10).beats(journey(0, 20)))
        #expect(!journey(0, 20).beats(journey(0, 20)) && !journey(0, 10).beats(journey(5, 20)))
    }

    @Test func readsDestinationsWell() {
        for (written, read) in [("VIA MARCONI", "Via Marconi"), ("NAZIONALE/TORINO", "Nazionale/Torino"), ("TERMINI (MA-MB-FS)", "Termini (MA-MB-FS)"), ("Bad Elster|Wagenhalle", "Bad Elster, Wagenhalle"), ("Köln Hbf", "Köln Hbf"), ("", "")] { #expect(Timetable.tidy(written) == read) }
    }

    @Test func listsTheNextDeparturesDaysLater() throws {
        let t = try #require(try Packs.gordes.get().timetable), gordes = Coordinate(lat: 43.91133, lon: 5.20031), saturday = date("2027-01-09 20:00")
        #expect(t.departures(near: gordes, within: 500, after: saturday).isEmpty)
        let next = t.nextDepartures(near: gordes, within: 500, after: saturday)
        #expect(try #require(next.first).time > date("2027-01-11 00:00"))
        // At night, the first ones of the morning
        let bologna = try #require(try Packs.bologna.get().timetable), stop = Coordinate(lat: 44.5056, lon: 11.3430), night = date("2027-01-13 02:00")
        let early = bologna.nextDepartures(near: stop, within: 150, after: night)
        #expect(early.count == 12 && early.allSatisfy { $0.time >= night } && zip(early, early.dropFirst()).allSatisfy { $0.time <= $1.time })
    }

    @Test func saysTheDayOfATime() {
        let now = date("2027-01-13 23:50")  // A Wednesday
        let times = ["2027-01-13 23:55", "2027-01-14 00:05", "2027-01-15 09:00", "2027-01-19 09:00", "2027-01-20 09:00"].map { Units.time(date($0), in: rome, now: now) }
        #expect(times == ["23:55", "tomorrow 0:05", "Friday 9:00", "Tuesday 9:00", "Jan 20, 9:00"])
        #expect(Units.times(date("2027-01-15 09:05"), date("2027-01-15 09:40"), in: rome, now: now) == "Friday 9:05 – 9:40")
        #expect(Units.times(now, date("2027-01-14 00:20"), in: rome, now: now) == "23:50 – tomorrow 0:20")
        #expect(Units.times(date("2027-01-16 17:54"), date("2027-01-17 13:35"), in: rome, now: now) == "Saturday 17:54 – Sunday 13:35")
    }

    @Test func readsHowLongWalksTake() throws {
        let request = Directions.walksRequest(Coordinate(lat: 1, lon: 2), [Coordinate(lat: 3, lon: 4)], back: true)
        // Only the place itself can be behind a wall, and never a stop
        let around = Directions.walksRequest(Coordinate(lat: 1, lon: 2), [Coordinate(lat: 3, lon: 4)], back: true, within: 100)
        #expect(around.components(separatedBy: #""radius":100"#).count == 2 && around.contains(#""targets":[{"lat":1,"lon":2,"radius":100"#) && !request.contains("radius"))
        #expect(request.contains(#""sources":[{"lat":3,"lon":4,"#) && request.contains(#""targets":[{"lat":1,"lon":2,"#))
        #expect(try Directions.walks(from: #"{"sources_to_targets":[[{"time":61.5,"distance":0.1},{"time":null,"distance":null}]]}"#) == [61.5, nil])
        // Valhalla's own mistake in Ancona: minus 88 seconds
        let broken = #"{"sources_to_targets":[[{"time":18446744073709551528,"distance":0.5}]]}"#
        #expect(try Directions.walks(from: broken) == [400] && Directions.times(from: broken) == [[nil]])
    }

    @Test func leavesMoreTimeToChange() throws {
        let t = try #require(try Packs.bologna.get().timetable), now = try #require(ISO8601DateFormatter().date(from: "2027-01-13T08:00:00Z"))
        /// The shortest time from one ride to the next, without the walk.
        func wait(_ changing: Int) -> Double? {
            let found = t.nextJourneys(from: Coordinate(lat: 44.49381, lon: 11.34293), to: Coordinate(lat: 44.5308, lon: 11.2927), leaving: now, changing: changing)
            return found.flatMap { j in
                var last: Date?, walked = 0.0, out: [Double] = []
                for leg in j.legs {
                    switch leg {
                    case .walk(_, _, _, _, let seconds): walked += seconds
                    case .ride(_, _, let stops, _):
                        if let last { out.append(stops[0].time.timeIntervalSince(last) - walked) }
                        (last, walked) = (stops.last?.time, 0)
                    }
                }
                return out
            }.min()
        }
        #expect(try #require(wait(0)) < 600 && #require(wait(10)) >= 600)
    }

    @Test func aJourneyIsATrip() throws {
        let j = try #require(try ask(try Packs.bologna.get(), (44.49381, 11.34293), (44.5308, 11.2927), "2027-01-13 09:00").first)
        let t = Trip(j, to: "Airport")
        #expect(t.rides.count == j.rides && t.steps.last?.sign == .arrive)
        var g = Guide(t), at = 0.0, said: [String] = []
        while at < t.meters + 5, !g.progress.hasArrived { if let s = g.update(t.path.point(at: at), speed: 8) { said.append(s) }; at += 8 }
        #expect(g.progress.hasArrived)
        #expect(said.filter { $0.hasPrefix("Get off at the next stop") }.count == j.rides)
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

    @Test func aPlaceKeepsBothNames() throws {
        var s = Saved()
        s.save(cafe)
        s.rename("n1", to: " Writing spot ")
        #expect(s.title(of: cafe) == "Writing spot" && s.places["n1"]?.place.name == "Café & Co")
        #expect(s.renamed(matching: "writ").map(\.id) == ["n1"] && s.renamed(matching: "spot WRITING").count == 1)
        #expect(s.renamed(matching: "café").isEmpty && s.renamed(matching: " ").isEmpty)
        // Another list, and an export, keep it
        s.save(cafe, to: s.add(listNamed: "Coffee"))
        var other = Saved()
        #expect(try other.add(from: s.geoJSON()) == 1)
        #expect(other.title(of: cafe) == "Writing spot" && other.places["n1"]?.place.name == "Café & Co")
        s.rename("n1", to: "Café & Co")
        #expect(s.places["n1"]?.ownName == "" && s.title(of: cafe) == "Café & Co")
    }

    @Test func newListsGetAColorOfTheirOwn() {
        var s = Saved()
        #expect(Saved.first.pin == .magenta)
        for i in 0 ..< 7 { s.add(listNamed: "List \(i)") }
        #expect(Set(s.lists.map(\.pin)).count == 8)
        s.color(s.lists[1], .gray)
        #expect(s.lists[1].pin == .gray && s.nextColor == .orange)
        #expect(SavedList(name: "Newer", color: "plaid").pin == .magenta)
    }

    @Test func aDeletedListCanLeaveItsPlaces() throws {
        var s = Saved()
        s.save(cafe, to: s.add(listNamed: "Coffee"))
        let coffee = try #require(s.list(of: "n1")), other = try #require(s.list(besides: coffee))
        s.remove(coffee, movingPlacesTo: other)
        #expect(s.lists.count == 1 && s.list(of: "n1")?.name == "Want to go" && s.all.count == 1)
    }

    @Test func readsWhatOlderVersionsWrote() throws {
        let old = #"{"lists":[{"id":"want-to-go","name":"Want to go","added":0}],"places":{}}"#
        #expect(try JSONDecoder().decode(Saved.self, from: Data(old.utf8)).lists.first?.color == nil)
    }

    @Test func hidesListsOneByOneOrAll() {
        let a = SavedList(id: "a", name: "A"), b = SavedList(id: "b", name: "B"), all = [a, b]
        var shown = ShownLists()
        shown.show(a, false, of: all)
        #expect(!shown.shows(a) && shown.shows(b))
        shown.showAny(false, of: all)
        #expect(!shown.shows(b))
        shown.showAny(true, of: all)
        #expect(!shown.shows(a) && shown.shows(b))
        // Only the one that was asked for
        shown.showAny(false, of: all)
        shown.show(a, true, of: all)
        #expect(shown.shows(a) && !shown.shows(b))
        // Never on with nothing to see
        shown.show(a, false, of: all)
        shown.showAny(true, of: all)
        #expect(shown.shows(a) && shown.shows(b))
    }
}
