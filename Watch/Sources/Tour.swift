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
            case .way(_, _, let mode, _): return .way(trip(mode))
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
        case "results": self.path = [.results("Quiet café")]
        case "ways", "phone": self.path = [.ways(Self.goal)]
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
