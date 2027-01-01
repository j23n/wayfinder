import Foundation
import Testing
@testable import WayfinderKit

/// Three square maps next to each other: west, middle and east. Roads cross their borders at a few points.
@Suite struct CrossingTests {
    private func info(_ id: String, _ west: Double, points: [Crossing] = [], minutes: [UInt8] = []) -> PackInfo {
        PackInfo(format: 4, id: id, name: id, country: "", bbox: [west, 45, west + 1, 46], start: .init(name: "", lat: 45.5, lon: west + 0.5), timezone: "Europe/Rome", date: "2027-01-01",
                 sizes: [:], timetables: [], crossings: points.isEmpty ? nil : Crossings(points: points, minutes: Data(minutes)))
    }

    private func cross(_ map: String, _ road: Int, _ lat: Double, _ lon: Double, _ way: Crossing.Way = .both) -> Crossing {
        Crossing(map: map, road: road, way: way, coordinate: Coordinate(lat: lat, lon: lon))
    }

    /// As the crow flies, at a speed in meters a second.
    private func straight(_ speed: Double) -> Itineraries.Times {
        { _, a, b in a.map { x in b.map { x.distance(to: $0) / speed } } }
    }

    private let start = Coordinate(lat: 45.5, lon: 10.9), near = Coordinate(lat: 45.5, lon: 11.1)

    @Test func walksOverTheBorder() throws {
        let points = [cross("middle", 0, 45.5, 11), cross("middle", 11, 45.51, 11), cross("middle", 11, 45.9, 11)]
        let found = try Itineraries(from: start, to: near, mode: .walk, here: [info("west", 10), info("middle", 11)], crossings: ["west": points], others: [], times: straight(1.3)).find()
        // Nobody walks on the motorway
        let way = try #require(found.first)
        #expect(found.count == 1 && way.maps == ["west", "middle"])
        #expect(way.pieces == [.init(map: "west", from: start, to: points[1].coordinate), .init(map: "middle", from: points[1].coordinate, to: near)])
    }

    @Test func drivesTheRightWay() throws {
        // Each side of a motorway is a point of its own. The other map calls the way out the way in.
        let points = [cross("west", 0, 45.5, 11, .out), cross("west", 0, 45.502, 11, .in)]
        let maps = [info("west", 10), info("middle", 11)]
        let out = try Itineraries(from: start, to: near, mode: .car, here: maps, crossings: ["middle": points], others: [], times: straight(20)).find()
        #expect(out.first?.pieces.first?.to == points[1].coordinate)
        let back = try Itineraries(from: near, to: start, mode: .car, here: maps, crossings: ["middle": points], others: [], times: straight(20)).find()
        #expect(back.first?.pieces.first?.to == points[0].coordinate)
    }

    @Test func namesTheMapsInBetween() throws {
        let border = [cross("middle", 0, 45.5, 11), cross("middle", 0, 45.2, 11)], other = [cross("middle", 0, 45.5, 12)]
        // In the middle it takes 50 minutes from the first point, and there is no way from the second
        let inside = [cross("west", 0, 45.5001, 11), cross("west", 0, 45.2, 11), cross("east", 0, 45.5, 12)]
        let middle = info("middle", 11, points: inside, minutes: [0, 9, 50, 9, 0, 255, 50, 255, 0])
        let west = info("west", 10, points: border, minutes: [0, 9, 9, 0]), east = info("east", 12, points: other, minutes: [0]), end = Coordinate(lat: 45.5, lon: 12.1)
        var asked: Set<String> = []
        let times: Itineraries.Times = { map, a, b in
            asked.insert(map)
            return a.map { x in b.map { x.distance(to: $0) / 20 } }
        }
        let found = try Itineraries(from: start, to: end, mode: .car, here: [west, east], crossings: ["west": border, "east": other], others: [middle], times: times).find()
        let way = try #require(found.first)
        #expect(found.count == 1 && way.maps == ["west", "middle", "east"] && asked == ["west", "east"])
        #expect(way.pieces[1] == .init(map: "middle", from: border[0].coordinate, to: other[0].coordinate))
        #expect(abs(way.seconds - 3000 - start.distance(to: border[0].coordinate) / 20 - other[0].coordinate.distance(to: end) / 20) < 1)
        // Without the list of maps there is no way
        #expect(try Itineraries(from: start, to: end, mode: .car, here: [west, east], crossings: ["west": border, "east": other], others: [], times: times).find().isEmpty)
        // Walks need every map too, and how long they take is a guess
        let walk = try Itineraries(from: start, to: end, mode: .bike, here: [west, east], crossings: ["west": [cross("middle", 2, 45.5, 11)], "east": [cross("middle", 2, 45.5, 12)]], others: [middle],
                                   times: straight(4)).find()
        #expect(walk.first?.maps == ["west", "middle", "east"])
    }

