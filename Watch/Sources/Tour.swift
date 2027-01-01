#if DEBUG
import CoreLocation
import Foundation

/// A watch without an iPhone, for pictures of the screens: `-tour`, with the screen's name in `WAYFINDER_SCREEN`.
extension WatchModel {
    private static let start = Coordinate(lat: 44.4938, lon: 11.3430)
    private static let goal = Wrist.Spot(id: "tour-1", name: "Papierboot", symbol: "cup.and.saucer.fill", group: "food", coordinate: start.moved(900, bearing: 60), note: "Recent")

    private static func trip(_ mode: TravelMode) -> Trip {
        let a = start, b = a.moved(300, bearing: 90), c = b.moved(400, bearing: 30), d = c.moved(300, bearing: 100), path = Path([a, b, c, d])
        let speed = switch mode { case .walk, .transit: 1.3; case .bike: 4.0; case .car: 7.0 }
        func step(_ sign: Sign, _ text: String, _ street: String, _ i: Int) -> Step {
            let meters = i < 3 ? path.meters[i + 1] - path.meters[i] : 0
            return Step(sign: sign, text: text, street: street, at: path.meters[i], meters: meters, seconds: meters / speed)
        }
        return Trip(mode: mode, path: path, seconds: path.length / speed, steps: [
            step(.start, "Walk east on Reuterstraße", "Reuterstraße", 0), step(.slightLeft, "Bear left onto Maybachufer", "Maybachufer", 1),
            step(.right, "Turn right onto Friedelstraße", "Friedelstraße", 2), step(.arrive, "Arrive at Papierboot", "", 3),
        ])
    }

    /// A walk to the subway, three stops, a change, two stops and a walk.
    private static func rides(leavingIn minutes: Double) -> Trip {
        let leave = Date().addingTimeInterval(minutes * 60)
        func at(_ meters: Double) -> Coordinate { start.moved(meters, bearing: 60) }
        func ride(_ ref: String, _ color: String, to sign: String, _ stops: [(String, Double, Double)]) -> Journey.Leg {
            let all = stops.map { Journey.Stop(name: $0.0, coordinate: at($0.1), time: leave.addingTimeInterval($0.2 * 60)) }
            return .ride(line: .init(ref: ref, name: ref, mode: "subway", color: color), headsign: sign, stops: all, path: all.map(\.coordinate))
        }
        let journey = Journey(leave: leave, arrive: leave.addingTimeInterval(27 * 60), legs: [
            .walk(from: at(0), to: at(400), toName: "Kottbusser Tor", meters: 400, seconds: 300),
            ride("U8", "2B55A3", to: "Hermannstraße", [("Kottbusser Tor", 400, 6), ("Schönleinstraße", 1600, 8), ("Hermannplatz", 2600, 10), ("Boddinstraße", 3600, 12)]),
            .walk(from: at(3600), to: at(3700), toName: "Boddinstraße", meters: 100, seconds: 180),
            ride("U7", "8AC3E6", to: "Rudow", [("Boddinstraße", 3700, 16), ("Karl-Marx-Straße", 4800, 18), ("Neukölln", 6000, 20)]),
            .walk(from: at(6000), to: at(6600), toName: "", meters: 600, seconds: 420),
        ])
        return Trip(journey, to: goal.name, later: [1: [10, 20].map { leave.addingTimeInterval(($0 + 6) * 60) }])
    }

    private static let leading = Wrist.Leading(id: UUID(), name: goal.name, notifies: false)

