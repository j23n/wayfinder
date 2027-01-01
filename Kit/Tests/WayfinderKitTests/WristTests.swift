import Foundation
import Testing
@testable import WayfinderKit

@Suite struct WristTests {
    /// What the iPhone does with a message.
    private func reply(to data: Data, with answer: Wrist.Answer, from box: inout Wrist.Outbox) throws -> Data {
        if case .more(let id, let i) = try Wrist.read(Wrist.Question.self, from: data) { return try #require(box.piece(i, of: id)) }
        return try box.add(answer)
    }

    @Test(arguments: [300, 50_000]) func aTripArrivesWhole(_ size: Int) async throws {
        let trip = try trip("car", .car), here = try #require(trip.path.points.first)
        let spot = Wrist.Spot(id: "n1", name: "Giardini Margherita", symbol: "cup.and.saucer.fill", group: "food", coordinate: here, note: "")
        var box = Wrist.Outbox(size: size), messages = 0
        let answer = try await Wrist.ask(.way(to: spot, from: here, mode: .car, heading: nil)) { data in
            messages += 1
            return try reply(to: data, with: .way(trip.forWrist), from: &box)
        }
        #expect(answer == .way(trip.forWrist))
        #expect(size == 300 ? messages > 5 : messages == 1)
    }

    @Test func aProblemArrives() async throws {
        var box = Wrist.Outbox()
        let answer = try await Wrist.ask(.search("café", near: nil)) { try reply(to: $0, with: .problem(.noMap), from: &box) }
        #expect(answer == .problem(.noMap))
        #expect(box.piece(1, of: UUID()) == nil)
    }

    /// Each turn taps the wrist once, and the last tap is the arrival.
    @Test func tapsAtEachTurn() throws {
        let trip = try trip("walk", .walk)
        var guide = Guide(trip), cues: [Guide.Cue] = [], prompts: [Guide.Prompt] = []
        for at in stride(from: 0, through: trip.meters, by: 1.4) {
            _ = guide.update(trip.path.point(at: at), speed: 1.4)
            guard let cue = guide.cue else { continue }
            cues.append(cue)
            prompts.append(Guide.Prompt(cue, in: guide, to: "Giardini Margherita"))
        }
        let turns = trip.steps.dropFirst().filter { $0.sign != .arrive }.map { Guide.Cue.turn($0) }
        #expect(cues == turns + [.arrived])
        #expect(prompts.last?.title == "You have arrived" && prompts.last?.text == "Giardini Margherita")
        #expect(prompts.allSatisfy { !$0.text.isEmpty } && prompts.first?.title.hasSuffix(" now") == true)
    }

    @Test func pointsBackToTheRoute() throws {
        let trip = try trip("walk", .walk), on = trip.path.point(at: 200)
        var guide = Guide(trip)
        _ = guide.update(on)
        let away = on.moved(150, bearing: trip.path.bearing(at: 200) + 90)
        for _ in 0 ..< 4 { _ = guide.update(away) }
        let back = try #require(guide.wayBack(from: away))
        #expect(guide.needsNewRoute && away.distance(to: back) <= 151)
    }

    /// A trip from the iPhone comes with everything that the watch needs to go on with it.
    @Test func followsTheTripOfTheIPhone() async throws {
        let trip = try trip("walk", .walk), here = try #require(trip.path.points.last)
        let spot = Wrist.Spot(id: "n1", name: "Giardini Margherita", symbol: "tree.fill", group: "nature", coordinate: here, note: "")
        let leading = Wrist.Leading(route: 2, name: spot.name, notifies: true), led = Wrist.Led(leading, spot: spot, trip: trip, zone: "Europe/Rome", passed: 1)
        var box = Wrist.Outbox()
        #expect(try await Wrist.ask(.led) { try reply(to: $0, with: .led(led), from: &box) } == .led(led))
        #expect(try await Wrist.ask(.led) { try reply(to: $0, with: .led(nil), from: &box) } == .led(nil))
        #expect(led.id == leading.id && led.route == 2)
        #expect(try Wrist.read(Wrist.Leading.self, from: try Wrist.data(leading)) == leading)
    }

    @Test func saysAtAGlanceWhatComesNext() throws {
        let trip = try trip("walk", .walk)
        var guide = Guide(trip)
        let next = try #require(guide.next), glance = guide.glance(to: "Giardini Margherita")
        #expect(glance.symbol == next.sign.symbol && glance.title == (next.street.isEmpty ? next.text : next.street) && glance.arrive.hasPrefix("Arrive "))
        for _ in 0 ..< 3 { _ = guide.update(trip.path.point(at: 0).moved(500, bearing: 0)) }
        #expect(guide.glance(to: "").main == "Off the route")
        for at in stride(from: 0, through: trip.meters, by: 10) { _ = guide.update(trip.path.point(at: at)) }
        #expect(guide.glance(to: "Giardini Margherita") == Glance(symbol: "flag.fill", main: "Arrived", title: "Giardini Margherita"))
    }
}