    @Test func offersTheWayWithoutMoreMaps() throws {
        // Straight through the middle, or around it through the north
        let north = PackInfo(format: 4, id: "north", name: "", country: "", bbox: [10, 46, 13, 47], start: .init(name: "", lat: 46.5, lon: 11), timezone: "", date: "", sizes: [:], timetables: [])
        let maps = [info("west", 10), info("east", 12), north], end = Coordinate(lat: 45.9, lon: 12.05), from = Coordinate(lat: 45.9, lon: 10.95)
        let middle = info("middle", 11, points: [cross("west", 0, 45.9, 11), cross("east", 0, 45.9, 12)], minutes: [0, 45, 45, 0])
        let crossings = ["west": [cross("middle", 0, 45.9, 11), cross("north", 0, 46, 10.95)], "east": [cross("middle", 0, 45.9, 12), cross("north", 0, 46, 12.05)]]
        let found = try Itineraries(from: from, to: end, mode: .car, here: maps, crossings: crossings, others: [middle], times: straight(20)).find()
        #expect(found.map(\.maps) == [["west", "middle", "east"], ["west", "north", "east"]])
        // A minute more isn't worth a download
        let close = try Itineraries(from: from, to: end, mode: .car, here: maps, crossings: crossings, others: [middle], times: straight(36)).find()
        #expect(close.map(\.maps) == [["west", "north", "east"]])
    }

    @Test func asksLittle() throws {
        // Asking a map takes long, so only crossings that can be on the best way count
        let west = (0 ..< 16).map { cross("middle", 4, 45.1 + Double($0) * 0.05, 11) }, east = (0 ..< 16).map { cross("middle", 4, 45.1 + Double($0) * 0.05, 12) }
        var asked: [String] = []
        let found = try Itineraries(from: start, to: Coordinate(lat: 45.5, lon: 12.1), mode: .car, here: [info("west", 10), info("middle", 11), info("east", 12)], crossings: ["west": west, "east": east], others: []) { map, a, b in
            asked.append(map)
            #expect(a.count == 1 || b.count == 1)
            return a.map { x in b.map { x.distance(to: $0) / 20 } }
        }.find()
        #expect(found.first?.pieces.allSatisfy { abs($0.to.lat - 45.5) < 0.001 } == true)
        // Of 32 crossings into the middle and 32 out of it
        #expect(asked.count < 12, "\(asked)")
    }

    @Test func asksLittleForALongRide() throws {
        // In the mountains a ride takes much longer than any guess, and every crossing could be on the best way
        let west = (0 ..< 16).map { cross("middle", 6, 45.1 + Double($0) * 0.05, 11) }, east = (0 ..< 16).map { cross("middle", 6, 45.1 + Double($0) * 0.05, 12) }
        var asked: [String] = []
        let found = try Itineraries(from: Coordinate(lat: 45.5, lon: 10.1), to: Coordinate(lat: 45.5, lon: 12.9), mode: .bike, here: [info("west", 10), info("middle", 11), info("east", 12)],
                                    crossings: ["west": west, "east": east], others: []) { map, a, b in
            asked.append(map)
            return a.map { x in b.map { x.distance(to: $0) / 2 } }
        }.find()
        #expect(found.first?.maps == ["west", "middle", "east"] && found.first?.pieces.count == 3)
        // At most once for each of 8 crossings into the middle
        #expect(asked.filter { $0 == "middle" }.count <= 8 && asked.count <= 11 && asked.filter { $0 == "west" }.count == 1, "\(asked)")
    }

