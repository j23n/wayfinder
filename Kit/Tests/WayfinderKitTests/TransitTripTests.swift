import Foundation
import Testing
@testable import WayfinderKit

/// A walk with two turns, four stops on line B, a change in the station, two stops on line A, and a walk to the end.
@Suite struct TransitTripTests {
    private let home = Coordinate(lat: 41.86, lon: 12.48)
    private func at(_ minutes: Double) -> Date { date("2027-01-13 09:00").addingTimeInterval(minutes * 60) }
    private func east(_ meters: Double) -> Coordinate { home.moved(meters, bearing: 90) }

    private func ride(_ ref: String, to sign: String, _ stops: [(String, Double, Double)], later: [Double] = []) -> Ride {
        Ride(line: .init(ref: ref, name: "Metro " + ref, mode: "subway", color: "0070C0"), headsign: sign,
             stops: stops.map { .init(name: $0.0, coordinate: east($0.1), time: at($0.2)) }, later: later.map(at))
    }

    private var b: Ride { ride("B", to: "Rebibbia", [("Garbatella", 600, 30), ("Piramide", 1800, 32), ("Colosseo", 3600, 36), ("Termini", 4800, 40)], later: [34, 38]) }
    private var a: Ride { ride("A", to: "Battistini", [("Termini", 4900, 45), ("Barberini", 6000, 47), ("Ottaviano", 8000, 52)], later: [48]) }

    private func trip(leave: Double = 22, streets: Bool = true) -> Trip {
        func leg(_ r: Ride) -> Journey.Leg { .ride(line: r.line, headsign: r.headsign, stops: r.stops, path: r.stops.map(\.coordinate)) }
        let journey = Journey(leave: at(leave), arrive: at(60), legs: [
            .walk(from: home, to: east(600), toName: "Garbatella", meters: 600, seconds: (30 - leave) * 60), leg(b),
            .walk(from: east(4800), to: east(4900), toName: "Termini", meters: 100, seconds: 180), leg(a),
            .walk(from: east(8000), to: east(8600), toName: "", meters: 600, seconds: 480),
        ])
        let walk = Trip(mode: .walk, path: Path([east(30), east(200), east(600)]), seconds: 480, steps: [
            Step(sign: .start, text: "Walk east on Via Roma", at: 0, meters: 170, seconds: 130),
            Step(sign: .right, text: "Turn right onto Via Nova", at: 170, meters: 400, seconds: 350, early: "Turn right onto Via Nova"),
            Step(sign: .arrive, text: "Arrive at ", at: 570, meters: 0, seconds: 0),
        ])
        return Trip(journey, to: "Museum", walks: streets ? [0: walk] : [:], later: [1: b.later, 3: a.later])
    }

    @Test func hasItsParts() {
        let parts = trip().parts
        #expect(parts.map(\.start) == [22, 30, 40, 45, 52].map(at) && parts.map(\.end) == [30, 40, 43, 52, 60].map(at))
        guard case .walk("Garbatella", let turns) = parts[0].kind, case .change(let next) = parts[2].kind, case .walk("Museum", _) = parts[4].kind else { Issue.record("\(parts.map(\.kind))"); return }
        // The turns count from where the trip starts, not from the street
        #expect(turns.map(\.text) == ["Walk east on Via Roma", "Turn right onto Via Nova"] && abs(turns[1].at - 200) < 1)
        #expect(next.line.sign == "A" && parts[1].ride?.count == 3 && parts[1].ride?.later == [34, 38].map(at))
        #expect(zip(parts[1].ride?.meters ?? [], [0.0, 1200, 3000, 4200]).allSatisfy { abs($0 - $1) < 1 })
        #expect(abs(trip().onFoot - 1300) < 2)
        #expect(Trip(mode: .walk, path: trip().path, seconds: 1, steps: []).parts.isEmpty)
    }

