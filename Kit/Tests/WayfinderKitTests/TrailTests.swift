import Foundation
import Testing
@testable import WayfinderKit
#if canImport(SQLite3)
import SQLite3
#else
import CSQLite
#endif

private let nemi = Coordinate(lat: 41.7135, lon: 12.7020)

private func file(_ body: String) -> Data { Data("<?xml version=\"1.0\"?><gpx version=\"1.1\" xmlns=\"http://www.topografix.com/GPX/1/1\">\(body)</gpx>".utf8) }

/// Points to the north, one every 111 m.
private func track(_ range: some Sequence<Int>, lon: Double = 5, height: (Int) -> Double? = { _ in nil }) -> String {
    let points = range.map { i -> String in
        let ele = height(i).map { "<ele>\($0)</ele>" } ?? ""
        return "<trkpt lat=\"\(44 + Double(i) / 1000)\" lon=\"\(lon)\">\(ele)</trkpt>"
    }
    return "<trkseg>\(points.joined())</trkseg>"
}

@Suite struct GPXTests {
    @Test func readsATrack() throws {
        let gpx = try GPX(file("<metadata><name>All of it</name></metadata><wpt lat=\"44.01\" lon=\"5\"><name>Hut &amp; spring</name></wpt><trk><name>Up the hill</name><type>hiking</type><extensions><x:name xmlns:x=\"x\">No</x:name></extensions>"
            + track(0 ... 20) { 100 + Double($0) * 20 } + "</trk>"))
        let trail = try #require(gpx.trails.first)
        #expect(gpx.trails.count == 1 && trail.name == "Up the hill" && trail.kind == .hiking && trail.isFromFile)
        #expect(abs(trail.length - 2224) < 5)
        // Evening out takes a little off both ends
        #expect((370 ... 400).contains(trail.ascent ?? 0) && trail.descent == 0)
        #expect(trail.points == [Trail.Point(name: "Hut & spring", coordinate: Coordinate(lat: 44.01, lon: 5))])
        // A straight line needs only its ends
        #expect(trail.line.parts.map(\.points.count) == [2])
    }

    @Test func aPlannedRouteCountsWithoutATrack() throws {
        let route = "<rte><name>Plan</name><rtept lat=\"44\" lon=\"5\"/><rtept lat=\"44.01\" lon=\"5\"><name>Turn</name></rtept></rte>"
        #expect(try GPX(file(route)).trails.map(\.name) == ["Plan"])
        #expect(try GPX(file(route + "<trk><name>Track</name>" + track(0 ... 5) + "</trk>")).trails.map(\.name) == ["Track"])
    }

    @Test func breaksAndSeveralTracks() throws {
        // Paused on the spot, and later taken up far away
        let one = "<trk>" + track(0 ... 5) + track(6 ... 9) + track(50 ... 60) + "</trk>"
        let gpx = try GPX(file(one + "<trk><type>MTB</type>" + track(0 ... 5, lon: 6) + "</trk>" + one), name: "Holiday")
        #expect(gpx.trails.map(\.name) == ["Holiday", "Holiday 2"])
        #expect(gpx.trails.map(\.line.parts.count) == [2, 1])
        #expect(gpx.trails.map(\.kind) == [.hiking, .mountainBiking])
        #expect(gpx.trails[0].heights == nil && gpx.trails[0].ascent == nil)
    }

    @Test func aFileWithOnlyPlaces() throws {
        let gpx = try GPX(file("<wpt lat=\"44.01\" lon=\"5\"><name>Hut</name></wpt><wpt lat=\"95\" lon=\"5\"><name>Nowhere</name></wpt>"))
        #expect(gpx.trails.isEmpty && gpx.places.map(\.name) == ["Hut"])
    }

    @Test func aBrokenFile() throws {
        #expect(throws: GPX.Problem.self) { try GPX(Data("hello".utf8)) }
        #expect(throws: GPX.Problem.self) { try GPX(file("<trk><trkseg><trkpt lat=\"x\" lon=\"5\"><ele>3</ele></trkpt></trkseg></trk>")) }
        // It breaks off in the middle
        let half = "<gpx><trk><name>Half</name><trkseg><trkpt lat=\"44\" lon=\"5\"/><trkpt lat=\"44.01\" lon=\"5\"/><trkpt lat=\"44.0"
        #expect(try GPX(Data(half.utf8)).trails.map(\.name) == ["Half"])
    }

