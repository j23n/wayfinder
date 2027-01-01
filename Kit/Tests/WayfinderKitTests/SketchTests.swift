import Foundation
import Testing
@testable import WayfinderKit

@Suite struct SketchTests {
    @Test(arguments: [TravelMode.walk, .bike, .car]) func hasTheStreetsAroundTheWay(_ mode: TravelMode) throws {
        let pack = try Packs.bologna.get(), trip = try trip(mode.rawValue, mode), reach = Sketch.reach(mode)
        let sketch = [pack].sketch(along: trip.path, mode: mode)
        #expect(sketch.shapes.contains { $0.kind == .street } && sketch.shapes.contains { $0.kind == .road } && sketch.shapes.contains { $0.kind == .green })
        // The way is on streets all along
        let lines = sketch.shapes.filter { !$0.kind.isArea }.flatMap(\.lines).map(Path.init)
        for at in stride(from: 20, to: trip.meters - 20, by: 200) {
            let p = trip.path.point(at: at)
            #expect(lines.contains { $0.nearest(to: p).map { $0.off < 12 } ?? false }, "no street at \(at)")
        }
        // And nothing starts far away from it
        #expect(sketch.shapes.filter { !$0.kind.isArea }.allSatisfy { shape in shape.lines[0].contains { trip.path.nearest(to: $0).map { $0.off < reach + 1000 } ?? false } })
    }

    /// A kilometer on foot through a city takes a few kilobytes, and each point is where it was, give or take a meter.
    @Test func arrivesOnTheWatch() async throws {
        let pack = try Packs.bologna.get(), trip = try trip("walk", .walk), sketch = [pack].sketch(along: trip.path, mode: .walk)
        var box = Wrist.Outbox(), size = 0
        let answer = try await Wrist.ask(.streets(along: trip.path, mode: .walk)) { data in
            guard case .streets(let path, .walk) = try Wrist.read(Wrist.Question.self, from: data) else { return Data() }
            let reply = try box.add(.streets([pack].sketch(along: path, mode: .walk)))
            size += reply.count
            return reply
        }
        guard case .streets(let here) = answer else { Issue.record("no streets"); return }
        #expect(size < 20_000 && here.shapes.map(\.kind) == sketch.shapes.map(\.kind))
        let pairs = zip(here.shapes.flatMap(\.lines).joined(), sketch.shapes.flatMap(\.lines).joined())
        #expect(pairs.allSatisfy { $0.distance(to: $1) < 1.5 })
        #expect(throws: (any Error).self) { try Wrist.read(Sketch.self, from: try Wrist.data(Data([0, 1, 200]))) }
    }

    @Test func hasNothingWithoutAMap() throws {
        #expect([try Packs.bologna.get()].sketch(along: Path([Coordinate(lat: 0, lon: 0), Coordinate(lat: 0, lon: 0.01)]), mode: .walk).shapes.isEmpty)
        #expect([Pack]().sketch(along: try trip("walk", .walk).path, mode: .walk).shapes.isEmpty)
    }

    @Test func getsALongWayInParts() throws {
        let trip = try trip("car", .car), parts = trip.sketched
        #expect(parts.count == 2 && parts.first?.lowerBound == 0 && abs((parts.last?.upperBound ?? 0) - trip.meters) < 0.01)
        #expect(zip(parts, parts.dropFirst()).allSatisfy { $0.upperBound == $1.lowerBound })
        #expect(Trip(mode: .walk, path: Path([]), seconds: 0, steps: []).sketched.isEmpty)
    }
}
