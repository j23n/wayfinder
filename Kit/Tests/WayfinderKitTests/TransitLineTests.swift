import Foundation
import Testing
@testable import WayfinderKit

/// Rome's lines from `pipeline/railways.py`, and Bologna's buses.
struct TransitLineTests {
    static func rome() throws -> RailwaySearch {
        RailwaySearch([try RailwayIndex(file: #require(Bundle.module.url(forResource: "railways", withExtension: "sqlite", subdirectory: "Answers")))])
    }

    private let termini = Coordinate(lat: 41.9009, lon: 12.5020), stop = Coordinate(lat: 44.5056, lon: 11.3430)
    private let zone = TimeZone(identifier: "Europe/Rome")!

    private func way(_ names: String...) -> TransitLine.Way {
        TransitLine.Way(stops: names.enumerated().map { .init(name: $1, coordinate: Coordinate(lat: 45 + Double($0) / 100, lon: 11)) })
    }

    @Test func readsAMetroLine() throws {
        let a = try #require(Self.rome().line("r207973"))
        #expect(a.title == "Metro A" && a.line.color == "F68B1F" && !a.track.isEmpty)
        // There and back
        #expect(a.ways.count == 2 && Set(a.ways.map(\.to)) == ["Anagnina", "Battistini"] && a.ways.allSatisfy { $0.stops.count == 27 })
        let change = try #require(a.ways[0].stops.first { $0.name.contains("Termini") })
        #expect(change.changes.contains { $0.ref == "B" } && !change.changes.contains { $0.ref == "A" })
        #expect(try Self.rome().line("r1") == nil)
        // Two lines have this sign
        let names = try ["r1721539", "r387417"].map { try #require(Self.rome().line($0)).title }
        #expect(names == ["Roma Viterbo (Extraurbana)", "Roma Viterbo (Urbana)"])
    }

    @Test func findsTheLinesAtAStation() throws {
        let lines = try Self.rome().lines(at: termini, place: "", within: 300)
        #expect(Set(lines.map(\.line.ref)).isSuperset(of: ["A", "B"]))
        // By its place, wherever that is
        #expect(try !Self.rome().lines(at: stop, place: "n5216453777").isEmpty)
        #expect(try Self.rome().lines(at: stop, place: "", within: 300).isEmpty)
    }

    @Test func knowsTheChangesAtAStopOfTheTimetable() throws {
        let rome = try Self.rome()
        var a = try #require(rome.line("r207973"))
        let i = try #require(a.ways[0].stops.firstIndex { $0.name.contains("Termini") })
        for j in a.ways[0].stops.indices { (a.ways[0].stops[j].changes, a.ways[0].stops[j].place) = ([], nil) }
        let found = rome.withChanges(a).ways[0].stops
        #expect(found[i].changes.contains { $0.ref == "B" } && !found[i].changes.contains { $0.ref == "A" } && found[i - 1].changes.isEmpty)
    }

    @Test func opensTheWayToAnEnd() {
        let line = TransitLine(id: "1", line: .init(ref: "1", name: "", mode: "subway", color: ""), ways: [way("Laurentina", "Roma Termini", "Rebibbia"), way("Rebibbia", "Roma Termini", "Laurentina")])
        #expect(line.way(to: "Laurentina", at: nil) == 1 && line.way(to: "REBIBBIA (MB)", at: nil) == 0 && line.way(to: nil, at: nil) == 0 && line.way(to: "Elsewhere", at: nil) == 0)
        // Nobody gets on at the end, so there it's the way back
        #expect(line.way(to: nil, at: line.ways[0].stops[2].coordinate) == 0)
        // The city's name says nothing
        let city = TransitLine(id: "2", line: line.line, ways: [way("Ovest", "Roma Tiburtina"), way("Est", "Roma Ostiense")])
        #expect(city.fits("Ostiense FS") == [0, 1] && city.fits("Roma Termini") == [0, 0] && city.fits("ROMA TIBURTINA") == [100, 0])
        #expect(TransitLine.words("Città (MA)") == TransitLine.words("CITTA"))
    }

    @Test func opensTheWayFromABranch() {
        func stops(_ names: [String], lon: Double) -> TransitLine.Way { .init(stops: names.enumerated().map { .init(name: $1, coordinate: Coordinate(lat: 45 + Double($0) / 100, lon: lon)) }) }
        let a = ["A1", "A2", "A3", "Fork", "Center"], b = ["B1", "B2", "B3", "Fork", "Center"]
        // Each branch has its way there and back
        let ways = Timetable.main([stops(a, lon: 11), stops(a.reversed(), lon: 11), stops(b, lon: 12), stops(b.reversed(), lon: 12)])
        #expect(ways.map(\.to) == ["Center", "A1", "Center", "B1"])
        // Nobody could tell a faster bus between the same ends from the usual one
        #expect(Timetable.main([way("A", "C"), way("A", "B", "C"), way("C", "B", "A")]).map(\.stops.count) == [2, 3])
        let line = TransitLine(id: "1", line: .init(ref: "1", name: "", mode: "bus", color: ""), ways: ways)
        #expect(line.way(to: "Center", at: ways[2].stops[1].coordinate) == 2)
        // Without that way, the other branch's goes to the right end at least
        let less = TransitLine(id: "1", line: line.line, ways: [ways[0], ways[1], ways[3]])
        #expect(less.way(to: "Center", at: ways[3].stops[3].coordinate) == 0)
    }

    @Test func aCircleHasTwoDirections() {
        let there = way("P0", "P1", "P2", "P3", "P4", "P0"), back = TransitLine.Way(stops: there.stops.reversed())
        #expect(Timetable.main([there, back, there]).count == 2)
        #expect(there.toward == "P0 via P2" && back.toward == "P0 via P3" && way("A", "B", "C", "D").toward == "D")
    }

    @Test func readsTheBusesOfAStreet() {
        #expect(TransitLine.refs(in: "12 64 N 12", among: ["12", "N 12", "4", "64"]) == ["12", "64", "N 12"])
        #expect(TransitLine.refs(in: "N 12", among: ["12", "N 12"]) == ["N 12"] && TransitLine.refs(in: "X 30", among: ["12"]).isEmpty)
    }

    @Test func namesLinesAsTheirSigns() {
        func title(_ ref: String, _ name: String, _ mode: String) -> String { TransitLine(id: "1", line: .init(ref: ref, name: name, mode: mode, color: ""), ways: []).title }
        #expect(title("64", "", "bus") == "Bus 64" && title("FREE1_OP1", "", "bus") == "Bus FREE1" && title("", "Night bus", "bus") == "Night bus")
        #expect(title("Roma Viterbo", "Roma Viterbo (Urbana)", "train") == "Roma Viterbo (Urbana)" && title("A", "A", "subway") == "Metro A")
    }

    @Test func keepsOneWayToEachEnd() {
        let kept = Timetable.main([way("A", "B", "C", "D"), way("D", "C", "B", "A"), way("B", "C", "D"), way("A", "B", "C"), way("A", "B", "E")])
        #expect(kept.map(\.to) == ["D", "A", "E"])
    }

    @Test func findsTheBusesAtAStop() throws {
        let t = try #require(try Packs.bologna.get().timetable)
        let lines = t.lines(near: stop, within: 150)
        #expect(!lines.isEmpty && Set(lines.map(\.id)).count == lines.count)
        for bus in lines {
            // The way through this stop
            #expect(bus.ways.count == 1 && bus.ways[0].stops.contains { $0.coordinate.distance(to: stop) < 200 } && bus.ways[0].path.count >= bus.ways[0].stops.count)
            let whole = try #require(bus.line.key.flatMap { t.line($0) })
            #expect(whole.id == bus.id && (1 ... 6).contains(whole.ways.count))
        }
    }

    @Test func knowsALineThatTwoFilesHave() {
        func line(_ ref: String, _ source: UInt32, _ way: TransitLine.Way, mode: String = "bus") -> TransitLine {
            TransitLine(id: "t\(source)", line: .init(ref: ref, name: "", mode: mode, color: "", key: .init(source: source, line: 1)), ways: [way])
        }
        let bus = line("190F", 0, way("A", "B", "C", "D"))
        // Some of its trips end before, or go the other way
        #expect(Timetable.isSame(line("RB 58", 0, way("A", "B")), line("RB58", 1, way("A", "B"))))
        #expect(Timetable.isSame(bus, line("190f_OP1", 1, way("A", "B", "C"))) && Timetable.isSame(line("190F", 1, way("D", "C", "B", "A")), bus))
        #expect(!Timetable.isSame(bus, line("190F", 0, way("A", "B"))) && !Timetable.isSame(bus, line("190", 1, way("A", "B"))) && !Timetable.isSame(bus, line("190F", 1, way("A", "B"), mode: "tram")))
        // Another town's bus only comes to the same station
        let other = TransitLine.Way(stops: [bus.ways[0].stops[0]] + (1 ... 3).map { .init(name: "\($0)", coordinate: Coordinate(lat: 45, lon: 11 + Double($0) / 100)) })
        #expect(!Timetable.isSame(bus, line("190F", 1, other)))
    }

    @Test func groupsDeparturesByLineAndEnd() throws {
        let t = try #require(try Packs.bologna.get().timetable), now = date("2027-01-13 09:00")
        let next = t.nextByLine(near: stop, within: 150, after: now, limit: 8)
        #expect(!next.isEmpty && next.count <= 8 && Set(next.map { $0.line.ref + $0.headsign }).count == next.count)
        #expect(next.allSatisfy { (1 ... 3).contains($0.times.count) && $0.times == $0.times.sorted() && $0.times[0] >= now && $0.railway == nil })
        #expect(next.map { $0.times[0] } == next.map { $0.times[0] }.sorted())
    }

    @Test func saysHowOftenABusRuns() throws {
        let t = try #require(try Packs.bologna.get().timetable), now = date("2027-01-13 09:00")
        let keys = try t.lines(near: stop, within: 150).map { try #require($0.line.key) }
        let services = try keys.map { try #require(t.line($0)) }.compactMap { t.service(of: $0, way: 0, at: now, in: zone) }
        #expect(services.contains { $0.minutes != nil } && services.allSatisfy { $0.first <= $0.last })
        // None of its trips gets to this end
        var bus = try #require(keys.compactMap(t.line).first { t.service(of: $0, way: 0, at: now, in: zone) != nil })
        bus.ways[0].stops.append(.init(name: "Xyz", coordinate: Coordinate(lat: 46, lon: 12)))
        #expect(t.service(of: bus, way: 0, at: now, in: zone) == nil)
        let times = ["2027-01-13 05:00", "2027-01-13 09:05", "2027-01-13 09:15", "2027-01-13 09:25", "2027-01-13 23:00"].map { date($0) }
        #expect(Timetable.Service(times, now: now) == .init(minutes: 10, first: times[0], last: times[4]))
        #expect(Timetable.Service(times, now: date("2027-01-13 20:00"))?.minutes == nil && Timetable.Service([], now: now) == nil)
    }

    @Test func knowsThePiersOfAStation() throws {
        let names = ["P.le Roma \"C\"", "San Zaccaria (M.V.E.) \"B1\"", "Rialto Mercato", "Porto “A”", "\"Le Vele\""].map(Timetable.station)
        #expect(names == ["P.le Roma", "San Zaccaria (M.V.E.)", "Rialto Mercato", "Porto", "\"Le Vele\""])
        // No boats leave from a bus stop
        #expect(try #require(try Packs.bologna.get().timetable).reach(ofFerryStop: stop, named: "") == 40)
    }

    @Test func knowsALineByItsStops() throws {
        let t = try #require(try Packs.bologna.get().timetable)
        var signed = try #require(t.lines(near: stop, within: 150).first { $0.ways[0].stops.count > 5 })
        let key = try #require(signed.line.key)
        signed.ways = try #require(t.line(key)).ways
        // The same line with the name that people know
        let metro = TransitLine(id: "r1", line: .init(ref: "A", name: "A", mode: "subway", color: "F68B1F"), ways: signed.ways)
        let other = TransitLine(id: "r2", line: .init(ref: "B", name: "B", mode: "subway", color: "3783C6"), ways: [way("X", "Y", "Z")])
        signed.line.mode = "subway"
        #expect(t.railway(of: signed.line, among: [other, metro])?.id == "r1" && t.railway(of: signed.line, among: [other]) == nil)
        // It isn't a much longer line that it shares its stops with
        var long = metro
        long.ways[0].stops += (0 ..< 3 * long.ways.map(\.stops.count).max()!).map { .init(name: "\($0)", coordinate: Coordinate(lat: 46, lon: 11)) }
        #expect(t.railway(of: signed.line, among: [long]) == nil)
        // Metro 1 and tram 1 are two lines
        let named = ["subway", "tram"].map { TransitLine(id: $0, line: .init(ref: "1", name: "1", mode: $0, color: ""), ways: [way("X", "Y", "Z")]) }
        #expect(t.railway(of: .init(ref: "1", name: "", mode: "tram", color: ""), among: named)?.id == "tram")
        #expect(t.railway(of: .init(ref: "1", name: "", mode: "tram", color: ""), among: [named[0]]) == nil)
        #expect(t.railway(of: .init(ref: "1", name: "", mode: "ferry", color: ""), among: named) == nil)
        #expect(t.railway(of: .init(ref: "1", name: "", mode: "train", color: ""), among: [named[0]])?.id == "subway")
        signed.line.ref = "b"
        #expect(t.railway(of: signed.line, among: [other, metro])?.id == "r2")
        signed.line.mode = "bus"
        #expect(t.railway(of: signed.line, among: [other, metro]) == nil)
    }

    @Test func comparesSigns() {
        #expect(Timetable.plain("RB 58") == Timetable.plain("rb58") && Timetable.plain("5.") == "5" && Timetable.plain("2/") != Timetable.plain("2"))
    }

    /// OpenStreetMap can lack a line's new end, or have one that it no longer goes to.
    @Test func takesTheStopsFromTheTimetable() throws {
        let t = try #require(try Packs.bologna.get().timetable), now = date("2027-01-13 09:00")
        let here = Coordinate(lat: 44.5056, lon: 11.3430)
        let real = try #require(t.lines(near: here, within: 600).filter { $0.line.mode == "train" }.compactMap { $0.line.key.flatMap(t.line) }
            .first { line in line.ways[0].stops.count > 5 && line.ways.indices.contains { t.service(of: line, way: $0, at: now, in: zone) != nil } })
        var map = real
        (map.id, map.line) = ("r1", .init(ref: real.line.ref.lowercased() + " ", name: "", mode: "train", color: "123456"))
        #expect(t.current(map, near: here, at: now, in: zone) == nil)
        // Without its last stops
        let c = try #require(real.ways[0].stops.first).coordinate
        map.ways = [.init(stops: Array(real.ways[0].stops.dropLast(2)))]
        let found = try #require(t.current(map, near: c, at: now, in: zone))
        #expect(found.ways == real.ways && found.line.color == "123456" && found.line.key == real.line.key)
        // Some operators don't say where a line goes between its stops, but the map does
        map.track = [real.ways[0].stops.map(\.coordinate) + [here]]
        let drawn = try #require(t.current(map, near: c, at: now, in: zone))
        #expect(zip(drawn.ways, real.ways).allSatisfy { $0.path == ($1.path == $1.stops.map(\.coordinate) ? [] : $1.path) } && drawn.track == map.track && !drawn.path(of: 0).isEmpty)
        // Opened at a station that the timetable doesn't have, which is on many ways
        let closed = TransitLine.Stop(name: "Closed", coordinate: real.ways[0].stops[3].coordinate.moved(2000, bearing: 90))
        var branched = map
        branched.ways = (0 ..< 8).map { _ in .init(stops: [closed] + map.ways[0].stops) }
        #expect(t.current(branched, near: closed.coordinate, at: now, in: zone) != nil || t.service(of: branched, way: 0, at: now, in: zone) != nil)
        // Another line with the same number, which only shares a station
        map.ways = [.init(stops: [real.ways[0].stops[0]] + way("X", "Y", "Z", "A", "B").stops)]
        #expect(t.current(map, near: c, at: now, in: zone) == nil)
    }
}