    @Test func comesBackIntoAMapWhenItMust() throws {
        // The middle has no road from the west to the east. The one through the west comes back into the middle
        let points = [cross("middle", 6, 45.8, 11), cross("middle", 6, 45.2, 11)], out = [cross("middle", 6, 45.2, 12)]
        let found = try Itineraries(from: Coordinate(lat: 45.9, lon: 11.05), to: Coordinate(lat: 45.5, lon: 12.9), mode: .bike, here: [info("west", 10), info("middle", 11), info("east", 12)],
                                    crossings: ["west": points, "east": out], others: []) { map, a, b in
            a.map { x in b.map { map == "middle" && (x.lat > 45.6) != ($0.lat > 45.6) ? nil : x.distance(to: $0) / 4 } }
        }.find()
        #expect(found.first?.pieces.map(\.map) == ["middle", "west", "middle", "east"])
    }

    @Test func takesTheFasterRoadThroughTheNextMap() throws {
        // Both ends are in the west, where a mountain is in between. The road around it is in the middle
        let from = Coordinate(lat: 45.3, lon: 10.95), to = Coordinate(lat: 45.7, lon: 10.95), points = [cross("middle", 1, 45.3, 11), cross("middle", 1, 45.7, 11)]
        var asked = 0
        func find(under: TimeInterval) throws -> [Itinerary] {
            try Itineraries(from: from, to: to, mode: .car, here: [info("west", 10), info("middle", 11)], crossings: ["west": points], others: [], under: under) { map, a, b in
                asked += 1
                return a.map { x in b.map { x.distance(to: $0) / (map == "west" && x.distance(to: $0) > 10_000 ? 5 : 20) } }
            }.find()
        }
        #expect(try find(under: from.distance(to: to) / 5).first?.maps == ["west", "middle"])
        // The way in the west is as fast as can be
        asked = 0
        #expect(try find(under: from.distance(to: to) / 30).isEmpty && asked == 0)
    }

    @Test func drivesOnANetwork() throws {
        // Only the ends' maps are there. The country's main roads lead through the middle
        let main = cross("middle", 0, 45.5, 11), small = cross("middle", 6, 45.52, 11), other = cross("middle", 1, 45.5, 12)
        let middle = info("middle", 11, points: [cross("west", 0, 45.5, 11), cross("east", 1, 45.5, 12)], minutes: [0, 50, 50, 0])
        var country = info("italy", 10)
        country.regions = [middle]
        let end = Coordinate(lat: 45.5, lon: 12.1), crossings = ["west": [main, small], "east": [other]], maps = [info("west", 10), info("east", 12)]
        let found = try Itineraries(from: start, to: end, mode: .car, here: maps, crossings: crossings, networks: [country], others: [], times: straight(20)).find()
        #expect(found.count == 1 && found.first?.maps == ["west", "east"])
        #expect(found.first?.pieces.map(\.network) == [nil, "italy", nil] && found.first?.pieces[1].map == "middle")
        // It has no streets for an end in the middle, and none for a bike
        let inside = Coordinate(lat: 45.5, lon: 11.5)
        #expect(try Itineraries(from: start, to: inside, mode: .car, here: maps, crossings: crossings, networks: [country], others: [], times: straight(20)).find().first?.maps == ["west", "middle"])
        #expect(try Itineraries(from: start, to: end, mode: .bike, here: maps, crossings: crossings, networks: [country], others: [], times: straight(4)).find().first?.maps == ["west", "middle", "east"])
    }

