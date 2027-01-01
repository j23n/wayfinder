import Foundation
import WayfinderKit

/// What the watch asks. It has no maps of its own.
extension AppModel {
    /// The last places and the saved ones, which the watch shows before the person searches.
    var known: Wrist.Known {
        var seen: Set<String> = []
        let all = settings.recents.places.map { ($0, "Recent") } + store.saved.all.map { ($0.place, store.saved.list(of: $0.id)?.name ?? "") }
        let spots = all.filter { hasMap(at: $0.0.coordinate) && seen.insert($0.0.id).inserted }.prefix(20).map { spot($0.0, note: $0.1) }
        return Wrist.Known(spots: spots, miles: settings.miles)
    }

    private func spot(_ place: Place, note: String) -> Wrist.Spot {
        Wrist.Spot(id: place.id, name: title(of: place), symbol: place.kind.symbol, group: place.kind.group, coordinate: place.coordinate, note: note)
    }

    func answer(_ question: Wrist.Question) async -> Wrist.Answer {
        switch question {
        case .search(let text, let near): .spots(await spots(for: text, near: near))
        case .way(let spot, let from, let mode, let heading): await way(to: spot, from: from, mode: mode, heading: heading)
        case .streets(let path, let mode): .streets(await streets(along: path, mode: mode))
        case .led: .led(led)
        case .end(let id): ended(id)
        // WatchLink has the pieces
        case .more: .problem(.broken)
        }
    }

    private func streets(along path: Path, mode: TravelMode) async -> Sketch {
        let packs = library.packs
        return await Self.off { packs.sketch(along: path, mode: mode) }
    }

    private func ended(_ id: UUID) -> Wrist.Answer {
        end(led: id)
        return .led(nil)
    }

    private func spots(for text: String, near: Coordinate?) async -> [Wrist.Spot] {
        guard let origin = near ?? origin else { return [] }
        let places = MapSearch(library.packs.map(\.places)), zone = library.pack(at: origin).flatMap { TimeZone(identifier: $0.info.timezone) } ?? zone
        let hits = await Self.off { places.search(text, from: origin, zone: zone, guess: Guesser.kinds) }
        // What the person calls a place counts too
        let own = store.saved.renamed(matching: text).map { Hit(place: $0.place, distance: origin.distance(to: $0.place.coordinate), why: "") }
        var seen: Set<String> = []
        return (own + hits).filter { hasMap(at: $0.place.coordinate) && seen.insert($0.id).inserted }.prefix(12).map { hit in
            let open = hit.place.openingHours.map { $0.isOpen(at: Date(), in: zone) ? ", open" : ", closed" } ?? ""
            return spot(hit.place, note: settings.units.distance(hit.distance) + open)
        }
    }

    private func way(to spot: Wrist.Spot, from: Coordinate, mode: TravelMode, heading: Double?) async -> Wrist.Answer {
        let question = DirectionsEngine.Question(from: from, to: spot.coordinate, name: spot.name, mode: mode, options: settings.options, miles: settings.miles, heading: heading)
        do {
            let trips = try await engine.answer(question, in: library.packs, networks: library.networks).trips
            guard let trip = trips.first else { return .problem(.noMap) }
            return mode == .transit ? .departures(departures(trips, from: from, to: spot)) : .way(trip.forWrist)
        } catch let problem as DirectionsProblem {
            return switch problem {
            case .outside: .problem(.noMap)
            case .noWay: .problem(.noWay)
            case .walkingIsFaster: .problem(.walkingIsFaster)
            case .tooFar: .problem(.tooFar)
            case .broken: .problem(.broken)
            }
        } catch { return .problem(.broken) }
    }

    private func departures(_ trips: [Trip], from: Coordinate, to spot: Wrist.Spot) -> Wrist.Departures {
        let places = [Place.point(from, name: ""), .point(spot.coordinate, name: "")], last = trips.compactMap(\.leave).max()
        return Wrist.Departures(trips, zone: library.pack(at: from)?.info.timezone ?? zone.identifier, ended: last.flatMap { endedTimetable(at: places, before: $0) })
    }
}