    @Test func changesWithoutAWalk() {
        let journey = Journey(leave: at(30), arrive: at(52), legs: [b, a].map { .ride(line: $0.line, headsign: $0.headsign, stops: $0.stops, path: []) })
        let parts = Trip(journey, to: "Ottaviano").parts
        #expect(parts.count == 3 && parts[1].kind == .change(to: parts[2].ride ?? a) && parts[1].seconds == 0)
    }

    /// Two bus stops with one name can be streets apart. In a station, it's one way below.
    @Test func walksBetweenStopsThatAreFarApart() {
        func kind(_ meters: Double, _ mode: String) -> TripPart.Kind? {
            func line(_ r: Ride) -> Journey.Line { .init(ref: r.line.ref, name: "", mode: mode, color: "") }
            let second = a.stops.map { Journey.Stop(name: $0.name, coordinate: $0.coordinate.moved(meters, bearing: 90), time: $0.time) }
            let journey = Journey(leave: at(30), arrive: at(52), legs: [
                .ride(line: line(b), headsign: "", stops: b.stops, path: []),
                .walk(from: east(4800), to: east(4900 + meters), toName: "Termini", meters: meters + 100, seconds: 240),
                .ride(line: line(a), headsign: "", stops: second, path: []),
            ])
            return Trip(journey, to: "Ottaviano").parts.dropFirst().first?.kind
        }
        guard case .change = kind(50, "bus"), case .walk("Termini", _) = kind(300, "bus"), case .change = kind(300, "subway") else { Issue.record("wrong walk"); return }
    }

    /// The line goes west around a corner before it goes east.
    @Test func pointsToTheNextStopWhileWaiting() {
        let leg = Journey.Leg.ride(line: b.line, headsign: "", stops: b.stops, path: [east(600), east(540), east(540).moved(20, bearing: 0), east(1800), east(4800)])
        var g = Guide(Trip(Journey(leave: at(30), arrive: at(40), legs: [leg]), to: "Termini"))
        _ = g.update(east(600), time: at(29))
        #expect(abs(g.progress.heading - 90) < 2)
    }

    @Test func saysItInChips() {
        #expect(trip().chips == [.walk(480), .ride(b.line), .ride(a.line), .walk(480)])
    }

    @Test func leavesRoomInTheStrip() {
        #expect(Trip.widths([10, 30], least: [5, 5], in: 80) == [20, 60])
        // A short ride is as wide as its name needs, and the others share the rest
        #expect(Trip.widths([2, 10, 30], least: [20, 5, 5], in: 100) == [20, 20, 60])
        #expect(Trip.widths([1, 4, 95], least: [10, 9, 10], in: 100) == [10, 9, 81])
        #expect(Trip.widths([1, 1], least: [60, 60], in: 60) == [30, 30])
        #expect(Trip.widths([], least: [], in: 60).isEmpty)
    }

    @Test func takesAsLongAsItsTimesSay() {
        var t = trip()
        (t.leave, t.arrive) = (at(8.9), at(30.1))
        #expect(t.shownSeconds == 22 * 60)
        #expect(Trip(mode: .walk, path: t.path, seconds: 90, steps: []).shownSeconds == 90)
    }

    @Test func groupsTripsByTheirLines() {
        var bus = trip(leave: 10)
        bus.rides = bus.rides.map { Stretch(from: $0.from, to: $0.to, value: .init(ref: "64", name: "", mode: "bus", color: "")) }
        #expect(Trip.ways(of: [trip(leave: 24), bus, trip(leave: 22)]) == [[2, 0], [1]])
    }

    @Test func knowsWhereTheTimetableIs() {
        let t = trip()
        // Waiting, on the way between two stops, changing, and after the end
        for (minutes, meters) in [(0.0, 0.0), (26, 300), (30, 600), (31, 1200), (34, 2700), (42.99, 4900), (44, 4900), (46, 5450), (56, 8300), (90, 8600)] {
            #expect(abs(t.meters(at: at(minutes)) - meters) < 2, "\(minutes)")
        }
        for (meters, minutes) in [(0.0, 22.0), (300, 26), (600, 30), (1200, 31), (2700, 34), (4900, 45), (5450, 46), (8600, 60)] {
            #expect(abs(t.time(at: meters).timeIntervalSince(at(minutes))) < 3, "\(meters)")
        }
    }

