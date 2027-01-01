import Testing
@testable import WayfinderKit

@Test func polylinesSurviveARoundTrip() {
    let points = [Coordinate(lat: 43.911334, lon: 5.200312), Coordinate(lat: 43.90001, lon: -5.1), Coordinate(lat: -12.5, lon: 5.3)]
    #expect(Polyline.decode(Polyline.encode(points)) == points)
}

@Test func findsAPositionOnAPath() throws {
    let a = Coordinate(lat: 44, lon: 11), b = a.moved(1000, bearing: 90), c = b.moved(500, bearing: 0)
    let path = Path([a, b, c])
    #expect(abs(path.length - 1500) < 3)
    let hit = try #require(path.nearest(to: a.moved(400, bearing: 90).moved(20, bearing: 180)))
    #expect(abs(hit.at - 400) < 2 && abs(hit.off - 20) < 1)
    #expect(abs(path.bearing(at: 1300)) < 1 || path.bearing(at: 1300) > 359)
    #expect(path.slice(from: 900, to: 1100).count == 3)
}

@Test func turnsGoTheShortWay() {
    #expect(turn(from: 350, to: 10) == 20)
    #expect(turn(from: 10, to: 350) == -20)
    #expect(turn(from: 0, to: 180) == 180)
}

@Test func distancesReadWell() {
    let km = Units(), mi = Units(miles: true)
    #expect(km.distance(84) == "80 m" && km.distance(1234) == "1.2 km" && km.distance(12345) == "12 km" && km.distance(999) == "1.0 km")
    #expect(mi.distance(6) == "20 ft" && mi.distance(100) == "350 ft" && mi.distance(1609) == "1.0 mi")
    #expect(Units.duration(3900) == "1 h 05" && Units.duration(20) == "1 min")
}