    @Test func theSameLineIsTheSameTrail() throws {
        let a = try GPX(file("<trk><name>A</name>" + track(0 ... 5) + "</trk>")).trails[0], b = try GPX(file("<trk><name>B</name>" + track(0 ... 5) + "</trk>")).trails[0]
        #expect(a.id == b.id)
        // Devices with other versions of the app find it by this
        #expect(a.id == "g" + TrailLine.hash((0 ... 5).map { Coordinate(lat: 44 + Double($0) / 1000, lon: 5) }) && TrailLine.hash([]) == "cbf29ce484222325")
    }

    @Test func aRecordedTrackGetsShort() {
        // A walker's zigzag of a meter, and one real turn
        var points: [Coordinate] = (0 ... 1000).map { i in Coordinate(lat: 44 + Double(i) * 1e-5, lon: i % 2 == 0 ? 5 : 5.00001) }
        points += (1 ... 1000).map { i in Coordinate(lat: 44.01, lon: 5 + Double(i) * 1e-5) }
        let track = "<trk><trkseg>" + points.map { "<trkpt lat=\"\($0.lat)\" lon=\"\($0.lon)\"/>" }.joined() + "</trkseg></trk>"
        let trail = try? GPX(file(track)).trails.first
        #expect(trail?.line.parts.first?.points.count == 3)
        #expect(abs((trail?.length ?? 0) - 1912) < 10)
    }

    @Test func writesWhatItReads() throws {
        let trail = try GPX(file("<wpt lat=\"44.01\" lon=\"5\"><name>Hut</name></wpt><trk><name>A &lt; B</name><type>cycling</type>" + track(0 ... 20) { Double($0) * 20 } + track(50 ... 60) { Double($0) * 5 } + "</trk>")).trails[0]
        let again = try GPX(trail.gpx()).trails[0]
        #expect(again.name == "A < B" && again.kind == .biking && again.line == trail.line && again.points == trail.points)
        #expect(abs((again.ascent ?? 0) - (trail.ascent ?? 0)) < 30)
    }
}