    @Test func saysWhatToDoNext() throws {
        var g = Guide(trip()), said: [String] = []
        func go(_ meters: Double, _ minutes: Double) -> TransitMoment? {
            if let text = g.update(east(meters), time: at(minutes)) { said.append(text) }
            return g.moment(at: at(minutes))
        }
        #expect(g.opening == "Walk to Garbatella. Walk east on Via Roma")
        guard case .walk("Garbatella", let turn?, let meters, let then?) = go(145, 24) else { Issue.record("no turn"); return }
        #expect(turn.sign == .right && abs(meters - 55) < 2 && then.line.sign == "B")
        guard case .walk("Garbatella", nil, let left, _) = go(210, 25) else { Issue.record("still a turn"); return }
        #expect(abs(left - 390) < 2)
        #expect(go(590, 28) == .wait(b))
        // In front of the train, it's only the position that moves
        #expect(go(700, 29) == .wait(b) && go(610, 31) == .wait(b))
        #expect(go(1500, 32) == .ride(b, stops: 3, next: b.stops[1]) && go(2000, 33) == .ride(b, stops: 2, next: b.stops[2]))
        guard case .getOff(b, let change?) = go(3700, 37), case .change = change.kind else { Issue.record("no last stop"); return }
        guard case .change(a, let seconds) = go(4820, 41) else { Issue.record("no change"); return }
        #expect(abs(seconds - 144) < 4)
        #expect(go(4900, 43) == .wait(a))
        guard case .ride(a, 2, _) = go(5500, 46), case .getOff(a, let walk?) = go(6100, 48), case .walk("Museum", _) = walk.kind else { Issue.record("no second ride"); return }
        guard case .walk("Museum", nil, _, nil) = go(8100, 54) else { Issue.record("no last walk"); return }
        #expect(go(8600, 60) == nil && g.progress.hasArrived)
        #expect(said == ["In 60 meters, turn right onto Via Nova", "Take the B towards Rebibbia", "Get off at the next stop, Termini", "Take the A towards Battistini", "Get off at the next stop, Ottaviano", "You have arrived"])
    }

    /// The last position comes at the entrance, and the next one after the last stop.
    @Test func goesOnWithoutPositions() {
        var g = Guide(trip()), said: [String] = []
        _ = g.update(east(560), time: at(28))
        func wait(until minutes: Double) -> TransitMoment? {
            if let text = g.tick(at(minutes)) { said.append(text) }
            return g.moment(at: at(minutes))
        }
        guard case .walk = wait(until: 28.5), case .walk = wait(until: 29.9) else { Issue.record("went on too early"); return }
        #expect(wait(until: 31) == .ride(b, stops: 3, next: b.stops[1]))
        #expect(wait(until: 33) == .ride(b, stops: 2, next: b.stops[2]))
        guard case .getOff(b, _) = wait(until: 37), case .change = wait(until: 41) else { Issue.record("no change"); return }
        #expect(wait(until: 44) == .wait(a) && wait(until: 46) == .ride(a, stops: 2, next: a.stops[1]))
        // A guess a kilometer wide is no position
        _ = g.update(east(200), accuracy: 1000, time: at(47))
        guard case .getOff(a, _) = wait(until: 50), case .getOff(a, _) = wait(until: 58) else { Issue.record("left the train on its own"); return }
        #expect(said == ["Get off at the next stop, Termini", "Take the A towards Battistini", "Get off at the next stop, Ottaviano"])
        _ = g.update(east(8200), time: at(59))
        guard case .walk = g.moment(at: at(59)) else { Issue.record("no last walk"); return }
    }

