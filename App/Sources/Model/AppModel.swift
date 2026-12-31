import CoreLocation
import Foundation
import Observation
import UIKit
import WayfinderKit

/// What the app shows and does. There is one map and one panel, and this says what is on them.
@MainActor @Observable
final class AppModel {
    enum Screen: Hashable {
        case home, layers
        case place(Place), directions(Place), navigation(Place), review(Place), edit(Place)

        var place: Place? {
            switch self {
            case .home, .layers: nil
            case .place(let p), .directions(let p), .navigation(let p), .review(let p), .edit(let p): p
            }
        }
    }

    /// How much of an iPhone's screen the panel takes.
    enum Size: CaseIterable { case small, low, middle, large }

    struct Notice: Equatable {
        var text: String
        var button = ""
        var isUndo = false
    }

    let library: Library
    let downloads: Downloads
    let settings: Settings
    let store: SavedStore
    let sync: SyncStore
    let community: Community
    let location: LocationService
    let voice = Voice()
    private let engine = DirectionsEngine()

    private(set) var stack: [Screen] = [.home]
    var screen: Screen { stack.last ?? .home }
    var size = Size.low
    var showsSettings = false
    /// Settings opens at the page with the maps.
    var opensMaps = false
    /// The list menu for the place on screen.
    var choosesList = false
    private(set) var notice: Notice?
    private var noticeEnds: Task<Void, Never>?
    private var undo: (() -> Void)?

    init(support: URL = .applicationSupportDirectory.appending(path: "Wayfinder"), defaults: UserDefaults = .standard, location: LocationService = LocationService(),
         maps: URL? = Downloads.address, syncPlace: ((URL) -> SyncStore.Backend)? = nil) {
        library = Library(added: support.appending(path: "Maps"))
        settings = Settings(defaults)
        downloads = Downloads(library: library, settings: settings, folder: support.appending(path: "Downloads"), list: maps)
        store = SavedStore(file: support.appending(path: "saved.json"))
        sync = SyncStore(store: store, folder: support.appending(path: "Sync"), defaults: defaults, place: syncPlace ?? { .chosen(folder: $0, defaults: defaults) })
        community = Community(file: support.appending(path: "community.json"))
        self.location = location
        voice.isOn = settings.isVoiceOn
        area = library.pack(settings.area) ?? library.packs.first
        library.changed = { [weak self] in self?.mapsChanged() }
        location.onFix = { [weak self] in self?.moved($0) }
        // Without any map, the world
        camera = CameraMove(id: 0, kind: area.map { .go($0.info.start.coordinate, zoom: 14.5) } ?? .go(Coordinate(lat: 30, lon: 10), zoom: 3), animated: false)
    }

    // MARK: Where the person is and looks

    /// The offline map that search and directions use: the one the person looks at.
    private(set) var area: Pack?
    private var knowsWhereToLook = false

    var zone: TimeZone { area.flatMap { TimeZone(identifier: $0.info.timezone) } ?? .current }
    /// The person's own position, if it's in the area.
    var here: Coordinate? { location.coordinate.flatMap { c in area?.info.box.contains(c) == true ? c : nil } }
    /// Where distances are measured from.
    var center: Coordinate { here ?? area?.info.start.coordinate ?? Coordinate(lat: 0, lon: 0) }

    /// "10 min walk", or the distance when that's a long walk.
    func away(_ meters: Double) -> String {
        let minutes = max(1, Int((meters * 1.3 / 80).rounded()))
        return minutes <= 45 ? "\(minutes) min walk" : settings.units.distance(meters)
    }

    func away(_ place: Place) -> String { away(center.distance(to: place.coordinate)) }

    func look(at pack: Pack) {
        change(to: pack)
        move(.go(here ?? pack.info.start.coordinate, zoom: 14.5))
    }

    private func change(to pack: Pack) {
        guard pack.id != area?.id else { return }
        area = pack
        settings.area = pack.id
        if !query.isEmpty { search() }
    }