@Suite struct TrailTests {
    static func index() throws -> TrailIndex { try TrailIndex(file: #require(Bundle.module.url(forResource: "trails", withExtension: "sqlite", subdirectory: "Answers"))) }
    private func search() throws -> TrailSearch { TrailSearch([try Self.index()]) }

    @Test func readsTheMapsTrails() throws {
        let trail = try #require(try search().trail("r3328048"))
        #expect(trail.name == "Circuito delle Faete di Rocca di Papa" && trail.ref == "509" && trail.kind == .hiking)
        #expect(trail.ascent == 285 && trail.descent == 293 && trail.heights?.count == 120)
        #expect(abs(trail.length - 7074) < 60)
        // It says that it's a loop, but it isn't
        #expect(!trail.isLoop && trail.canFollow && trail.marks == "White stripe on red")
        #expect(Units.duration(trail.seconds) == "2 h 32")
        #expect(try search().trail("r1") == nil)
        // As JSON, it stays the same
        #expect(try JSONDecoder().decode(Trail.self, from: JSONEncoder().encode(trail)) == trail)
    }

    @Test func findsTrailsUnderAFinger() throws {
        let trail = try #require(try search().trail("r3328050")), at = try #require(trail.line.parts.first).point(at: 2500)
        #expect(try search().trails(at: at, within: 20).contains { $0.id == trail.id })
        #expect(try search().trails(at: at, within: 20, TrailFilter(isBike: true)).allSatisfy { $0.kind.isBike })
        #expect(try search().trails(at: Coordinate(lat: 41.5, lon: 12.7), within: 50).isEmpty)
    }

    @Test func findsTrailsByNameAndNumber() throws {
        let s = try search()
        #expect(s.search(["periplo", "nemi"], from: nemi).first?.id == "r3328050")
        #expect(s.search(["509"], from: nemi).first?.id == "r3328048")
        #expect(s.search(["faet"], from: nemi).contains { $0.id == "r3328048" })
        #expect(s.search(["timbuktu"], from: nemi).isEmpty && s.search([], from: nemi).isEmpty && s.search(["\"", "*"], from: nemi).isEmpty)
    }

    @Test func trailsComeAfterTheFirstPlaces() throws {
        let trail = try #require(try search().trail("r3328048"))
        func before(_ text: String, of places: Int, called title: String? = nil) -> Int { TrailSearch.placesBefore(trail, called: title ?? trail.name, asked: text, of: places) }
        // How its name begins, and its number
        #expect(before("circuito", of: 40) == 3 && before(" Circuito delle Faete ", of: 40) == 3 && before("509", of: 40) == 3)
        // With few places it comes after them, and it's first only without any
        #expect(before("circuito", of: 2) == 2 && before("circuito", of: 0) == 0)
        // A word in the middle, a beginning that many names have, and another number
        #expect(before("faete", of: 40) == 40 && before("cir", of: 40) == 40 && before("50", of: 40) == 40)
        // The person's own name for it counts
        #expect(before("été à rome", of: 40, called: "Ete a Rome") == 3)
    }

    @Test func theClosestTrailsComeFirst() throws {
        let s = try search(), all = s.trails(near: nemi), hikes = s.trails(near: nemi, TrailFilter(isBike: false, most: 2 * 3600))
        #expect(all.count == 31 && zip(all, all.dropFirst()).allSatisfy { $0.distance <= $1.distance })
        #expect(!hikes.isEmpty && hikes.allSatisfy { $0.trail.kind == .hiking && $0.trail.seconds <= 7200 })
        #expect(s.trails(near: nemi, limit: 3) == Array(all.prefix(3)))
        // Two maps with the same trail show it once
        #expect(TrailSearch([try Self.index(), try Self.index()]).trails(near: nemi).count == 31)
    }

    @Test func pathsBetweenSignpostsDontCrowdTheList() throws {
        let copy = FileManager.default.temporaryDirectory.appendingPathComponent("trails-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: copy) }
        try Data(contentsOf: #require(Bundle.module.url(forResource: "trails", withExtension: "sqlite", subdirectory: "Answers"))).write(to: copy)
        var db: OpaquePointer?
        #expect(sqlite3_open(copy.path, &db) == SQLITE_OK)
        #expect(sqlite3_exec(db, "UPDATE trail SET rank=5, data=json_set(data,'$.rank',5) WHERE id='r3328050'", nil, nil, nil) == SQLITE_OK)
        sqlite3_close(db)
        let s = TrailSearch([try TrailIndex(file: copy)]), trail = try #require(s.trail("r3328050")), at = try #require(trail.line.parts.first).point(at: 2500)
        #expect(s.trails(near: nemi).count == 30 && !s.trails(near: nemi).contains { $0.id == trail.id })
        #expect(s.search(["periplo", "nemi"], from: nemi).first?.id == trail.id)
        #expect(s.trails(at: at, within: 20).last?.id == trail.id)
    }

    @Test func aPicnicSiteIsOnTheWayOnce() throws {
        let gordes = try Packs.gordes.get(), trails = TrailSearch([try #require(gordes.trails)])
        let ocres = try #require(trails.trail("r450631"))
        let all = gordes.places.places(ofKinds: ["picnic"], along: ocres.line, within: 60), once = gordes.places.places(ofKinds: ["picnic"], along: ocres.line, within: 60, apart: 200)
        #expect(!once.isEmpty && once.count < all.count)
        #expect(zip(once, once.dropFirst()).allSatisfy { !$0.place.name.isEmpty || !$1.place.name.isEmpty || $1.at - $0.at >= 200 })
    }

    @Test func readsQuestions() {
        #expect(TrailQuestion("hikes").isAbout && TrailQuestion("hikes").isBike == false && TrailQuestion("hikes").words.isEmpty)
        #expect(TrailQuestion("Mountain bike trails").isBike == true)
        #expect(TrailQuestion("the best hiking trails around here").words.isEmpty)
        #expect(TrailQuestion("loop hikes").onlyLoops)
        #expect(TrailQuestion("sentiero 509").words == ["509"])
        #expect(!TrailQuestion("Via Roma").isAbout && TrailQuestion("Via Roma").words == ["via", "roma"])
        #expect(!TrailQuestion("Loop bar").isAbout && TrailQuestion("Loop bar").words == ["loop", "bar"])
    }

    // MARK: Going along one

    /// A round of 4 km, and a straight line of 2 km.
    private let loop: Trail = {
        let c = Coordinate(lat: 44, lon: 5)
        var points = (0 ..< 72).map { c.moved(640, bearing: Double($0) * 5) }
        points.append(points[0])
        return Trail(id: "r1", name: "Round", kind: .hiking, line: TrailLine([points]))
    }()
    private let straight: Trail = {
        var t = Trail(id: "r2", name: "Line", kind: .biking, line: TrailLine([[Coordinate(lat: 44, lon: 5), Coordinate(lat: 44.018, lon: 5)]]))
        (t.from, t.to, t.ascent, t.descent) = ("Low", "High", 200, 10)
        return t
    }()

    @Test func aLoopStartsWhereThePersonIs() throws {
        #expect(loop.isLoop && !straight.isLoop)
        let here = Coordinate(lat: 44, lon: 5).moved(660, bearing: 180), path = try #require(loop.path(from: here))
        #expect(try #require(path.points.first).distance(to: here) < 25 && abs(path.length - loop.length) < 1)
        var guide = Guide(try #require(loop.trip(from: here)))
        _ = guide.update(here)
        #expect(!guide.progress.hasArrived && guide.progress.at < 30)
        // All the way around
        for i in 1 ... 410 where !guide.progress.hasArrived { _ = guide.update(guide.trip.path.point(at: Double(i) * 10)) }
        #expect(guide.progress.hasArrived)
        // From far away, it starts where the map says
        #expect(loop.path(from: here.moved(5000, bearing: 180)) == loop.line.parts[0])
    }

    @Test func theHeightsFollowTheWay() throws {
        var loop = loop, straight = straight
        loop.heights = Array(0 ..< 100)
        straight.heights = [100, 200, 290]
        #expect(straight.trip(from: nil)?.heights == [100, 200, 290])
        #expect(straight.trip(from: Coordinate(lat: 44.018, lon: 5))?.heights == [290, 200, 100])
        // Half of the way around
        let turned = try #require(loop.trip(from: Coordinate(lat: 44, lon: 5).moved(640, bearing: 180))?.heights)
        #expect(turned.count == 100 && (48 ... 50).contains(turned[0]) && turned.last == turned[0] - 1)
        let c = Coordinate(lat: 44, lon: 5)
        #expect(c.compass(to: c.moved(100, bearing: 350)) == "north" && c.compass(to: c.moved(100, bearing: 130)) == "southeast")
    }

    @Test func fromItsEndATrailLeadsBack() throws {
        let end = Coordinate(lat: 44.0181, lon: 5), trip = try #require(straight.trip(from: end))
        #expect(trip.path.points.first?.lat == 44.018 && trip.steps.last?.text == "Arrive at Low" && trip.ascent == 10 && trip.mode == .bike)
        #expect(straight.trip(from: nil)?.steps.last?.text == "Arrive at High")
        // In the middle, it goes on the usual way
        #expect(straight.trip(from: Coordinate(lat: 44.012, lon: 5))?.path.points.first?.lat == 44)
    }

    @Test func bikeRoutesHaveHeightsToo() throws {
        let bikes = try search().trails(near: nemi, TrailFilter(isBike: true)).map(\.trail)
        #expect(!bikes.isEmpty && bikes.allSatisfy { ($0.heights?.count ?? 0) > 1 && $0.ascent != nil && $0.descent != nil })
        #expect(Units().height(285.4) == "285 m" && Units(miles: true).height(285) == "935 ft")
        #expect(Units().height(1250) == "1,250 m" && Units().height(16672) == "16,672 m" && Units().height(-3) == "-3 m")
    }

    @Test func offATrailTheGuideLeadsBack() throws {
        var guide = Guide(try #require(straight.trip(from: nil)))
        #expect(guide.update(Coordinate(lat: 44.005, lon: 5)) == nil)
        let off = Coordinate(lat: 44.006, lon: 5.002)
        let said = (0 ..< 6).compactMap { _ in guide.update(off) }
        #expect(said == ["You are off the trail"] && guide.progress.isOff && !guide.needsNewRoute)
        #expect(try #require(guide.progress.back).distance(to: Coordinate(lat: 44.006, lon: 5)) < 5)
        _ = guide.update(Coordinate(lat: 44.007, lon: 5))
        #expect(!guide.progress.isOff && guide.progress.back == nil && abs(guide.progress.at - 778) < 5)
    }

    // MARK: Saving

    @Test func trailsAreInListsLikePlaces() throws {
        var s = Saved()
        s.save(loop)
        s.save(Place(id: "n1", name: "Café", kind: "cafe", coordinate: nemi))
        let added = s.add(listNamed: "Weekend"), weekend = try #require(added)
        s.save(straight, to: weekend)
        s.rename("r2", to: "My ride")
        #expect(s.title(of: straight) == "My ride" && s.list(of: "r2") == weekend && s.trails(in: weekend).count == 1)
        #expect(s.trails(matching: "ride").map(\.id) == ["r2"] && s.trails(matching: "line").map(\.id) == ["r2"])
        // Another version of its line keeps the name and the day
        s.save(straight, to: Saved.first)
        #expect(s.title(of: straight) == "My ride" && s.trails(in: Saved.first).count == 2)
        s.rename("r2", to: "Line")
        #expect(s.trails["r2"]?.ownName == "")
        s.remove(Saved.first, movingPlacesTo: weekend)
        #expect(s.trails(in: weekend).count == 2 && s.places(in: weekend).count == 1)
        s.remove("r1")
        #expect(s.trails.count == 1)
        #expect(Saved.count(places: 1, trails: 2) == "2 trails, 1 place" && Saved.count(places: 0, trails: 0) == "0 places" && Saved.count(places: 0, trails: 1) == "1 trail")
    }

    @Test func filesFromBeforeTrailsStillOpen() throws {
        let old = #"{"lists":[{"id":"want-to-go","name":"Want to go","added":0}],"places":{}}"#
        #expect(try JSONDecoder().decode(Saved.self, from: Data(old.utf8)).trails.isEmpty)
        var s = Saved()
        s.save(loop, at: Date(timeIntervalSince1970: 1_800_000_000))
        #expect(try JSONDecoder().decode(Saved.self, from: JSONEncoder().encode(s)) == s)
    }

    @Test func changesHaveTrails() {
        var old = Saved()
        old.save(loop)
        var new = old
        new.remove("r1")
        new.save(straight)
        let changes = new.changes(since: old)
        #expect(changes.removedTrails == ["r1"] && changes.trails.map(\.id) == ["r2"] && changes.places.isEmpty && old.applying(changes) == new)
    }

    @Test func geoJSONHasTrails() throws {
        var s = Saved()
        s.save(straight)
        s.rename("r2", to: "My ride")
        s.save(try GPX(file("<trk><name>Mine</name>" + track(0 ... 20) { Double($0) * 20 } + "</trk>")).trails[0])
        var other = Saved()
        #expect(try other.add(from: s.geoJSON()) == 2)
        #expect(Set(other.trails.keys) == Set(s.trails.keys) && other.title(of: straight) == "My ride")
        #expect(other.trails["r2"]?.trail.kind == .biking && other.trails["r2"]?.trail.ascent == 200 && other.trails["r2"]?.trail.line == straight.line)
        #expect(try other.add(from: s.geoJSON()) == 0)
        // From another app
        let line = #"{"type":"FeatureCollection","features":[{"type":"Feature","properties":{"title":"Walk"},"geometry":{"type":"LineString","coordinates":[[5,44,120],[5.01,44,130]]}}]}"#
        #expect(try other.add(from: Data(line.utf8)) == 1 && other.allTrails.contains { $0.title == "Walk" })
    }
}