    /// A missed train moves the times of everything after it, up to where the next one waits long enough.
    @Test func expectsLaterTimesAfterAMissedTrain() {
        var g = Guide(trip())
        _ = g.update(east(145), time: at(24))
        #expect(g.coming(at: at(24)).dropFirst().map(\.start) == [30, 40, 45, 52].map(at))
        _ = g.update(east(590), time: at(33))
        let late = g.coming(at: at(33))
        // Four minutes later to Termini, and then the next line A, three minutes later
        #expect(late.map(\.start) == [34, 44, 48, 55].map(at) && late.last?.end == at(63))
        #expect(g.expected(at: at(33)).map(\.start) == [22, 34, 44, 48, 55].map(at) && g.arrival(at: at(33)) == at(63))
        #expect(late.first?.ride?.stops.map(\.time) == [34, 36, 40, 44].map(at) && late.first?.ride?.later == [at(38)])
        #expect(Guide.Prompt(.getOff(b), in: g, to: "Museum", zone: TimeZone(identifier: "Europe/Rome") ?? .current, now: at(33)).text == "Termini, 9:44. Then change to the A.")
        #expect(Guide.Prompt(.getOff(a), in: g, to: "Museum", zone: TimeZone(identifier: "Europe/Rome") ?? .current, now: at(33)).text == "Ottaviano, 9:55")
    }

    /// The ride behind the person keeps the times that it had.
    @Test(arguments: [false, true]) func remembersALateRide(_ isBelowGround: Bool) {
        var g = Guide(trip())
        _ = g.update(east(590), time: at(33))
        if isBelowGround { _ = g.tick(at(36)); _ = g.tick(at(44.5)) } else { for (meters, minutes) in [(1800.0, 36.0), (4750, 43.9), (4830, 44.5)] { _ = g.update(east(meters), time: at(minutes)) } }
        let ride = g.expected(at: at(44.5))[1]
        #expect(g.progress.step == 2 && abs(ride.end.timeIntervalSince(at(44))) < 10 && abs(ride.start.timeIntervalSince(at(34))) < 10)
    }

    /// The time of the arrival stays while someone walks about as fast as planned.
    @Test func keepsTheArrival() {
        var g = Guide(trip())
        for minutes in [24.0, 24.5, 25] { _ = g.update(east(145), time: at(minutes)) }
        #expect(g.coming(at: at(24.5)).first?.end == at(30) && g.arrival(at: at(24.5)) == at(60))
        for (meters, minutes) in [(590.0, 29.0), (2000, 33), (4300, 39), (6500, 50), (8100, 53.5)] { _ = g.update(east(meters), time: at(minutes)) }
        #expect(g.arrival(at: at(53.5)) == at(60) && g.arrival(at: at(58)) != at(60))
    }

    /// What the watch taps for, and what it says then.
    @Test func tapsToGetOnAndOff() throws {
        var g = Guide(trip()), cues: [String] = [], prompts: [Guide.Prompt] = []
        let rome = try #require(TimeZone(identifier: "Europe/Rome"))
        for (meters, minutes) in [(145.0, 24.0), (190, 24.5), (210, 25), (590, 28), (700, 31), (2000, 33), (3700, 37), (4820, 41), (4895, 43), (5500, 46), (6100, 48), (8100, 54), (8600, 60)] {
            _ = g.update(east(meters), time: at(minutes))
            guard let cue = g.cue else { continue }
            prompts.append(Guide.Prompt(cue, in: g, to: "Museum", zone: rome, now: at(minutes)))
            switch cue {
            case .turn(let step): cues.append(step.text)
            case .getOn(let ride): cues.append("on " + ride.line.sign)
            case .getOff(let ride): cues.append("off " + ride.line.sign)
            case .offRoute: cues.append("off the route")
            case .arrived: cues.append("arrived")
            }
        }
        #expect(cues == ["Turn right onto Via Nova", "on B", "off B", "on A", "off A", "arrived"])
        #expect(prompts.map(\.title) == ["Turn right now", "Take the B", "Get off at the next stop", "Take the A", "Get off at the next stop", "You have arrived"])
        // Whoever is there too late gets the time of the next one
        #expect(Guide.Prompt(.getOn(b), in: g, to: "Museum", zone: rome, now: at(33)).text == "towards Rebibbia, at 9:34")
        #expect(prompts[1].text == "towards Rebibbia, at 9:30" && prompts[2].text == "Termini, 9:40. Then change to the A." && prompts[4].text == "Ottaviano, 9:52")
    }