    @Test func readsTheManifest() throws {
        let json = #"{"points":[["umbria",0,1,42.5,12.1],["umbria",2,0,42.6,12.2]],"minutes":"/wXS/w=="}"#
        let c = try JSONDecoder().decode(Crossings.self, from: Data(json.utf8))
        #expect(c.points == [cross("umbria", 0, 42.5, 12.1, .out), cross("umbria", 2, 42.6, 12.2)])
        #expect(c.seconds(from: 0, to: 1) == 300 && c.seconds(from: 1, to: 0) == 300 * 60 && c.seconds(from: 1, to: 1) == nil)
        #expect(try JSONDecoder().decode(Crossings.self, from: JSONEncoder().encode(c)) == c)
        #expect(c.index(of: cross("", 2, 42.601, 12.2), behind: "umbria", way: .in) == 1 && c.index(of: cross("", 0, 42.5, 12.1), behind: "umbria", way: .in) == nil)
    }

    @Test func joinsPieces() throws {
        let one = Trip(mode: .car, path: Path([Coordinate(lat: 45, lon: 11), Coordinate(lat: 45, lon: 11.01)]), seconds: 60, steps: [
            Step(sign: .start, text: "Drive east", at: 0, meters: 400, seconds: 30),
            Step(sign: .right, text: "Turn right onto A1", at: 400, meters: 386, seconds: 30, now: "Turn right onto A1. Then You will arrive at your destination."),
            Step(sign: .arrive, text: "Arrive at ", at: 786, meters: 0, seconds: 0)])
        let two = Trip(mode: .car, path: Path([Coordinate(lat: 45, lon: 11.01), Coordinate(lat: 45, lon: 11.02)]), seconds: 50, steps: [
            Step(sign: .start, text: "Drive east on A1", at: 0, meters: 700, seconds: 45), Step(sign: .left, text: "Turn left", at: 700, meters: 86, seconds: 5),
            Step(sign: .arrive, text: "Arrive at Home", at: 786, meters: 0, seconds: 0)])
        let t = try #require(Trip(pieces: [one, two]))
        #expect(t.steps.map(\.text) == ["Drive east", "Turn right onto A1", "Turn left", "Arrive at Home"])
        #expect(t.seconds == 110 && t.steps[1].seconds == 75 && abs(t.steps[1].meters - 1086) < 2 && t.steps[1].now == "Turn right onto A1.")
        #expect(t.stops.isEmpty && t.path.points.count == 3)
        #expect(Trip(pieces: [one]) == one && Trip(pieces: []) == nil)
    }

    /// Bologna's timetable twice is as good as once.
    @Test func searchesTwoTimetables() throws {
        let timetable = try #require(Packs.bologna.get().timetable), both = try #require(Timetables([timetable, timetable]))
        let a = Coordinate(lat: 44.4710, lon: 11.2750), b = Coordinate(lat: 44.5200, lon: 11.3900), leaving = date("2027-01-12 09:00")
        let found = both.nextJourneys(from: a, to: b, leaving: leaving), one = timetable.nextJourneys(from: a, to: b, leaving: leaving)
        #expect(found.count >= 3 && found.first?.arrive == one.first?.arrive)
        for j in found {
            #expect(j.leave >= leaving && j.rides > 0)
            guard case .walk(let from, _, _, _, _)? = j.legs.first, case .walk(_, let to, _, _, _)? = j.legs.last else { Issue.record("no walk at an end"); continue }
            #expect(from == a && to == b)
            // Every ride leaves after the one before it arrives
            let times = j.legs.compactMap { leg -> (Date, Date)? in if case .ride(_, _, let stops, _) = leg, let x = stops.first, let y = stops.last { (x.time, y.time) } else { nil } }
            #expect(zip(times, times.dropFirst()).allSatisfy { $0.1 <= $1.0 } && times.last.map { $0.1 <= j.arrive } == true)
        }
        #expect(Timetables([timetable]) == nil)
    }
}