    /// A made-up town: blocks along the way, a park and a river.
    private static func streets(around way: Path) -> Sketch {
        func line(_ kind: Sketch.Kind, _ points: [Coordinate]) -> Sketch.Shape? { Sketch.Shape(kind, [points]) }
        let along = [-180.0, -90, 90, 180].map { off in line(off == 90 ? .road : .street, way.points.indices.map { way.points[$0].moved(off, bearing: way.bearing(at: way.meters[$0], over: 40) + 90) }) }
        let across = stride(from: 0.0, through: way.length, by: 80).map { at in
            let p = way.point(at: at), side = way.bearing(at: at, over: 40) + 90
            return line(.street, [p.moved(-260, bearing: side), p.moved(260, bearing: side)])
        }
        let p = way.point(at: 220), park = [(95.0, 200.0), (95, 30), (175, 30), (175, 200), (95, 200)].map { way.point(at: $0.1).moved(-$0.0, bearing: way.bearing(at: $0.1) + 90) }
        let river = [-300.0, -100, 120, 300].map { p.moved(200, bearing: 90).moved($0, bearing: 20) }
        return Sketch((along + across + [line(.green, park), line(.stream, river), line(.path, [park[0], park[2]])]).compactMap(\.self))
    }

    static func forTour() -> WatchModel {
        let defaults = UserDefaults(suiteName: "tour") ?? .standard, screen = ProcessInfo.processInfo.environment["WAYFINDER_SCREEN"] ?? "home"
        defaults.removePersistentDomain(forName: "tour")
        defaults.set(screen != "ask", forKey: "askedForNotifications")
        let others = [("Kranich", "cup.and.saucer.fill", "food", "Want to go"), ("Kottbusser Tor", "tram.fill", "transit", "Want to go")].map {
            Wrist.Spot(id: $0.0, name: $0.0, symbol: $0.1, group: $0.2, coordinate: start, note: $0.3)
        }
        let model = WatchModel(position: Position(isLive: false), defaults: defaults) { question in
            if screen == "phone" || screen == "off" { throw Phone.NotNear() }
            switch question {
            case .search: return .spots([goal] + others)
            case .way(_, _, .transit, _): return .departures(Wrist.Departures([2, 12, 22].map { rides(leavingIn: $0) }, zone: TimeZone.current.identifier))
            case .way(_, _, let mode, _): return .way(trip(mode))
            case .streets(let way, _): return .streets(streets(around: way))
            case .led: return .led(Wrist.Led(id: leading.id, spot: goal, trip: trip(.walk), zone: TimeZone.current.identifier, passed: 0))
            case .end: return .led(nil)
            case .more: return .problem(.broken)
            }
        }
        model.known = Wrist.Known(spots: [goal] + others)
        model.stand(at: start)
        Task { await model.show(screen) }
        return model
    }

    private func stand(at c: Coordinate) {
        position.received(CLLocation(coordinate: CLLocationCoordinate2D(latitude: c.lat, longitude: c.lon), altitude: 0, horizontalAccuracy: 5, verticalAccuracy: 5, course: 90, speed: 1.3, timestamp: Date()))
    }

    private func show(_ screen: String) async {
        let trip = Self.trip(.walk), path = trip.path
        switch screen {
        case "home": return
        case "onphone": heard(Self.leading)
        case "results": self.path = [.results("Quiet café")]
        case "ways", "phone": self.path = [.ways(Self.goal)]
        case "departures":
            await findDepartures(to: Self.goal)
            self.path = [.departures(Self.goal)]
        case "tostop", "wait", "ride", "getoff", "change", "lastwalk":
            // Where the person is, in meters along the trip, and how long ago they left
            let (at, minutes): (Double, Double) = switch screen { case "tostop": (200, 2.5); case "wait": (400, 5); case "ride": (1500, 7.5); case "getoff": (3100, 10.5); case "change": (3650, 13); default: (6100, 21) }
            let trip = Self.rides(leavingIn: -minutes)
            await go(trip, to: Self.goal)
            for meters in stride(from: 0, through: at, by: 20) { stand(at: trip.path.point(at: meters)) }
        default:
            await go(trip, to: Self.goal)
            let end = switch screen { case "turn": 295.0; case "arrived": path.length; default: 180.0 }
            for at in stride(from: 0, through: end, by: 5) { stand(at: path.point(at: at)) }
            if screen != "turn" { hideTurn() }
            if screen == "off" { for _ in 0 ..< 5 { stand(at: path.point(at: 180).moved(120, bearing: 180)) } }
        }
    }
}
#endif