    /// The watch plans the prompt to get off ahead, in case the system stops it in a tunnel.
    @Test func plansThePromptToGetOff() {
        var g = Guide(trip())
        #expect(g.getOffPrompts.isEmpty)
        _ = g.update(east(145), time: at(24))
        #expect(g.getOffPrompts.isEmpty)
        _ = g.update(east(590), time: at(28))
        #expect(g.getOffPrompts.map(\.ride) == [b, a] && g.getOffPrompts.map(\.time) == [36, 47].map(at))
        // Too late for this train, so it's the next one, four minutes later. The line A that follows is only three minutes later
        _ = g.update(east(590), time: at(33))
        #expect(g.getOffPrompts.map(\.time) == [40, 50].map(at))
        _ = g.tick(at(40.1))
        #expect(g.cue == .getOff(b) && g.getOffPrompts.map(\.ride) == [a])
        _ = g.tick(at(40.2))
        #expect(g.cue == nil)
    }

    @Test func sendsTheNextDeparturesToTheWatch() async throws {
        let all = [44.0, 24, 34, 64, 54, 74, 14].map { trip(leave: $0 - 2) }
        let sent = Wrist.Departures(all, zone: "Europe/Rome", ended: "2027-01-01")
        #expect(sent.trips.compactMap(\.leave) == [12, 22, 32, 42, 52, 62].map(at))
        var box = Wrist.Outbox(size: 2000)
        let spot = Wrist.Spot(id: "n1", name: "Museum", symbol: "", group: "", coordinate: east(8600), note: "")
        let answer = try await Wrist.ask(.way(to: spot, from: home, mode: .transit, heading: nil)) { data in
            if case .more(let id, let i) = try Wrist.read(Wrist.Question.self, from: data) { return try #require(box.piece(i, of: id)) }
            return try box.add(.departures(sent))
        }
        guard case .departures(let got) = answer else { Issue.record("no departures"); return }
        // A path is rounded to a few centimeters on the way
        #expect(got.trips.map(\.steps) == sent.trips.map(\.steps) && got.trips.map(\.leave) == sent.trips.map(\.leave))
        #expect(got.zone == "Europe/Rome" && got.ended == "2027-01-01")
    }

    /// Whoever comes too late takes the next train, and the stops follow that one.
    @Test func takesTheNextTrain() {
        var g = Guide(trip())
        _ = g.update(east(590), time: at(33))
        #expect(b.departures(from: at(33)) == [34, 38].map(at))
        #expect(g.tick(at(33.9)) == nil && g.moment(at: at(33.9)) == .wait(b))
        _ = g.tick(at(35))
        #expect(g.moment(at: at(35)) == .ride(b, stops: 3, next: b.stops[1]))
        _ = g.tick(at(40.5))
        guard case .getOff = g.moment(at: at(40.5)) else { Issue.record("not at the last stop"); return }
    }

    /// A delay on one train isn't one on the next, and no position comes between them.
    @Test func takesTheRightTrainAfterALateOne() {
        var g = Guide(trip())
        _ = g.update(east(590), time: at(33))
        for (minutes, step) in [(43.9, 1), (44.5, 2), (47.5, 3), (48.5, 3)] {
            _ = g.tick(at(minutes))
            #expect(g.progress.step == step, "\(minutes)")
        }
        #expect(g.moment(at: at(48.5)) == .ride(a, stops: 2, next: a.stops[1]))
        // The next stop is at 50, and not at 51
        _ = g.tick(at(50.1))
        #expect(g.cue == .getOff(a))
    }

    /// On the wrong train, positions come, and the timetable doesn't put the person back on the right one.
    @Test func staysOffTheWay() {
        var g = Guide(trip())
        _ = g.update(east(590), time: at(28))
        _ = g.update(east(1000), time: at(31))
        var said: [String] = []
        for i in 0 ..< 10 { g.update(east(1500).moved(900, bearing: 0), time: at(32 + Double(i) / 5)).map { said.append($0) } }
        #expect(said == ["You are off the route"])
        #expect(g.progress.isOff && g.tick(at(34)) == nil && g.progress.isOff)
        // Without any position, only the timetable is left
        _ = g.tick(at(35))
        #expect(!g.progress.isOff && g.progress.step == 1)
    }

    @Test func skipsToTheNextMoment() {
        var g = Guide(trip()), moments: [String] = []
        for _ in 0 ..< 9 where !g.progress.hasArrived {
            switch g.moment(at: at(29)) {
            case .walk(let to, _, _, _): moments.append("walk to " + to)
            case .change(let ride, _): moments.append("change to " + ride.line.sign)
            case .wait(let ride): moments.append("wait for " + ride.line.sign)
            case .ride(let ride, _, _), .getOff(let ride, _): moments.append("take " + ride.line.sign)
            case nil: moments.append("nothing")
            }
            g.skip(time: at(29))
        }
        #expect(moments == ["walk to Garbatella", "wait for B", "take B", "change to A", "wait for A", "take A", "walk to Museum"] && g.progress.hasArrived)
    }

    @Test func keepsTheTurnsAfterAStop() throws {
        let t = try #require(Trip([trip(), trip()], stops: ["Museum"]))
        guard case .stop(1, "Museum") = t.parts[5].kind, case .walk(_, let turns) = t.parts[6].kind else { Issue.record("\(t.parts.map(\.kind))"); return }
        #expect(abs(turns[1].at - t.parts[6].at - 200) < 2)
    }

    /// The next buses of a real line.
    @Test func findsWhatLeavesLater() throws {
        let t = try #require(try Packs.bologna.get().timetable), nine = date("2027-01-13 09:00")
        let all = t.journeys(from: Coordinate(lat: 44.49381, lon: 11.34293), to: Coordinate(lat: 44.4917, lon: 11.3622), leaving: nine)
        var found = 0
        for leg in all.flatMap(\.legs) {
            guard case .ride(let line, let sign, let stops, let path) = leg else { continue }
            let ride = Ride(line: line, headsign: sign, stops: stops, along: path), later = t.later(than: ride)
            found += later.count
            #expect(later.count <= 3 && later.allSatisfy { $0 > ride.start } && later == later.sorted())
            #expect(ride.meters == ride.meters.sorted())
        }
        #expect(found > 0)
    }

    /// The few words for the lock screen and the watch's Smart Stack.
    @Test func saysAtAGlanceWhatComesNext() {
        let trip = trip()
        var guide = Guide(trip)
        func glance(_ meters: Double, _ minutes: Double) -> Glance {
            _ = guide.update(east(meters), time: at(minutes))
            return guide.glance(to: "Museum", zone: TimeZone(identifier: "Europe/Rome")!, now: at(minutes))
        }
        let walk = glance(0, 22)
        #expect(walk.main == "200 m" && walk.title == "Turn right onto Via Nova" && walk.line?.sign == "B" && walk.note == "Leaves 9:30" && walk.arrive == "Arrive 10:00")
        let wait = glance(600, 28)
        #expect(wait.main == "2 min" && wait.title == "towards Rebibbia" && wait.note == "Leaves 9:30")
        let ride = glance(1000, 31)
        #expect(ride.main == "3 stops" && ride.title == "Get off at Termini" && ride.note == "There 9:40")
        #expect(glance(4000, 38).main == "Next stop")
        let change = glance(4850, 41)
        #expect(change.title == "Change to the A" && change.line?.sign == "A" && change.note == "Leaves 9:45")
        #expect(trip.sketched.count == 3 && trip.sketched.allSatisfy { $0.upperBound - $0.lowerBound <= 601 })
    }
}