    /// A map was added, replaced or deleted.
    private func mapsChanged() {
        let old = area
        area = old.flatMap { library.pack($0.id) } ?? library.packs.first
        if let area, area.id != old?.id { look(at: area) }
        if !query.isEmpty { search() }
    }

    /// The person moved the map.
    func mapMoved(to c: Coordinate) {
        follows = false
        if screen == .home, query.isEmpty, let pack = library.pack(at: c) { change(to: pack) }
    }

    func goToMyLocation() {
        if guide != nil {
            follows = true
            isOverview = false
            ride(after: 0.4)
            return
        }
        location.start()
        if location.isDenied {
            say("Location is off for Wayfinder", button: "Settings") { if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) } }
        } else if let c = location.coordinate {
            let pack = library.pack(at: c)
            if let pack { change(to: pack) } else { say("You’re outside the offline maps") }
            // Closer, there's nothing to see without a map
            move(.go(c, zoom: pack == nil ? 8 : 15.5))
        } else { knowsWhereToLook = false }
    }

    // MARK: The map

    private var looksAt: (center: Coordinate, zoom: Double)?

    /// Whether the map is so close, at a place without a detailed map, that there's nothing left to see.
    var isOffMaps: Bool { guide == nil && looksAt.map { $0.zoom >= 8 && library.pack(at: $0.center) == nil } ?? false }

    /// The map came to rest.
    func mapStopped(at c: Coordinate, zoom: Double) { if guide == nil { looksAt = (c, zoom) } }

    func openMaps() {
        opensMaps = true
        showsSettings = true
    }

    private(set) var camera = CameraMove(id: 0, kind: .none, animated: false)
    /// How much of the map the panel covers at the bottom.
    var covered: CGFloat = 0

    func move(_ kind: CameraMove.Kind) { camera = CameraMove(id: camera.id + 1, kind: kind, animated: true) }

    var marks: [MapMark] {
        var out: [MapMark] = []
        switch screen {
        case .home where !query.isEmpty:
            for (i, hit) in shown.prefix(25).enumerated().reversed() { out.append(MapMark(hit.place, icon: "pin-\(i + 1)", order: 100 - i)) }
        case .home, .layers:
            if settings.showsSaved { out = store.saved.all.map { MapMark($0.place, icon: "saved", name: $0.place.title) } }
        case .place(let p), .review(let p), .edit(let p): out = [MapMark(p, icon: "target")]
        case .directions(let p), .navigation(let p):
            out = [MapMark(p, icon: "target")]
            if let trip {
                if guide == nil, let first = trip.path.points.first { out.append(MapMark(.point(first), icon: "start", isPin: false)) }
                for step in trip.steps { for s in [step.stops.first, step.stops.last].compactMap({ $0 }) { out.append(MapMark(.point(s.coordinate, name: s.name), icon: "stop", name: s.name, isPin: false)) } }
            }
        }
        return out
    }

    var lines: [MapLine] {
        guard let trip, screen.place != nil else { return [] }
        switch screen {
        case .directions, .navigation: return MapLine.lines(of: trip, from: guide?.progress.at ?? 0)
        default: return []
        }
    }

    func tapped(_ place: Place) {
        switch screen {
        case .home, .place, .layers: open(place)
        default: break
        }
    }

    /// The place behind something on the map.
    func place(osm: String?, name: String?, near c: Coordinate) -> Place? {
        if let osm, let known = store.saved.places[osm]?.place { return known }
        if let osm { for pack in library.packs { if let p = pack.places.place(osm) { return p } } }
        guard let name, !name.isEmpty, let pack = library.pack(at: c) else { return nil }
        return pack.places.search(name, from: c).first { $0.place.name == name && $0.distance < 5000 }?.place
    }

    func dropPin(at c: Coordinate) {
        guard guide == nil, let pack = library.pack(at: c) else { return }
        change(to: pack)
        var p = Place.point(c)
        if let street = pack.places.near(c) { p.street = street.name; p.city = street.city }
        open(p)
    }

    // MARK: Going from screen to screen

    func open(_ place: Place) {
        if let pack = library.pack(at: place.coordinate) { change(to: pack) }
        if case .place = screen { stack[stack.count - 1] = .place(place) } else { stack.append(.place(place)) }
        if size != .middle { size = .middle }
        move(.go(place.coordinate, zoom: nil))
    }

    func openLayers() {
        guard screen != .layers else { return }
        stack.append(.layers)
        size = .middle
    }

    func review(_ place: Place) {
        stack.append(.review(place))
        size = .middle
    }

    func edit(_ place: Place) {
        stack.append(.edit(place))
        size = .large
    }

    func back() {
        guard stack.count > 1 else { return }
        if case .navigation = screen { stopGuiding() }
        let was = stack.removeLast()
        switch screen {
        case .home:
            size = query.isEmpty ? .low : .middle
            if was != .layers { query.isEmpty ? move(.go(was.place?.coordinate ?? center, zoom: nil)) : showResults() }
        case .place(let p):
            size = .middle
            move(.go(p.coordinate, zoom: nil))
        default: size = .middle
        }
    }

    func goHome() {
        if guide != nil { stopGuiding() }
        query = ""
        stack = [.home]
        size = .low
    }

    // MARK: A line at the bottom of the panel

    func say(_ text: String, button: String = "", _ action: (() -> Void)? = nil) {
        notice = Notice(text: text, button: button)
        undo = action
        noticeEnds?.cancel()
        noticeEnds = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            if !Task.isCancelled { self?.notice = nil }
        }
    }

    func noticeTapped() {
        let action = undo
        notice = nil
        action?()
    }

    // MARK: Search

    var query = "" { didSet { if query != oldValue { search() } } }
    private(set) var hits: [Hit] = []
    private(set) var isSearching = false
    var openOnly = false { didSet { if openOnly != oldValue { showResults() } } }
    private var searching: Task<Void, Never>?

    /// The results, with the filter.
    var shown: [Hit] {
        openOnly ? hits.filter { $0.place.openingHours?.isOpen(at: Date(), in: zone) == true } : hits
    }

    private func search() {
        searching?.cancel()
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let area else { hits = []; openOnly = false; isSearching = false; return }
        isSearching = true
        let origin = center, places = area.places, zone = zone
        searching = Task {
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled else { return }
            let found = await Task.detached(priority: .userInitiated) { places.search(text, from: origin, zone: zone, guess: Guesser.kinds) }.value
            guard !Task.isCancelled else { return }
            hits = found
            isSearching = false
            showResults()
        }
    }

    private func showResults() {
        guard screen == .home, !shown.isEmpty else { return }
        // The first few: one far away shouldn't zoom the map out
        let first = shown.prefix(8), near = first.filter { $0.distance < max(1500, (first.first?.distance ?? 0) * 3) }
        move(.show((near.isEmpty ? Array(first) : Array(near)).map(\.place.coordinate), maxZoom: 16))
    }

    func search(for text: String) {
        query = text
        size = .middle
    }

    // MARK: Saved places

    func toggleSaved(_ place: Place) {
        if store.saved.list(of: place.id) != nil { choosesList = true; return }
        store.saved.save(place)
        say("Saved to " + (store.saved.list(of: place.id)?.name ?? ""), button: "Change") { [weak self] in self?.choosesList = true }
    }

    func save(_ place: Place, to list: SavedList) {
        store.saved.save(place, to: list)
        say("Saved to " + list.name)
    }

    func unsave(_ place: Place) {
        guard let old = store.saved.places[place.id] else { return }
        store.saved.remove(place.id)
        say("Removed", button: "Undo") { [weak self] in self?.store.saved.put(back: old) }
    }

    // MARK: Directions

    enum Way: Equatable {
        case looking
        case found([Trip])
        case failed(DirectionsProblem)
    }

    private(set) var ways: [TravelMode: Way] = [:]
    /// Which of the departures.
    var departure = 0 { didSet { if departure != oldValue { showTrip() } } }
    /// Where directions start. Nil for the person's location.
    private(set) var origin: Place?
    private var finding: [TravelMode: Task<Void, Never>] = [:]

    var start: Place {
        if let origin { return origin }
        if let here { return .point(here, name: "your location") }
        return .point(center, name: area?.info.start.name ?? "")
    }

    /// The way on screen.
    var trip: Trip? {
        if let guide { return guide.trip }
        guard case .found(let all)? = ways[settings.mode] else { return nil }
        return all.indices.contains(departure) ? all[departure] : all.first
    }

    func directions(to place: Place) {
        stack.append(.directions(place))
        size = .middle
        findWays()
    }

    func startFrom(_ place: Place?) {
        origin = place
        if case .directions = screen { findWays() } else if let place { say("Directions start at " + place.title, button: "Undo") { [weak self] in self?.origin = nil } }
    }

    func choose(_ mode: TravelMode) {
        guard mode != settings.mode else { return }
        settings.mode = mode
        departure = 0
        showTrip()
    }

    func choose(_ options: RouteOptions) {
        guard options != settings.options else { return }
        settings.options = options
        if guide != nil { newRoute() } else { findWays(only: settings.mode) }
    }

    private func findWays(only: TravelMode? = nil) {
        guard let place = screen.place, let area else { return }
        departure = 0
        for mode in only.map({ [$0] }) ?? TravelMode.allCases {
            finding[mode]?.cancel()
            ways[mode] = .looking
            let question = DirectionsEngine.Question(from: start.coordinate, to: place.coordinate, name: place.title, mode: mode, options: settings.options, miles: settings.miles)
            finding[mode] = Task {
                let way = await answer(question, in: area)
                guard !Task.isCancelled else { return }
                ways[mode] = way
                if mode == settings.mode { showTrip() }
            }
        }
    }

    private func answer(_ question: DirectionsEngine.Question, in area: Pack) async -> Way {
        do { return .found(try await engine.trips(question, in: area)) } catch let problem as DirectionsProblem { return .failed(problem) } catch { return .failed(.broken("\(error)")) }
    }

    private func showTrip() {
        guard case .directions = screen, let trip else { return }
        move(.show(trip.path.points, maxZoom: 17))
    }

    // MARK: On the way

    private(set) var guide: Guide?
    /// Goes along the route on its own, when the person isn't at its start.
    private(set) var isPreview = false
    /// The map turns and moves with the person.
    private(set) var follows = false
    private(set) var isOverview = false
    /// Meters per second.
    private(set) var speed = 0.0
    private var preview: Task<Void, Never>?
    private var lastAt = 0.0
    private var isAskingAgain = false

    /// Whether the way on screen starts where the person is.
    var startsHere: Bool {
        guard let trip, let here, let first = trip.path.points.first else { return false }
        return here.distance(to: first) < 150
    }

    func startGuiding() {
        guard let trip, let place = screen.place else { return }
        isPreview = !startsHere
        guide = Guide(trip, units: settings.units)
        stack.append(.navigation(place))
        size = .small
        follows = true
        isOverview = false
        speed = 0
        lastAt = 0
        UIApplication.shared.isIdleTimerDisabled = true
        if isPreview {
            location.isPreview = true
            runPreview()
        } else { location.setNavigating(true) }
        ride(after: 0.8)
        voice.say(guide?.opening ?? "")
    }

    private func stopGuiding() {
        preview?.cancel()
        preview = nil
        guide = nil
        follows = false
        isOverview = false
        location.isPreview = false
        location.setNavigating(false)
        voice.stop()
        UIApplication.shared.isIdleTimerDisabled = false
        findWays(only: settings.mode)
    }

    func endGuiding() { back() }

    func skipStep() {
        guard var g = guide else { return }
        g.skip()
        guide = g
        lastAt = g.progress.at
        if isPreview { runPreview() }
        ride(after: 0.4)
    }

    func toggleOverview() {
        isOverview.toggle()
        follows = !isOverview
        if isOverview, let trip { move(.show(trip.path.points, maxZoom: 17)) } else { ride(after: 0.4) }
    }

    func toggleVoice() {
        settings.isVoiceOn.toggle()
        voice.isOn = settings.isVoiceOn
    }

    private func moved(_ fix: CLLocation) {
        let c = Coordinate(lat: fix.coordinate.latitude, lon: fix.coordinate.longitude)
        guard var g = guide else {
            if !knowsWhereToLook {
                knowsWhereToLook = true
                if stack == [.home], query.isEmpty, let pack = library.pack(at: c) { change(to: pack); move(.go(c, zoom: 15)) }
            }
            return
        }
        speed = max(0, fix.speed)
        lastAt = g.progress.at
        let text = g.update(c, accuracy: fix.horizontalAccuracy, speed: speed)
        guide = g
        if let text { voice.say(text) }
        if g.progress.hasArrived { size = .small }
        if g.needsNewRoute, !isAskingAgain { newRoute(from: c, heading: fix.course >= 0 ? fix.course : nil) }
        ride(after: 1)
    }

    private func newRoute(from c: Coordinate? = nil, heading: Double? = nil) {
        guard let g = guide, let place = screen.place, let area, g.trip.mode != .transit else { return }
        isAskingAgain = true
        let question = DirectionsEngine.Question(from: c ?? g.progress.place, to: place.coordinate, name: place.title, mode: g.trip.mode, options: settings.options,
                                                 miles: settings.miles, heading: heading ?? g.progress.heading)
        Task {
            let way = await answer(question, in: area)
            isAskingAgain = false
            guard guide != nil, case .found(let all) = way, let trip = all.first else { return }
            guide = Guide(trip, units: settings.units)
            lastAt = 0
            if isPreview { runPreview() }
            ride(after: 0.6)
            voice.say(guide?.opening ?? "")
        }
    }

    /// Points the map where the person goes.
    private func ride(after seconds: Double) {
        guard follows, let g = guide, !g.progress.hasArrived else { return }
        let p = g.progress, mode = g.trip.mode
        let isRiding = g.current?.line != nil
        // The map takes a second to get there, and by then the person is further
        let ahead = seconds >= 1 ? max(0, min(60, p.at - lastAt)) : 0
        let at = min(g.trip.path.length, p.at + ahead)
        let center: Coordinate, heading: Double
        if p.isOff, let c = location.coordinate { (center, heading) = (c, location.fix.map(\.course).flatMap { $0 >= 0 ? $0 : nil } ?? p.heading) } else { (center, heading) = (g.trip.path.point(at: at), g.trip.path.bearing(at: at, over: mode == .car ? 25 : 12)) }
        let isNear = p.toNext < (mode == .car ? 160 : 60)
        let zoom = isRiding ? 14.5 : mode == .car ? (isNear ? 17.2 : speed > 20 ? 15.6 : 16.4) : mode == .bike ? (isNear ? 17.6 : 17) : 17.8
        move(.ride(center, heading: isRiding ? 0 : heading, zoom: zoom, pitch: mode == .car ? 45 : 0, seconds: seconds))
    }

    private func runPreview() {
        preview?.cancel()
        guard let trip = guide?.trip else { return }
        // Faster than in real life, so that a look at the way doesn't take as long as going there
        let (pace, hurry): (Double, Double) = switch trip.mode {
        case .walk: (1.35, 4)
        case .bike: (4.8, 2.5)
        case .car: (11, 1.6)
        case .transit: (2, 6)
        }
        preview = Task { [weak self] in
            var at = self?.guide?.progress.at ?? 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self, let g = self.guide, !g.progress.hasArrived else { return }
                let limit = Double(g.progress.limit ?? 50) / 3.6
                let speed = trip.mode == .car ? min(limit * 0.94, g.progress.toNext < 60 ? 6 : g.progress.toNext < 140 ? 10 : 40) : pace
                at = min(trip.path.length, at + speed * hurry * (g.current?.line != nil ? 6 : 1))
                let p = trip.path.point(at: at)
                self.location.pretend(CLLocation(coordinate: CLLocationCoordinate2D(latitude: p.lat, longitude: p.lon), altitude: 0, horizontalAccuracy: 5, verticalAccuracy: 5,
                                                 course: trip.path.bearing(at: at), speed: speed, timestamp: Date()))
            }
        }
    }
}
