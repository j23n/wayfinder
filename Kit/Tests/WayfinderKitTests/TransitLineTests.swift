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
        #expect(try Self.rome().lines(at: stop, place: "", within: 300).isEmpty)
    }

    @Test func opensTheWayToAnEnd() {
        let line = TransitLine(id: "1", line: .init(ref: "1", name: "", mode: "subway", color: ""), ways: [way("Laurentina", "Roma Termini", "Rebibbia"), way("Rebibbia", "Roma Termini", "Laurentina")])
        #expect(line.way(to: "Laurentina", at: nil) == 1 && line.way(to: "REBIBBIA (MB)", at: nil) == 0 && line.way(to: nil, at: nil) == 0 && line.way(to: "Elsewhere", at: nil) == 0)
        // Nobody gets on at the end, so there it's the way back
        #expect(line.way(to: nil, at: line.ways[0].stops[2].coordinate) == 0)
        #expect(TransitLine.sharedWords("Termini (MA-MB-FS)", "Roma Termini") == 1 && TransitLine.sharedWords("Città", "CITTA") == 1)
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
            #expect(whole.id == bus.id && (1 ... 6).contains(whole.ways.count) && Set(whole.ways.map(\.to)).count == whole.ways.count)
        }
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
        signed.line.ref = "b"
        #expect(t.railway(of: signed.line, among: [other, metro])?.id == "r2")
        signed.line.mode = "bus"
        #expect(t.railway(of: signed.line, among: [other, metro]) == nil)
    }
}
