import CoreLocation
import Foundation
import Observation
import UIKit
import WayfinderKit

/// What the app shows and does. There is one map and one panel, and this says what is on them.
@MainActor @Observable
final class AppModel {
    enum Screen: Hashable {
        case home, layers, directions, navigation
        /// One trip by public transport, with its steps and when else it leaves.
        case trip
        case place(Place), article(Place), review(Place), edit(Place)
        /// Looking for a place for the directions, in a list or on the map.
        case choose(Spot), pickOnMap(Spot)
        /// A list of saved places, by its ID, and its name and color. Without an ID it's a new one.
        case list(String), editList(String?)
        /// A trail, the ones under the person's finger, and those of a file that they opened.
        case trail(Trail), trails([Trail]), addTrails([Trail], file: String)
        /// A line of public transport with the way that is shown, and those under the person's finger.
        case line(TransitLine, way: Int), lines([TransitLine])
        /// Adding a place that the map doesn't have: where it is, what it is, and what the person knows about it.
        case addPin, addType, addPlace

        var isAdding: Bool { self == .addPin || self == .addType || self == .addPlace }

        /// The trails that are on the map with it.
        var trails: [Trail] {
            switch self {
            case .trail(let t): [t]
            case .trails(let all), .addTrails(let all, _): all
            default: []
            }
        }

        var place: Place? {
            switch self {
            case .place(let p), .article(let p), .review(let p), .edit(let p): p
            default: nil
            }
        }

        /// The sizes that the panel can have.
        var sizes: [Size] {
            switch self {
            case .home: [.bar, .middle, .large]
            case .pickOnMap, .addPin: [.button]
            case .choose, .addTrails, .addType, .addPlace: [.middle, .large]
            default: [.small, .middle, .large]
            }
        }
    }

    /// Where the directions lead from, through or to.
    enum End: Hashable {
        case here
        case place(Place)
    }

    /// What the person is about to choose for the directions.
    enum Spot: Hashable {
        case from, to, newStop
        /// Its place among the ends.
        case stop(Int)

        var isStop: Bool { self != .from && self != .to }
    }

    /// How much of an iPhone's screen the panel takes. The bar only has the search field.
    enum Size: CaseIterable { case bar, small, button, middle, large }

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
    private let notices: Notices
    private let live: LiveTrip
    let engine = DirectionsEngine()

    private(set) var stack: [Screen] = [.home]
    var screen: Screen { stack.last ?? .home }
    var size = Size.bar { didSet { if case .place = screen { placeSize = size } } }
    /// How large the panel was with a place, for when the person comes back to it.
    private var placeSize = Size.small
    /// Where the map starts without any offline map.
    private static let world = CameraMove.Kind.go(Coordinate(lat: 46, lon: 10), zoom: 3)
    /// Whether the panel says how to get the first map.
    var offersFirstMap: Bool { library.packs.isEmpty && screen == .home && query.isEmpty && size != .bar }
    /// The search bar, or what a new person sees: how to get a map.
    private var restingSize: Size { library.packs.isEmpty ? .middle : .bar }
    /// How high the directions are above the fold: everything up to the button that starts them.
    var headHeight: CGFloat = 420 { didSet { if abs(headHeight - oldValue) > 4, size == .middle { showTrip() } } }
    /// How high a place's card is: everything up to its buttons. The rest of the page comes when it's pulled up.
    private(set) var cardHeight: CGFloat = 180
    /// The place that its card shouldn't cover, until the person moves the map.
    private var uncovered: Coordinate?
    var showsSettings = false
    /// Settings opens at the page with the maps.
    var opensMaps = false
    /// The saved place or trail whose name and list the person is changing.
    var editsSaved: SavedItem?
    private(set) var notice: Notice?
    private var noticeEnds: Task<Void, Never>?
    private var undo: (() -> Void)?

    init(support: URL = .applicationSupportDirectory.appending(path: "Wayfinder"), defaults: UserDefaults = .standard, location: LocationService = LocationService(),
         maps: URL? = Downloads.address, osm: OpenStreetMap = OpenStreetMap(), syncPlace: ((URL) -> SyncStore.Backend)? = nil) {
        library = Library(added: support.appending(path: "Maps"))
        settings = Settings(defaults)
        downloads = Downloads(library: library, settings: settings, folder: support.appending(path: "Downloads"), list: maps)
        store = SavedStore(file: support.appending(path: "saved.json"))
        sync = SyncStore(store: store, folder: support.appending(path: "Sync"), defaults: defaults, place: syncPlace ?? { .chosen(folder: $0, defaults: defaults) })
        community = Community(file: support.appending(path: "community.json"), osm: osm)
        self.location = location
        voice.isOn = settings.isVoiceOn
        notices = Notices(isLive: location.isLive)
        live = LiveTrip(isLive: location.isLive)
        area = library.pack(settings.area) ?? library.packs.first
        size = restingSize
        library.changed = { [weak self] in self?.mapsChanged() }
        // Now it's known which maps the way needs
        downloads.listed = { [weak self] in if self?.screen == .directions { self?.findWays() } }
        location.onFix = { [weak self] in self?.moved($0) }
        // Without any map, the world
        camera = CameraMove(id: 0, kind: area.map { .go($0.info.start.coordinate, zoom: 14.5) } ?? Self.world, animated: false)
        community.forgetAdditions(on: library.packs)
    }

    // MARK: Where the person is and looks

    /// The offline map that search and directions use: the one the person looks at.
    private(set) var area: Pack?
    private var knowsWhereToLook = false

    var zone: TimeZone { area.flatMap { TimeZone(identifier: $0.info.timezone) } ?? .current }
    /// The person's own position, if it's in the area.
    var here: Coordinate? { location.coordinate.flatMap { c in area?.info.contains(c) == true ? c : nil } }
    /// The person's own position, if a downloaded map has it. Directions can start there, whatever the person looks at.
    var located: Coordinate? { location.coordinate.flatMap { hasMap(at: $0) ? $0 : nil } }
    /// Where the person moved the map to, in the area.
    private var looked: Coordinate?
    /// What search puts first is near here: the person, or what they look at when that's another area. Without an
    /// offline map and the person's position there is no such place. Never show a distance from it.
    var origin: Coordinate? { here ?? looked ?? area?.info.start.coordinate ?? location.coordinate }
    var center: Coordinate { origin ?? Coordinate(lat: 0, lon: 0) }

    /// Whether an offline map covers a point. Search also finds towns that none covers.
    func hasMap(at c: Coordinate) -> Bool { library.pack(at: c) != nil }

    /// Without an offline map there are only borders and large cities to see, so the map stays far away.
    private func zoom(at c: Coordinate) -> Double? { hasMap(at: c) ? nil : 6 }

    /// How far a place is from the person: "10 min walk", or the distance when that's a long walk. Nil when it isn't
    /// known where the person is, or not yet how long the walk takes.
    func away(_ place: Place) -> String? {
        guard let here = location.coordinate else { return nil }
        let meters = here.distance(to: place.coordinate)
        guard isWalk(to: place, from: here) else { return settings.units.distance(meters) }
        // Hills, rivers and railways can make a walk twice as long as the straight line, so nothing shows until it's known
        guard let walk = walks[place.id] else { return nil }
        guard let seconds = walk, seconds <= 45 * 60 else { return settings.units.distance(meters) }
        return "\(max(1, Int((seconds / 60).rounded()))) min walk"
    }

    /// The seconds that the walks from the person to the places on screen take, by the places' IDs. Nil where there is no way.
    private var walks: [String: TimeInterval?] = [:]
    /// Where the person was then, and what they prefer on the way.
    @ObservationIgnored private var walksFrom: (at: Coordinate, options: RouteOptions)?
    @ObservationIgnored private var walkTargets: [Place] = []
    @ObservationIgnored private var walking: Task<Void, Never>?

    /// Nobody walks farther than this in 45 minutes.
    private func isWalk(to place: Place, from here: Coordinate) -> Bool {
        here.distance(to: place.coordinate) <= 3600 && library.pack(at: here)?.info.contains(place.coordinate) == true
    }

    /// Works out how long the walks to the places on screen take.
    func findWalks(to places: [Place]) {
        walkTargets = places
        walking?.cancel()
        guard let here = location.coordinate, let pack = library.pack(at: here) else { return }
        let options = settings.options, isOld = walksFrom.map { $0.at.distance(to: here) > 50 || $0.options != options } ?? true
        let wanted = places.filter { isWalk(to: $0, from: here) && (isOld || walks[$0.id] == nil) }
        guard !wanted.isEmpty else { return }
        walking = Task {
            let found = try? await engine.walks(from: here, to: wanted.map(\.coordinate), options: options, in: pack)
            guard !Task.isCancelled else { return }
            // Without an answer, the places show their distance
            let times = found?.count == wanted.count ? found ?? [] : [TimeInterval?](repeating: nil, count: wanted.count)
            var all = isOld ? [:] : walks
            for (place, time) in zip(wanted, times) { all.updateValue(time, forKey: place.id) }
            walksFrom = (here, options)
            walks = all
        }
    }

    func look(at pack: Pack) {
        change(to: pack)
        move(.go(here ?? pack.info.start.coordinate, zoom: 14.5))
    }

    private func change(to pack: Pack) {
        guard pack.id != area?.id else { return }
        area = pack
        looked = nil
        settings.area = pack.id
        if !query.isEmpty { search() }
    }

    /// A map was added, replaced or deleted.
    private func mapsChanged() {
        let same = area.flatMap { library.pack($0.id) }
        area = same
        community.forgetAdditions(on: library.packs)
        // A new timetable has other numbers for its lines
        stack.removeAll { screen in
            switch screen {
            case .line(let line, _): line.map != nil
            case .lines(let lines): lines.contains { $0.map != nil }
            default: false
            }
        }
        if case .place(let p) = screen, let pack = library.pack(at: p.coordinate) {
            // The map of the place on screen has arrived
            if pack.id != same?.id { open(p) }
        } else if same == nil, let first = library.packs.first { look(at: first) } else if library.packs.isEmpty { move(Self.world) } else if screen == .home, query.isEmpty, let c = looksAt?.center, let pack = library.pack(at: c), pack.id != same?.id {
            // The map of the area on screen has arrived
            change(to: pack)
            looked = c
        }
        if same == nil, screen == .home, query.isEmpty { size = restingSize }
        if !query.isEmpty { search() }
        walksFrom = nil
        findWalks(to: walkTargets)
        // The map that the way needed may be there now
        if screen == .directions { findWays() }
    }

    /// The person moved the map.
    func mapMoved(to c: Coordinate) {
        follows = false
        uncovered = nil
        if case .pickOnMap = screen { picked = c }
        if screen == .addPin { picked = c }
        if screen == .home, query.isEmpty, let pack = library.pack(at: c) { change(to: pack) }
        if area?.info.contains(c) == true { looked = c }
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
            if let pack { change(to: pack) }
            // Closer, there's nothing to see without a map. The app offers it there
            move(.go(c, zoom: pack == nil ? 8 : 15.5))
        } else {
            knowsWhereToLook = false
            waitsForLocation = true
        }
    }

    /// Whether the map goes to the person as soon as it's known where they are.
    private var waitsForLocation = false

    // MARK: The map

    private var looksAt: (center: Coordinate, zoom: Double)?

    /// The middle of the map, when it's so close, at a place without a detailed map, that there's nothing left to see.
    /// The zoom that the map reports can be a little below the one it was given.
    var areaWithoutMap: Coordinate? {
        guard guide == nil, let (center, zoom) = looksAt, zoom > 7.9, library.pack(at: center) == nil else { return nil }
        return center
    }

    /// The map came to rest. Where it needs a map that isn't there, the app offers it.
    func mapStopped(at c: Coordinate, zoom: Double) {
        guard guide == nil else { return }
        looksAt = (c, zoom)
        if areaWithoutMap != nil { Task { await downloads.loadIfNeeded() } }
    }

    func openMaps() {
        opensMaps = true
        showsSettings = true
    }

    private(set) var camera = CameraMove(id: 0, kind: .none, animated: false)
    /// Where the panel at the bottom starts on the screen.
    var panelTop: CGFloat = .infinity

    func move(_ kind: CameraMove.Kind) { camera = CameraMove(id: camera.id + 1, kind: kind, animated: true) }

    var marks: [MapMark] {
        var out: [MapMark] = []
        switch screen {
        case .home where !query.isEmpty:
            let found = asksForTrails ? trailHits.map(\.trail.place) : shown.map(\.place)
            for (i, place) in found.prefix(25).enumerated().reversed() { out.append(MapMark(place, icon: "pin-\(i + 1)", order: 100 - i)) }
        case .home, .layers:
            let added = additions()
            // The same array again, so that the map sees without a look at each place that nothing changed
            return added.isEmpty ? savedMarks : added + savedMarks
        case .list(let id), .editList(let id?): out = store.saved.lists.first { $0.id == id }.map(marks(of:)) ?? []
        case .editList: break
        case .place(let p), .article(let p), .review(let p), .edit(let p):
            out = additions(besides: p) + [store.saved.list(of: p.id).map { MapMark(p, icon: "saved-" + $0.pin.rawValue, name: store.saved.title(of: p)) } ?? MapMark(p, icon: "target")]
        case .addPin: out = additions()
        case .addType, .addPlace: out = additions() + (draft.map { [MapMark(.point($0.at), icon: "target")] } ?? [])
        case .trails, .lines: break
        case .line(let line, let way):
            guard line.ways.indices.contains(way) else { break }
            let stops = line.ways[way].stops
            // Where there is no room for all names, the ends' come first
            for (i, s) in stops.enumerated() { out.append(MapMark(.point(s.coordinate, name: s.name), icon: "line-stop", name: s.name, isPin: false, order: i == 0 || i == stops.count - 1 ? 1 : 0)) }
        case .trail(let t): out = marks(of: t)
        case .addTrails(let all, _): out = all.flatMap(marks(of:))
        case .navigation where guide?.trip.isTrail == true:
            if let path = guide?.trip.path, let first = path.points.first, let last = path.points.last {
                if first.distance(to: last) > 100 { out.append(MapMark(.point(first), icon: "start", isPin: false)) }
                out.append(MapMark(.point(last), icon: "target", order: 1))
            }
        case .directions, .trip, .navigation, .choose, .pickOnMap:
            for (i, end) in ends.enumerated().reversed() where i > 0 {
                guard let p = place(of: end) else { continue }
                out.append(MapMark(p, icon: i == ends.count - 1 ? "target" : "pin-\(i)", order: i == ends.count - 1 ? 1 : 100 - i))
            }
            if let trip {
                if guide == nil, let first = trip.path.points.first { out.append(MapMark(.point(first), icon: "start", isPin: false)) }
                // The person's arrow would cover the name of the stop where they wait, and the banner has it
                let here: Coordinate? = if case .wait(let ride) = guide?.moment(at: clock) { ride.stops.first?.coordinate } else { nil }
                // Where there is no room for all names, the first ones stay
                var named: [Journey.Stop] = []
                for s in trip.steps.flatMap({ [$0.stops.first, $0.stops.last].compactMap { $0 } }) {
                    // Where someone changes, both stops often have the same name
                    let hasName = named.contains { $0.name == s.name && $0.coordinate.distance(to: s.coordinate) < 200 }
                    out.append(MapMark(.point(s.coordinate, name: s.name), icon: "stop", name: hasName || s.coordinate == here ? "" : s.name, isPin: false))
                    named.append(s)
                }
                for s in guide?.current?.stops.dropFirst().dropLast() ?? [] { out.append(MapMark(.point(s.coordinate, name: s.name), icon: "between", name: s.name, isPin: false)) }
            }
        }
        return out
    }

    /// The places that the person added. They look like the map's own, because its next update has them.
    private func additions(besides place: Place? = nil) -> [MapMark] {
        let open = place.flatMap { community.addition(of: $0)?.id }
        return community.additions.filter { $0.id != open }.map { MapMark($0.place, icon: "poi-" + $0.place.kindID, name: $0.place.name, isPin: false) }
    }

    /// The marks of all lists on the map. Sorting a few thousand places takes too long for each change on screen, such as a step of
    /// the panel, so they stay until something about them changes.
    private var savedMarks: [MapMark] {
        let saved = store.saved, shown = settings.shownLists
        if let known = knownMarks, known.saved == saved, known.shown == shown { return known.marks }
        let marks = saved.lists.filter(shown.shows).flatMap(marks(of:))
        knownMarks = (saved, shown, marks)
        return marks
    }
    @ObservationIgnored private var knownMarks: (saved: Saved, shown: ShownLists, marks: [MapMark])?

    private func marks(of list: SavedList) -> [MapMark] {
        store.saved.places(in: list).map { MapMark($0.place, icon: "saved-" + list.pin.rawValue, name: $0.title) }
            + store.saved.trails(in: list).map { MapMark($0.trail.place, icon: "saved-" + list.pin.rawValue, name: $0.title) }
    }

    /// Where a trail starts and ends, and what its file names.
    private func marks(of trail: Trail) -> [MapMark] {
        let list = store.saved.list(of: trail.id)
        var out = (trail.points ?? []).map { MapMark(.point($0.coordinate, name: $0.name), icon: "stop", name: $0.name, isPin: false) }
        if let end = trail.line.end, !trail.isLoop { out.append(MapMark(.point(end), icon: "stop", isPin: false)) }
        out.append(list.map { MapMark(trail.place, icon: "saved-" + $0.pin.rawValue, name: store.saved.title(of: trail)) } ?? MapMark(trail.place, icon: "start", isPin: false, order: 1))
        return out
    }

    /// The trails on the map besides the layers, each in the color of its list or of its kind.
    private var drawnTrails: [(trail: Trail, color: String)] {
        func inList(_ list: SavedList) -> [(trail: Trail, color: String)] { store.saved.trails(in: list).map { (trail: $0.trail, color: list.pin.hex) } }
        switch screen {
        case .home where !query.isEmpty: return asksForTrails ? trailHits.prefix(10).map { (trail: $0.trail, color: Theme.trailHex($0.trail.kind)) } : []
        case .home, .layers: return store.saved.lists.filter(settings.shownLists.shows).flatMap(inList)
        case .list(let id), .editList(let id?): return store.saved.lists.first { $0.id == id }.map(inList) ?? []
        default: return screen.trails.map { (trail: $0, color: store.saved.list(of: $0.id)?.pin.hex ?? Theme.trailHex($0.kind)) }
        }
    }

    /// Whether the way on screen is on the map.
    private var showsWay: Bool {
        switch screen {
        case .directions, .trip, .navigation, .choose, .pickOnMap: trip != nil
        default: false
        }
    }

    /// Whether the map has nothing on it that isn't about the way. Along a trail, water and views are.
    var isPlain: Bool { showsWay && trip?.isTrail == false }

    /// Whether the map has one line in front of all others.
    var isFaded: Bool { if case .line = screen { true } else { false } }

    var lines: [MapLine] {
        if case .line(let line, let way) = screen { return line.path(of: way).map { MapLine(points: $0, color: Theme.lineHex(line.line), isDotted: false) } }
        guard showsWay, let trip else { return drawnTrails.flatMap { t in t.trail.line.parts.map { MapLine(points: $0.points, color: t.color, isDotted: false) } } }
        return MapLine.lines(of: trip, from: guide.map { Self.near($0.progress.at) } ?? 0, isPlanning: guide == nil)
    }

    /// The part of the way that gets shorter with each step of the person. It's apart from `lines`, because the map takes in a whole
    /// line anew when one point of it changes, and a long drive has thousands.
    var nearLines: [MapLine] {
        guard showsWay, let trip, let p = guide?.progress else { return [] }
        var out = MapLine.lines(of: trip, from: p.at, to: Self.near(p.at), isPlanning: false)
        // The way back to a trail
        if p.isOff, let back = p.back, let c = location.coordinate { out.append(MapLine(points: [c, back], color: Theme.inkHex, isDotted: true)) }
        return out
    }

    /// Where the near part of the way ends, in meters from its start: at the next whole kilometer.
    private static func near(_ at: Double) -> Double { (floor(at / 1000) + 1) * 1000 }

    func tapped(_ place: Place) {
        switch screen {
        case .line(let line, _):
            // A station or a stop of the line
            if let stop = line.ways.flatMap(\.stops).first(where: { Place.point($0.coordinate).id == place.id }) { open(stop, isOnMap: true) } else { open(place, isOnMap: true) }
        case .home, .place, .layers, .list, .trail, .trails, .lines:
            if let trail = knownTrail(place.id) { if screen != .trail(trail) { open(trail) } } else { open(place, isOnMap: true) }
        default: break
        }
    }

    /// A trail by its ID, from the saved ones or the offline maps.
    func trail(_ id: String) -> Trail? { store.saved.trails[id]?.trail ?? TrailSearch(library.packs.compactMap(\.trails)).trail(id) }

    private func knownTrail(_ id: String) -> Trail? {
        store.saved.trails[id]?.trail ?? trailHits.first { $0.id == id }?.trail ?? screen.trails.first { $0.id == id }
    }

    /// The person tapped where there is no place: maybe on a trail.
    func tapped(at c: Coordinate, within meters: Double, zoom: Double) {
        switch screen {
        case .home, .place, .layers, .list, .trail, .trails, .line, .lines: break
        default: return
        }
        let drawn = drawnTrails.map(\.trail), overlays = settings.overlays, maps = TrailSearch(library.packs.compactMap(\.trails)), before = screen
        Task {
            let found = await Self.off { Self.trails(at: c, within: meters, zoom: zoom, drawn: drawn, overlays: overlays, maps: maps) }
            guard let first = found.first, screen == before else { return }
            if found.count == 1 { if screen != .trail(first) { open(first) } } else {
                if case .trails = screen { stack[stack.count - 1] = .trails(found) } else { stack.append(.trails(found)) }
                size = .middle
            }
        }
    }

    /// Only the trails that the map shows at a zoom count: those that it draws, and those of the layers that are on.
    nonisolated private static func trails(at c: Coordinate, within meters: Double, zoom: Double, drawn: [Trail], overlays: Set<Overlay>, maps: TrailSearch) -> [Trail] {
        var out = drawn.filter { ($0.line.nearest(to: c)?.off ?? .infinity) <= meters }
        guard overlays.contains(.hiking) || overlays.contains(.cycling), zoom >= 9 else { return out }
        let filter = TrailFilter(isBike: overlays.contains(.hiking) ? overlays.contains(.cycling) ? nil : false : true)
        for trail in maps.trails(at: c, within: meters, filter) where !out.contains(where: { $0.id == trail.id }) {
            // As in pipeline/tiles/process.lua
            let from: Double = switch trail.kind { case .hiking: [9, 9, 10, 12][max(1, min(4, trail.rank ?? 4)) - 1]; case .biking: 9; case .mountainBiking: 11 }
            if zoom >= from { out.append(trail) }
        }
        return out
    }

    /// The place behind something on the map.
    func place(drawn: DrawnPlace) -> Place? {
        if let id = drawn.id {
            if let known = store.saved.places[id]?.place { return known }
            for pack in library.packs { if let p = pack.places.place(id) { return p } }
        }
        return library.pack(at: drawn.coordinate)?.places.place(drawn: drawn)
    }

    /// The name of the place that a review is about. A review from the person's account only has the place's ID.
    func name(of review: Review) -> String {
        if !review.placeName.isEmpty { return review.placeName }
        return store.saved.places[review.place]?.place.title ?? library.packs.lazy.compactMap { $0.places.place(review.place)?.title }.first ?? "A place without a map here"
    }

    func dropPin(at c: Coordinate) {
        guard guide == nil, let pack = library.pack(at: c) else { return }
        if case .pickOnMap = screen { return }
        if screen.isAdding { return }
        change(to: pack)
        open(point(at: c, in: pack), isOnMap: true)
    }

    private func point(at c: Coordinate, in pack: Pack, isNamed: Bool = false) -> Place {
        let street = pack.places.near(c)
        var p = Place.point(c, name: isNamed ? street?.name ?? "" : "")
        if let street { p.street = isNamed ? "" : street.name; p.city = street.city }
        return p
    }

    // MARK: Going from screen to screen

    /// Opens a place's card.
    /// - Parameter isOnMap: whether the person tapped it on the map, which then only moves if the card would cover it.
    func open(_ place: Place, isOnMap: Bool = false) {
        if let pack = library.pack(at: place.coordinate) {
            change(to: pack)
            // The next search is for something in this town or around this address, which can be far from where its map starts
            if place.kind.group == "place" { looked = place.coordinate }
        }
        if case .place = screen { stack[stack.count - 1] = .place(place) } else { stack.append(.place(place)) }
        if size != .small { size = .small }
        if isOnMap { uncovered = place.coordinate } else { move(.go(place.coordinate, zoom: zoom(at: place.coordinate))) }
    }

    /// The card of the place on screen is there, or has changed. Only now it's clear what it covers.
    func showed(card height: CGFloat) {
        cardHeight = height
        if case .place(let p) = screen, p.coordinate == uncovered { move(.uncover(p.coordinate)) }
    }

    /// A trail's page. A stage's comes on top of the long trail's.
    func open(_ trail: Trail, onTop: Bool = false) {
        if let pack = trail.line.start.flatMap({ library.pack(at: $0) }) { change(to: pack) }
        if case .trail = screen, !onTop { stack[stack.count - 1] = .trail(trail) } else { stack.append(.trail(trail)) }
        if size != .middle { size = .middle }
        show([trail])
    }

    private func show(_ trails: [Trail]) {
        let points = trails.flatMap { $0.line.parts.flatMap(\.points) }
        if !points.isEmpty { move(.show(points, maxZoom: 16)) }
    }

    // MARK: Lines

    var railways: RailwaySearch { RailwaySearch(library.packs.compactMap(\.railways)) }

    /// The buses at a stop, or the boats at a ferry stop.
    func buses(at place: Place) async -> [TransitLine] {
        let modes = ["bus_stop": "bus", "ferry_stop": "ferry"]
        guard let mode = modes[place.kindID], let pack = library.pack(at: place.coordinate), let timetable = pack.timetable else { return [] }
        let c = place.coordinate, id = pack.id, name = place.name
        return await Self.off {
            timetable.lines(near: c, within: mode == "ferry" ? timetable.reach(ofFerryStop: c, named: name) : 40).filter { $0.line.mode == mode }.map { $0.from(map: id) }
        }
    }

    /// The person tapped lines on the map: those of the railways by their IDs, and buses and boats by the texts with their
    /// numbers. Where no map knows them, it may have been for a trail.
    func tapped(lines ids: [String], buses: [String], boats: [String], at c: Coordinate, within meters: Double, zoom: Double) {
        switch screen {
        case .home, .place, .layers, .list, .trail, .trails, .line, .lines: break
        default: return
        }
        let railways = railways, pack = library.pack(at: c), before = screen, id = pack?.id ?? "", timetable = pack?.timetable, now = Date(), zone = zone
        Task {
            let found = await Self.off {
                var seen: Set<String> = []
                let rails = ids.filter { seen.insert($0).inserted }.compactMap(railways.line).map { railways.current($0, in: timetable, near: c, at: now, in: zone)?.from(map: id) ?? $0 }
                // On a bridge with a bus line, the finger is on the bus and not on the boats below. A boat's next stop can be across a lagoon
                let (mode, texts, reach) = buses.isEmpty ? ("ferry", boats, 5000.0) : ("bus", buses, 400)
                guard rails.isEmpty, !texts.isEmpty else { return rails }
                let near = (timetable?.lines(near: c, within: reach) ?? []).filter { $0.line.mode == mode }, known = Set(near.map(\.line.ref))
                let refs = texts.reduce(into: Set<String>()) { $0.formUnion(TransitLine.refs(in: $1, among: known)) }
                return near.filter { refs.contains($0.line.ref) }.compactMap { $0.line.key.flatMap { timetable?.line($0) }?.from(map: id) }
            }
            guard screen == before else { return }
            guard let first = found.first else { tapped(at: c, within: meters, zoom: zoom); return }
            if found.count == 1 { if case .line(let line, _) = screen, line.id == first.id { return } else { open(first, at: c) } } else {
                if case .lines = screen { stack[stack.count - 1] = .lines(found) } else { stack.append(.lines(found)) }
                size = .middle
            }
        }
    }

    /// Opens a line's page.
    /// - Parameter c: where the person found it, for the way that stops there.
    func open(_ line: TransitLine, to end: String? = nil, at c: Coordinate? = nil) {
        let way = line.way(to: end, at: c)
        if case .line = screen { stack[stack.count - 1] = .line(line, way: way) } else { stack.append(.line(line, way: way)) }
        size = .middle
        show(line, way)
    }

    /// Opens the page of a line that leaves from a stop.
    func open(_ next: Timetable.Next, from c: Coordinate) {
        let railways = railways, pack = library.pack(at: c), before = screen, id = pack?.id ?? "", timetable = pack?.timetable, now = Date(), zone = zone
        Task {
            let found = await Self.off {
                guard let rail = next.railway.flatMap(railways.line) else { return next.line.key.flatMap { timetable?.line($0) }?.from(map: id) }
                return railways.current(rail, in: timetable, near: c, at: now, in: zone)?.from(map: id) ?? rail
            }
            if let found, screen == before { open(found, to: next.headsign, at: c) }
        }
    }

    /// Opens the page of a line from its sign at a stop. A bus that was found there has only the way through this stop.
    func open(sign line: TransitLine, from c: Coordinate) {
        guard let pack = line.map.flatMap(library.pack) ?? library.pack(at: c), let timetable = pack.timetable else { return open(line, at: c) }
        let railways = railways, before = screen, id = pack.id, now = Date(), zone = zone
        Task {
            let found = await Self.off {
                // A boat's sign is from the timetable, and the map has its other lines and its color
                let isBoat = line.line.key != nil && line.line.mode == "ferry"
                let rail = isBoat ? railways.lines(at: c, place: "", within: 150, boats: true).first { $0.line.ref.caseInsensitiveCompare(line.line.ref) == .orderedSame } : line
                return (rail.flatMap { railways.current($0, in: timetable, near: c, at: now, in: zone) } ?? line.line.key.flatMap(timetable.line))?.from(map: id)
            }
            if screen == before {
                var found = found ?? line
                found.line.color = line.line.color
                open(found, to: line.line.key == nil ? nil : line.ways.first?.to, at: c)
            }
        }
    }

    /// Shows another of a line's ways.
    func show(way: Int) {
        guard case .line(let line, _) = screen else { return }
        stack[stack.count - 1] = .line(line, way: way)
        show(line, way)
    }

    private func show(_ line: TransitLine, _ way: Int) {
        let points = line.ways.indices.contains(way) ? line.ways[way].stops.map(\.coordinate) : line.track.flatMap { $0 }
        if !points.isEmpty { move(.show(points, maxZoom: 15)) }
    }

    /// Opens the page of a line's stop.
    func open(_ stop: TransitLine.Stop, isOnMap: Bool = false) {
        let places = library.pack(at: stop.coordinate)?.places
        open(stop.place.flatMap { id in library.packs.lazy.compactMap { $0.places.place(id) }.first } ?? places?.stop(near: stop.coordinate, within: 120) ?? .point(stop.coordinate, name: stop.name), isOnMap: isOnMap)
    }

    func openLayers() {
        guard screen != .layers else { return }
        stack.append(.layers)
        size = .middle
    }

    // MARK: Articles

    var articles: ArticleSearch { ArticleSearch(library.packs) }

    /// Where the person is in an article: its language, the part at the top, and how much of that is above the screen.
    struct Reading {
        var language: String?
        var translates = false
        var part: Int?
        var past: CGFloat = 0
    }

    /// By the places' IDs, for when the person comes back from a link.
    @ObservationIgnored var reading: [String: Reading] = [:]

    func read(_ place: Place, translates: Bool = false) {
        reading[place.id] = Reading(translates: translates)
        stack.append(.article(place))
        size = .large
    }

    /// Opens the place that an entry in Wikidata is about.
    func openLinked(_ id: String) {
        if let place = articles.place(id) { open(place) }
    }

    /// The place whose article led here.
    var cameFrom: Place? {
        guard stack.count > 1, case .article(let place) = stack[stack.count - 2] else { return nil }
        return place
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
        stopFinding()
        // The map stays as it is when a place closes
        let wasPlace = if case .place = was { true } else { false }
        switch screen {
        case .home:
            size = query.isEmpty ? restingSize : .middle
            switch was {
            // To the lists, which are below the search field
            case .list, .editList: size = .large; return
            case .place: return
            // The map stays where the trail was
            case .trail, .trails, .addTrails, .line, .lines: if query.isEmpty { return }
            default: break
            }
            if was != .layers {
                if !query.isEmpty { showResults() } else if let origin { move(.go(origin, zoom: nil)) }
            }
        case .directions, .trip:
            size = .middle
            showTrip()
        case .place(let p):
            if let pack = library.pack(at: p.coordinate) { change(to: pack) }
            size = placeSize
            uncovered = p.coordinate
        case .article(let p):
            if let pack = library.pack(at: p.coordinate) { change(to: pack) }
            size = .large
            move(.uncover(p.coordinate))
        case .choose: size = .large
        case .addType, .addPlace:
            size = .large
            if let draft { move(.go(draft.at, zoom: nil)) }
        case .addPin:
            size = .button
            if let picked { move(.go(picked, zoom: nil)) }
        case .trail, .trails:
            size = .middle
            if !wasPlace { show(screen.trails) }
        case .line(let line, let way):
            size = .middle
            if !wasPlace { show(line, way) }
        case .list(let id):
            size = .middle
            if !wasPlace { show(listWithID: id) }
        default: size = .middle
        }
    }

    // MARK: Adding a place

    /// What the person is adding.
    struct Draft { var at: Coordinate; var type: PlaceType?; var values: [String: String] = [:] }

    var draft: Draft?

    /// Whether the person can add a place here. Its map has to be there, or nobody could see what it already has.
    func canAdd(at c: Coordinate?) -> Bool { Community.canFix && c.map(hasMap) == true }

    /// Whether the map is so far away that the pin could be on the wrong house.
    var isTooFarToAdd: Bool { looksAt.map { $0.zoom < 16 } ?? false }

    /// What the person searched for and didn't find, when it can be a place's name. "Forno Nuovo" can, and "bakery" can't.
    var missingName: String {
        let asked = PlaceIndex.read(query)
        guard !asked.rest.isEmpty, asked.traits.isEmpty, !asked.openNow else { return "" }
        let isThere = hits.contains { hit in
            let name = Words.split(hit.place.name)
            return asked.words.allSatisfy(name.contains)
        }
        return isThere ? "" : query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func addPlace(at c: Coordinate, name: String = "") {
        draft = Draft(at: c, values: name.isEmpty ? [:] : ["name": name])
        placePin()
    }

    /// Puts the pin on the place, at first or again.
    func placePin() {
        guard let draft else { return }
        picked = draft.at
        stack.append(.addPin)
        size = .button
        move(.go(draft.at, zoom: 18))
    }

    func changeType() {
        stack.append(.addType)
        size = .large
    }

    /// The pin is where it belongs.
    func pinPlaced() {
        guard screen == .addPin, let picked else { return }
        draft?.at = picked
        toForm(or: .addType)
    }

    func choose(_ type: PlaceType) {
        draft?.type = type
        toForm(or: .addPlace)
    }

    /// Back to the form that is already open, or on to the next step.
    private func toForm(or next: Screen) {
        if let form = stack.firstIndex(of: .addPlace) { stack.removeSubrange((form + 1)...) } else { stack.append(next) }
        size = .large
        if let draft { move(.go(draft.at, zoom: nil)) }
    }

    /// The point of the new place, with its street and town.
    var draftPoint: Place? { draft.flatMap { d in library.pack(at: d.at).map { point(at: d.at, in: $0) } } }

    /// What the person is adding may be on the map already, or among what they added before.
    func twins(of draft: Draft) async -> [Place] {
        guard let type = draft.type, let places = library.pack(at: draft.at)?.places else { return [] }
        let name = type.asks.contains("name") ? draft.values["name"] ?? "" : "", at = draft.at, kind = type.kindID
        let own = community.additions.map(\.place).filter { $0.kindID == kind && $0.coordinate.distance(to: at) <= 60 }
        return own + (await Self.off { places.twins(ofKind: kind, named: name, near: at) })
    }

    /// Sends the new place, or keeps it until there's a connection, and opens its page.
    /// - Returns: why OpenStreetMap doesn't want it, or nil.
    func sendDraft() async -> String? {
        guard let draft, let type = draft.type else { return nil }
        let point = draftPoint, new = NewPlace(type, at: draft.at, values: draft.values, street: point?.street ?? "", city: point?.city ?? "")
        let result = await community.add(new)
        if case .refused(let why) = result { return why }
        // The person may have gone on meanwhile
        if screen == .addPlace {
            stack.removeAll(where: \.isAdding)
            // The pin that the person dropped there
            if screen.place?.kindID == "point" { stack.removeLast() }
            self.draft = nil
            open(community.additions.first { $0.id == new.id }?.place ?? new.place)
        }
        if !query.isEmpty { search() }
        say(result == .waiting ? "Saved, sends when online" : "Added to OpenStreetMap")
        return nil
    }

    /// Forgets a new place that waits to be sent.
    func withdraw(_ new: NewPlace) {
        guard community.withdraw(new) else { say("It’s already on its way"); return }
        back()
        if !query.isEmpty { search() }
        say("It won’t be added")
    }

    func goHome() {
        if guide != nil { stopGuiding() }
        query = ""
        stack = [.home]
        stopFinding()
        size = restingSize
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
    private(set) var trailHits: [TrailHit] = []
    /// Whether the search is for trails, such as "hikes", and not for a place.
    private(set) var asksForTrails = false
    /// What the person wants of trails: what they typed says it first, and then the buttons.
    var trailFilter = TrailFilter() { didSet { if trailFilter != oldValue, asksForTrails, !isReading { search(keepsFilter: true) } } }
    /// Whether the filter is changing to what the person typed.
    private var isReading = false
    var hasTrails: Bool { library.packs.contains { $0.trails != nil } }
    private(set) var isSearching = false
    var openOnly = false { didSet { if openOnly != oldValue { showResults() } } }
    private var searching: Task<Void, Never>?
    /// Whether another letter may follow. A search that the person tapped is whole.
    private var isTyping = true

    /// The results, with the filter.
    var shown: [Hit] {
        openOnly ? hits.filter { $0.place.openingHours?.isOpen(at: Date(), in: zone) == true } : hits
    }

    /// Opens a result, and remembers the search that found it.
    func openResult(_ place: Place) {
        if !Category.all.contains(where: { $0.label == query }) { settings.recents.add(search: query) }
        open(place)
    }

    /// Opens a trail that search found, and remembers the search.
    func openResult(_ trail: Trail) {
        if query != Self.allTrails { settings.recents.add(search: query) }
        open(trail)
    }

    /// The search that lists the trails around here.
    static let allTrails = "Trails"

    private func search(keepsFilter: Bool = false) {
        searching?.cancel()
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { hits = []; trailHits = []; asksForTrails = false; openOnly = false; isSearching = false; return }
        isSearching = true
        let question = TrailQuestion(text), trails = TrailSearch(library.packs.compactMap(\.trails)), asks = question.isAbout && !trails.isEmpty
        if !keepsFilter {
            isReading = true
            trailFilter = asks ? TrailFilter(isBike: question.isBike, onlyLoops: question.onlyLoops) : TrailFilter()
            isReading = false
        }
        let filter = trailFilter, own = store.saved.trails(matching: question.words.joined(separator: " ")).map(\.trail).filter(filter.allows)
        let origin = origin, zone = zone, places = MapSearch(library.packs.map(\.places)), maps = library.packs.map(\.info), waits = isTyping
        searching = Task {
            async let foundTrails = Self.off { Self.trails(question, filter, in: trails, own: own, places: places, from: origin) }
            let found: [Hit] = asks ? [] : await Self.off {
                guard let origin else { return Towns.world?.add(to: [], asked: text, reading: PlaceIndex.read(text), from: nil, outside: maps) ?? [] }
                let found = places.search(text, from: origin, zone: zone, guess: Guesser.kinds)
                if Task.isCancelled { return [] }
                return Towns.world?.add(to: found, asked: text, reading: places.read(text, from: origin), from: origin, outside: maps) ?? found
            }
            let foundNow = await foundTrails
            guard !Task.isCancelled else { return }
            asksForTrails = asks
            trailHits = foundNow
            hits = asks ? [] : withOwnNames(found, asked: text)
            findWalks(to: hits.map(\.place))
            isSearching = false
            // The list keeps up with each letter. The map would only stutter, so it waits for a pause.
            if waits { try? await Task.sleep(for: .milliseconds(400)) }
            if !Task.isCancelled { showResults() }
        }
    }

    /// Searches off the main thread. Unlike in a detached task, a search for what's no longer in the field stops.
    @concurrent static func off<Found: Sendable>(_ work: @Sendable () -> Found) async -> Found { work() }

    /// The person's own trails first. A question for trails gets those with the words in their name, and those around a
    /// town that the words name. Any other search gets the few trails that are called like that.
    nonisolated private static func trails(_ question: TrailQuestion, _ filter: TrailFilter, in maps: TrailSearch, own: [Trail], places: MapSearch, from origin: Coordinate?) -> [TrailHit] {
        let origin = origin ?? own.first?.line.start
        guard let origin else { return [] }
        var out = own.map { TrailHit(trail: $0, distance: $0.line.nearest(to: origin)?.off ?? 0) }
        func add(_ more: [TrailHit]) { for hit in more where !out.contains(where: { $0.id == hit.id }) { out.append(hit) } }
        if question.isAbout, question.words.isEmpty { add(maps.trails(near: origin, filter)) } else {
            add(maps.search(question.words, from: origin, filter, limit: question.isAbout ? 40 : 3))
            if question.isAbout, let town = places.search(question.words.joined(separator: " "), from: origin, limit: 5).first(where: { $0.place.kind.group == "place" })?.place {
                add(maps.trails(near: town.coordinate, filter, limit: 20).filter { $0.distance < 15_000 })
            }
        }
        return question.isAbout ? out : Array(out.prefix(3))
    }

    /// Whether the trails come before the places: when the search is for them, or when it's how one begins or its number.
    var showsTrailsFirst: Bool {
        guard !asksForTrails, let trail = trailHits.first?.trail else { return true }
        let asked = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return hits.isEmpty || trail.ref?.caseInsensitiveCompare(asked) == .orderedSame || (asked.count > 3 && title(of: trail).range(of: asked, options: [.caseInsensitive, .diacriticInsensitive, .anchored]) != nil)
    }

    /// Adds what the person added to OpenStreetMap around here and the maps don't have yet, by how far it is, and the places that
    /// they gave a name like this. Those come first, but one far away only when that's its whole name.
    private func withOwnNames(_ hits: [Hit], asked text: String, onMaps: Bool = false) -> [Hit] {
        var hits = hits
        for new in community.additions where new.isCalled(text) {
            let hit = Hit(place: new.place, distance: origin?.distance(to: new.place.coordinate) ?? 0, why: "")
            if hit.distance < 50000, !hits.contains(where: { $0.id == hit.id }) { hits.insert(hit, at: hits.firstIndex { $0.distance > hit.distance } ?? hits.endIndex) }
        }
        let known = store.saved.renamed(matching: text).filter { !onMaps || hasMap(at: $0.place.coordinate) }
        guard !known.isEmpty else { return hits }
        let ids = Set(known.map(\.id)), asked = Words.split(text)
        var first: [Hit] = [], last: [Hit] = []
        for saved in known {
            let hit = Hit(place: saved.place, distance: origin?.distance(to: saved.place.coordinate) ?? 0, why: "")
            if hit.distance < 50000 || Words.split(saved.title) == asked { first.append(hit) } else { last.append(hit) }
        }
        return first + hits.filter { !ids.contains($0.id) } + last
    }

    private func showResults() {
        if screen == .home, asksForTrails, !trailHits.isEmpty {
            // The first few, and only what is around here of one that crosses the country
            let few = trailHits.prefix(5), reach = (few.map(\.distance).max() ?? 0) + 20_000
            let points = few.flatMap { $0.trail.line.parts.flatMap(\.points) }, here = origin.map { c in points.filter { c.distance(to: $0) < reach } } ?? points
            move(.show(here.isEmpty ? points : here, maxZoom: 16))
            return
        }
        guard screen == .home, !shown.isEmpty else { return }
        // The first few: one far away shouldn't zoom the map out
        if let one = shown.first, one.distance > 50000 || !hasMap(at: one.place.coordinate) { move(.go(one.place.coordinate, zoom: zoom(at: one.place.coordinate) ?? 13)); return }
        let first = shown.prefix(8), near = first.filter { $0.distance < max(1500, (first.first?.distance ?? 0) * 3) }
        move(.show((near.isEmpty ? Array(first) : Array(near)).map(\.place.coordinate), maxZoom: 16))
    }

    func search(for text: String) {
        isTyping = false
        query = text
        isTyping = true
        size = .middle
    }

    // MARK: Saved places

    func toggleSaved(_ place: Place) {
        if store.saved.list(of: place.id) != nil { editsSaved = .place(place); return }
        store.saved.save(place)
        saySaved(.place(place))
    }

    func toggleSaved(_ trail: Trail) {
        if store.saved.list(of: trail.id) != nil { editsSaved = .trail(trail); return }
        store.saved.save(trail)
        saySaved(.trail(trail))
    }

    private func saySaved(_ item: SavedItem) {
        say("Saved to " + (store.saved.list(of: item.id)?.name ?? ""), button: "Change") { [weak self] in self?.editsSaved = item }
    }

    /// Puts a place or a trail into a list, whether it's saved already or not.
    func save(_ item: SavedItem, to list: SavedList) {
        if store.saved.list(of: item.id) != nil { store.saved.move(item.id, to: list); return }
        switch item {
        case .place(let p): store.saved.save(p, to: list)
        case .trail(let t): store.saved.save(t, to: list)
        }
    }

    /// What the person calls a place, or its name on the map.
    func title(of place: Place) -> String { store.saved.title(of: place) }
    func title(of trail: Trail) -> String { store.saved.title(of: trail) }

    func unsave(_ ids: [String]) {
        let old = ids.compactMap { store.saved.places[$0] }, oldTrails = ids.compactMap { store.saved.trails[$0] }
        guard !old.isEmpty || !oldTrails.isEmpty else { return }
        var saved = store.saved
        for id in ids { saved.remove(id) }
        store.saved = saved
        say(old.count + oldTrails.count == 1 ? "Removed" : "Removed " + Saved.count(places: old.count, trails: oldTrails.count), button: "Undo") { [weak self] in
            guard let self else { return }
            var saved = store.saved
            for place in old { saved.put(back: place) }
            for trail in oldTrails { saved.put(back: trail) }
            store.saved = saved
        }
    }

    func move(_ ids: [String], to list: SavedList) {
        var saved = store.saved
        for id in ids { saved.move(id, to: list) }
        store.saved = saved
        let trails = ids.count(where: { saved.trails[$0] != nil })
        say("Moved " + Saved.count(places: ids.count - trails, trails: trails) + " to " + list.name)
    }

    // MARK: Files with trails

    /// Shows the trails of a GPX file that the person opened or shared with the app. They save them from there.
    func open(file url: URL) async {
        let isOpen = url.startAccessingSecurityScopedResource(), name = url.deletingPathExtension().lastPathComponent
        let read = await Self.off { () -> GPX? in
            defer { if isOpen { url.stopAccessingSecurityScopedResource() } }
            guard let data = try? Data(contentsOf: url) else { return nil }
            return try? GPX(data, name: name)
        }
        // The system copies what another app shares into the app's folder, and leaves it there
        if url.deletingLastPathComponent().lastPathComponent == "Inbox" { try? FileManager.default.removeItem(at: url) }
        showsSettings = false
        editsSaved = nil
        guard let read else { say("There’s no trail in this file"); return }
        goHome()
        if read.trails.isEmpty { save(read.places); return }
        if read.trails.count == 1, let known = store.saved.trails[read.trails[0].id] {
            open(known.trail)
            say("You already have this trail, in " + (store.saved.list(of: known.id)?.name ?? ""))
            return
        }
        stack.append(.addTrails(read.trails, file: url.lastPathComponent))
        size = .middle
        show(read.trails)
    }

    /// A file can also have only points, such as huts.
    private func save(_ places: [Place]) {
        var saved = store.saved
        let new = places.filter { saved.places[$0.id] == nil }
        for place in new { saved.save(place) }
        store.saved = saved
        guard let first = new.first else { say("You already have the places in this file"); return }
        move(.show(new.map(\.coordinate), maxZoom: 16))
        say("Saved \(Saved.count(places: new.count, trails: 0)) to " + (saved.list(of: first.id)?.name ?? ""), button: "Undo") { [weak self] in
            guard let self else { return }
            var saved = store.saved
            for place in new { saved.remove(place.id) }
            store.saved = saved
        }
    }

    /// Saves the trails of a file, as the person named them.
    func add(_ trails: [Trail], to list: SavedList) {
        guard let first = trails.first else { return }
        var saved = store.saved
        for trail in trails { saved.save(trail, to: list) }
        store.saved = saved
        stack = [.home]
        if trails.count == 1 { open(first) } else { open(list) }
        say("Saved to " + list.name)
    }

    // MARK: Lists

    func open(_ list: SavedList) {
        stack.append(.list(list.id))
        size = .middle
        show(listWithID: list.id)
    }

    private func show(listWithID id: String) {
        guard let list = store.saved.lists.first(where: { $0.id == id }) else { return }
        let points = store.saved.places(in: list).map(\.place.coordinate) + store.saved.trails(in: list).flatMap { $0.trail.line.parts.flatMap(\.points) }
        if !points.isEmpty { move(.show(points, maxZoom: 16)) }
    }

    /// Changes a list's name and color, or makes a new list.
    func edit(_ list: SavedList?) {
        stack.append(.editList(list?.id))
        size = .middle
    }

    /// The new list, or the one that already has this name.
    @discardableResult
    func addList(named name: String, color: PinColor, isShown: Bool = true) -> SavedList? {
        var saved = store.saved
        let count = saved.lists.count
        guard let list = saved.add(listNamed: name) else { return nil }
        if saved.lists.count > count {
            saved.color(list, color)
            // Shown as the switch said, but without showing the lists that are hidden
            if !isShown || !settings.shownLists.isOn { settings.shownLists.show(list, isShown, of: saved.lists) }
        }
        store.saved = saved
        return list
    }

    /// Deletes a list, with its places unless they go to another one.
    func delete(_ list: SavedList, movingPlacesTo other: SavedList?) {
        store.saved.remove(list, movingPlacesTo: other)
        settings.shownLists.forget(list)
        stack = [.home]
        size = .large
        // Its pins go from the map when the other list is hidden
        if let other, !settings.shownLists.shows(other) { say("Everything in it is now in \(other.name), which is hidden on the map") } else { say("Deleted " + list.name) }
    }

    // MARK: Directions

    enum Way: Equatable {
        case looking
        case found([Trip])
        case failed(DirectionsProblem)
        /// The best way needs maps that aren't on this device. There may be trips that do without them.
        case needs([Catalog.Map], without: [Trip])
        /// It leads from or to where the person is, and that isn't known.
        case noLocation
    }

    private(set) var ways: [TravelMode: Way] = [:]
    /// Which of the departures.
    private(set) var departure = 0
    /// When the person wants to leave by public transport. Nil for now.
    private(set) var leaving: Date?
    /// Where the way starts, the stops, and where it ends. Without an end, the person is about to choose it.
    private(set) var ends: [End] = [.here]
    private var finding: [TravelMode: Task<Void, Never>] = [:]
    static let mostStops = 8

    var destination: Place? { ends.last.flatMap(place) }

    /// Nothing for the person's location while it isn't known, or when no map has it.
    func place(of end: End) -> Place? {
        if case .place(let p) = end { return p }
        return located.map { .point($0, name: "Your location") }
    }

    /// The places on the way that no downloaded map has.
    var unmapped: [Place] { ends.compactMap(place).filter { !hasMap(at: $0.coordinate) } }

    /// The last day of the timetables at some places, the first one to end, when it's before a time.
    func endedTimetable(at places: [Place], before time: Date) -> String? {
        places.compactMap { library.pack(at: $0.coordinate)?.timetable }.filter { $0.isPast(time) }.compactMap(\.last).min()
    }

    /// What the person would change with the end at an index.
    func spot(at i: Int) -> Spot { i == 0 ? .from : i == ends.count - 1 ? .to : .stop(i) }

    /// The way on screen.
    var trip: Trip? {
        if let guide { return guide.trip }
        guard case .found(let all)? = ways[settings.mode] else { return nil }
        return all.indices.contains(departure) ? all[departure] : all.first
    }

    func directions(to place: Place) {
        settings.recents.add(place: place)
        ends = [.here, .place(place)]
        leaving = nil
        stack.append(.directions)
        size = .middle
        findWays()
    }

    func directions(from place: Place) {
        settings.recents.add(place: place)
        ends = [.place(place)]
        leaving = nil
        if let pack = library.pack(at: place.coordinate) { Task { await engine.prepare(pack) } }
        choose(.to)
    }

    // MARK: Links from other apps

    @ObservationIgnored private var readingLink: Task<Void, Never>?

    /// Opens what another app asks the default navigation app for.
    func open(_ link: MapLink) {
        readingLink?.cancel()
        showsSettings = false
        editsSaved = nil
        guard guide == nil else {
            say("Stop these directions and open the link?", button: "Open") { [weak self] in
                self?.goHome()
                self?.open(link)
            }
            return
        }
        goHome()
        guard !link.texts.isEmpty, let origin else { show(link); return }
        let maps = MapSearch(library.packs.map(\.places))
        readingLink = Task {
            let found = await Self.off { link.texts.reduce(into: [String: Place]()) { $0[$1] = maps.place(at: $1, from: origin) } }
            // The person may have gone on
            if !Task.isCancelled, stack == [.home], query.isEmpty, guide == nil { show(link, knowing: found) }
        }
    }

    /// - Parameter known: the places at the link's addresses, where that's clear.
    private func show(_ link: MapLink, knowing known: [String: Place] = [:]) {
        func place(_ point: MapLink.Point) -> Place? {
            switch point {
            case .at(let c, let name): self.place(at: c, name: name)
            case .text(let text): known[text]
            }
        }
        let end: MapLink.Point = switch link { case .place(let p), .directions(_, _, let p): p }
        guard let goal = place(end) else {
            // It may be one of several places, so the person chooses
            if case .text(let text) = end { search(for: text) }
            return
        }
        open(goal)
        guard case .directions(let from, let stops, _) = link else { return }
        // Without a start, directions can't say which maps the trip needs, but the place's page offers the one of the place
        let start = from.flatMap(place).map(End.place)
        guard hasMap(at: goal.coordinate) || !library.packs.isEmpty && (start != nil || located != nil) else { return }
        directions(to: goal)
        let between = stops.compactMap(place).map(End.place).prefix(Self.mostStops)
        change(to: [start ?? .here] + Array(between) + [.place(goal)])
        if (from != nil && start == nil) || between.count < stops.count { say("The link’s start or a stop is missing here. Add it yourself.") }
    }

    /// A position from a link, with the street it's on.
    private func place(at c: Coordinate, name: String) -> Place {
        var place = library.pack(at: c).map { point(at: c, in: $0) } ?? .point(c)
        if !name.isEmpty { place.name = name }
        return place
    }

    // MARK: The ends and the stops of the way

    func choose(_ spot: Spot) {
        spotQuery = ""
        stack.append(.choose(spot))
        size = .large
    }

    func set(_ spot: Spot, to end: End) {
        if case .place(let p) = end { settings.recents.add(place: p) }
        var all = ends
        switch spot {
        case .to where all.count == 1: all.append(end)
        case .newStop: all.insert(end, at: max(1, all.count - 1))
        case .from, .to, .stop:
            let i = if case .stop(let n) = spot { n } else { spot == .from ? 0 : all.count - 1 }
            guard all.indices.contains(i) else { return }
            // From here to here is nowhere, so the other end moves
            if all.count == 2, all[1 - i] == end { all[1 - i] = all[i] }
            all[i] = end
        }
        while case .choose = screen { stack.removeLast() }
        while case .pickOnMap = screen { stack.removeLast() }
        while case .choose = screen { stack.removeLast() }
        if screen != .directions { stack.append(.directions) }
        size = .middle
        change(to: all)
    }

    func removeEnd(at i: Int) {
        guard ends.count > 2, ends.indices.contains(i) else { return }
        var all = ends
        all.remove(at: i)
        change(to: all)
    }

    func moveEnd(from i: Int, to j: Int) {
        guard i != j, ends.indices.contains(i), ends.indices.contains(j) else { return }
        var all = ends
        all.insert(all.remove(at: i), at: j)
        change(to: all)
    }

    func swapEnds() { change(to: ends.reversed()) }

    private func change(to all: [End]) {
        guard all != ends || ways.isEmpty else { return }
        ends = all
        findWays()
    }

    /// The point in the middle of the map, while the person moves the map to choose one.
    private(set) var picked: Coordinate?

    var pickedPlace: Place? { picked.flatMap { c in library.pack(at: c).map { point(at: c, in: $0, isNamed: true) } } }

    func pickOnMap(_ spot: Spot) {
        let old: Coordinate? = switch spot {
        case .from: ends.first.flatMap(place)?.coordinate
        case .to: destination?.coordinate
        case .stop(let i): place(of: ends[min(i, ends.count - 1)])?.coordinate
        case .newStop: trip.map { $0.path.point(at: $0.path.length / 2) }
        }
        let c = old ?? center
        picked = c
        stack.append(.pickOnMap(spot))
        size = .button
        move(.go(c, zoom: 16))
    }

    /// The search for an end or a stop.
    var spotQuery = "" { didSet { if spotQuery != oldValue { searchSpot() } } }
    private(set) var spotHits: [Hit] = []
    private(set) var isSearchingSpot = false
    private var searchingSpot: Task<Void, Never>?

    private func searchSpot() {
        searchingSpot?.cancel()
        let text = spotQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard case .choose(let spot) = screen, !text.isEmpty, !library.packs.isEmpty else { spotHits = []; isSearchingSpot = false; return }
        isSearchingSpot = true
        let origin = center, zone = zone, all = MapSearch(library.packs.map(\.places)), maps = library.packs.map(\.info)
        let way = spot.isStop ? trip?.path : nil
        searchingSpot = Task {
            let found = await Self.off {
                if let way { return all.search(text, along: way, zone: zone, guess: Guesser.kinds) }
                let found = all.search(text, from: origin, zone: zone, guess: Guesser.kinds)
                // A town without a map can't be on the way, but it can be where the way leads once its map is there
                if Task.isCancelled || spot.isStop { return found }
                return Towns.world?.add(to: found, asked: text, reading: all.read(text, from: origin), from: origin, outside: maps) ?? found
            }
            guard !Task.isCancelled else { return }
            spotHits = withOwnNames(found, asked: text, onMaps: spot.isStop)
            findWalks(to: spotHits.map(\.place))
            isSearchingSpot = false
        }
    }

    /// The last places and the saved ones that the way doesn't have. A stop has to be on a map.
    var knownPlaces: [Place] {
        var seen = Set(ends.compactMap { place(of: $0)?.id })
        let needsMap = if case .choose(let spot) = screen { spot.isStop } else { true }
        return (settings.recents.places + store.saved.all.map(\.place)).filter { (!needsMap || hasMap(at: $0.coordinate)) && seen.insert($0.id).inserted }.prefix(20).map { $0 }
    }

    /// "Café, 90 m from your route" for a stop, and how far it is for an end.
    func offRoute(_ place: Place) -> String {
        guard case .choose(let spot) = screen, spot.isStop, let path = trip?.path, let off = path.nearest(to: place.coordinate)?.off else { return away(place) ?? "" }
        return off < 30 ? "on your route" : settings.units.distance(off) + " from your route"
    }

    func choose(_ mode: TravelMode) {
        guard mode != settings.mode else { return }
        settings.mode = mode
        departure = 0
        showTrip()
        // The engine is still busy with others
        if ways[mode] == .looking { look(for: TravelMode.allCases.filter { ways[$0] == .looking }) }
    }

    func choose(_ options: RouteOptions) {
        guard options != settings.options else { return }
        settings.options = options
        if guide != nil { newRoute() } else { findWays(only: settings.mode) }
    }

    func choose(departure i: Int) {
        guard i != departure else { return }
        departure = i
        showTrip()
    }

    /// Opens one of the trips by public transport.
    func open(departure i: Int) {
        // Two quick taps would open it twice
        guard screen == .directions else { return }
        departure = i
        stack.append(.trip)
        size = .middle
        showTrip()
    }

    /// Looks for public transport from a time on, or from now on.
    func leave(at time: Date?) {
        guard time != leaving else { return }
        leaving = time
        findWays(only: .transit)
    }

    /// Looks again each time that the first departure on screen has left. Returns once other ways are on screen.
    func keepDeparturesNew() async {
        while !Task.isCancelled, case .found(let trips)? = ways[.transit], let first = trips.compactMap(\.leave).min() {
            // Walks are timed to the second and searched to the minute, so it may have been a little in the past already
            if first.addingTimeInterval(60) < Date(), screen == .directions || screen == .trip { await renewDepartures() }
            try? await Task.sleep(for: .seconds(20))
        }
    }

    /// Replaces the departures on screen with the ones from now on. The chosen one stays while it's among them.
    private func renewDepartures() async {
        guard ends.count > 1, let start = place(of: ends[0]), let question = question(from: start.coordinate, after: 0, mode: .transit) else { return }
        let old = ways[.transit], way = await answer(question)
        guard !Task.isCancelled, ways[.transit] == old, case .found(let trips) = way else { return }
        let chosen = settings.mode == .transit ? trip : nil
        let same = trips.firstIndex { $0.leave == chosen?.leave && $0.arrive == chosen?.arrive } ?? chosen.flatMap { old in trips.indices.filter { trips[$0].takesTheSameLines(as: old) }.min { trips[$0].leave ?? .distantPast < trips[$1].leave ?? .distantPast } }
        // The trip that the person looks at doesn't turn into another one
        if screen == .trip, same == nil { return }
        departure = same ?? 0
        // The first departure has left, so the time to leave has passed too
        leaving = nil
        ways[.transit] = way
        if chosen != nil, trip != chosen { showTrip() }
    }

    private func findWays(only: TravelMode? = nil) {
        guard ends.count > 1, !library.packs.isEmpty else { return }
        departure = 0
        look(for: only.map { [$0] } ?? TravelMode.allCases)
    }

    /// The engine answers one after another, so the mode on screen comes first. The bike is last, because a long ride through
    /// several maps takes the longest to find.
    private func look(for modes: [TravelMode]) {
        for mode in modes.sorted(by: { ($0 != settings.mode ? 1 : 0, $0 == .bike ? 1 : 0) < ($1 != settings.mode ? 1 : 0, $1 == .bike ? 1 : 0) }) {
            finding[mode]?.cancel()
            guard let start = place(of: ends[0]), let question = question(from: start.coordinate, after: 0, mode: mode) else {
                ways[mode] = .noLocation
                location.start()
                continue
            }
            ways[mode] = .looking
            finding[mode] = Task {
                let way = await answer(question)
                guard !Task.isCancelled else { return }
                ways[mode] = way
                if mode == settings.mode { showTrip() }
            }
        }
    }

    /// Ends the searches once the directions are closed. A long way through several maps would take the engine more than a minute.
    private func stopFinding() {
        guard !stack.contains(.directions) else { return }
        if !finding.isEmpty, guide == nil {
            let pack = origin.flatMap(library.pack(at:))
            Task { await engine.rest(keeping: pack) }
        }
        finding.values.forEach { $0.cancel() }
        finding = [:]
        ways = ways.filter { $0.value != .looking && $0.value != .noLocation }
    }

    /// - Parameter passed: how many stops the person has behind them.
    private func question(from c: Coordinate, after passed: Int, mode: TravelMode, heading: Double? = nil) -> DirectionsEngine.Question? {
        let to = ends.dropFirst().dropFirst(passed).compactMap { end in place(of: end).map { DirectionsEngine.Stop(coordinate: $0.coordinate, name: end == .here ? "your location" : title(of: $0)) } }
        guard to.count == ends.count - 1 - passed, let last = to.last else { return nil }
        // On the way, it goes on from now
        let time = guide == nil ? max(leaving ?? .distantPast, Date()) : Date()
        return DirectionsEngine.Question(from: c, to: last.coordinate, name: last.name, stops: to.dropLast(), firstStop: passed + 1, mode: mode,
                                         options: settings.options, miles: settings.miles, heading: heading, leaving: time)
    }

    private func answer(_ question: DirectionsEngine.Question) async -> Way {
        let places = [question.from] + question.stops.map(\.coordinate) + [question.to]
        do {
            try DirectionsEngine.check(question)
            let others = downloads.others, networks = downloads.otherNetworks
            let answer = try await engine.answer(question, in: library.packs, networks: library.networks, others: others.map(\.info), beyond: networks.flatMap { $0.info.regions ?? [] })
            let missing = answer.missing.reduce(into: [Catalog.Map]()) { all, id in
                let map = others.first { $0.id == id } ?? networks.first { $0.info.regions?.contains { $0.id == id } == true }
                if let map, !all.contains(map) { all.append(map) }
            }
            // The list of maps isn't there yet, or doesn't have the ones on the way
            if missing.isEmpty { return answer.trips.isEmpty ? .failed(.outside) : .found(answer.trips) }
            return .needs(downloads.needed(missing, from: places, mode: question.mode), without: answer.trips)
        } catch let problem as DirectionsProblem {
            let trains = problem == .noWay && question.mode == .transit ? downloads.trains(between: places) : []
            return trains.isEmpty ? .failed(problem) : .needs(trains, without: [])
        } catch { return .failed(.broken("\(error)")) }
    }

    /// Shows the way that does without the maps that the best one needs.
    func goWithoutMoreMaps() {
        guard case .needs(_, let trips)? = ways[settings.mode], !trips.isEmpty else { return }
        ways[settings.mode] = .found(trips)
        showTrip()
    }

    private func showTrip() {
        guard screen == .directions || screen == .trip, let trip else { return }
        move(.show(trip.path.points, maxZoom: 17))
    }

    // MARK: On the way

    private(set) var guide: Guide?
    /// What the watch hears about the trip. Nil for a preview and without a trip.
    private(set) var leading: Wrist.Leading?
    /// The last trip that ended here. After a new start of the app, the watch goes on alone with a trip that isn't this one.
    private(set) var ended: UUID?
    /// Where the trip leads.
    private var goal = ""
    /// Goes along the route on its own, when the person isn't at its start.
    private(set) var isPreview = false
    /// The map turns and moves with the person.
    private(set) var follows = false
    private(set) var isOverview = false
    /// Meters per second.
    private(set) var speed = 0.0
    /// What time it is on the way by public transport. A preview has its own.
    private(set) var clock = Date()
    private var preview: Task<Void, Never>?
    private var ticking: Task<Void, Never>?
    private var lastAt = 0.0
    private var isAskingAgain = false
    /// The stops that were behind the person when the way on screen was found.
    private var passedBefore = 0

    /// Whether the way on screen starts where the person is.
    var startsHere: Bool {
        guard let trip, let located, let first = trip.path.points.first else { return false }
        return located.distance(to: first) < 150
    }

    func startGuiding() {
        guard let trip, screen == .directions || screen == .trip else { return }
        passedBefore = 0
        lead(along: trip, to: destination.map(title) ?? "", isPreview: !startsHere)
    }

    /// What is along the trail that the person follows, with how many meters it is from the start.
    private(set) var alongTrail: [(place: Place, at: Double)] = []

    /// Whether the person is close enough to a trail to follow it. If not, the app shows a preview.
    func isNear(_ trail: Trail) -> Bool { location.coordinate.flatMap { trail.line.nearest(to: $0) }.map { $0.off < 200 } ?? false }

    /// Leads along a trail, from where the person is.
    func follow(_ trail: Trail) {
        let isNear = isNear(trail)
        guard guide == nil, let trip = trail.trip(from: isNear ? location.coordinate : nil) else { return }
        let line = TrailLine([trip.path.points])
        let places = trail.line.start.flatMap { library.pack(at: $0) }?.places.places(ofKinds: Trail.kindsOnTheWay, along: line, within: 60, apart: 200) ?? []
        alongTrail = places.map { (place: $0.place, at: $0.at) }
        lead(along: trip, to: title(of: trail), isPreview: !isNear)
    }

    /// The next thing to see or use along the trail.
    var nextOnTrail: (place: Place, meters: Double)? {
        guard let at = guide?.progress.at, let next = alongTrail.first(where: { $0.at > at + 20 }) else { return nil }
        return (next.place, next.at - at)
    }

    private func lead(along trip: Trip, to name: String, isPreview: Bool) {
        self.isPreview = isPreview
        goal = name
        guide = Guide(trip, units: settings.units)
        stack.append(.navigation)
        size = .small
        follows = true
        isOverview = false
        speed = 0
        lastAt = 0
        // A hike takes hours, and the voice says when the person leaves the trail. So the screen may turn off
        UIApplication.shared.isIdleTimerDisabled = !trip.isTrail
        clock = isPreview ? trip.leave ?? Date() : Date()
        if trip.mode == .transit, !isPreview {
            keepTime()
            notices.ask()
        }
        if isPreview {
            location.isPreview = true
            runPreview()
        } else {
            location.setNavigating(true)
            leading = Wrist.Leading(name: name)
            if let guide { live.start(glance(guide), to: name) }
        }
        ride(after: 0.8)
        voice.say(guide?.opening ?? "")
    }

    private func stopGuiding() {
        let wasTrail = guide?.trip.isTrail == true, wasTransit = guide?.trip.mode == .transit
        alongTrail = []
        preview?.cancel()
        preview = nil
        ticking?.cancel()
        ticking = nil
        guide = nil
        if let leading { ended = leading.id }
        leading = nil
        live.end()
        notices.clear()
        follows = false
        isOverview = false
        location.isPreview = false
        location.setNavigating(false)
        voice.stop()
        UIApplication.shared.isIdleTimerDisabled = false
        // The trip's page is still there, and looks for the next departures on its own
        if !wasTrail, !wasTransit { findWays(only: settings.mode) }
    }

    func endGuiding() { back() }

    func skipStep() {
        guard var g = guide else { return }
        if !isPreview { clock = Date() }
        g.skip(time: clock)
        guide = g
        prompt(g)
        lastAt = g.progress.at
        if isPreview {
            setClock()
            runPreview()
        }
        ride(after: 0.4)
    }

    /// Leaves a stop.
    func goOn() {
        guard var g = guide, let stop = g.progress.stop else { return }
        size = .small
        isOverview = false
        follows = true
        // The timetable goes on while the person is at a stop
        if g.trip.mode == .transit, !isPreview, let c = located ?? g.next.map({ _ in g.progress.place }) {
            passedBefore = stop
            newRoute(from: c)
            return
        }
        voice.say(g.goOn())
        guide = g
        showOutside(g)
        lastAt = g.progress.at
        if isPreview {
            setClock()
            runPreview()
        }
        ride(after: 0.6)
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
                let isAsked = waitsForLocation
                waitsForLocation = false
                if stack == [.home], let pack = library.pack(at: c) {
                    // Someone who is already typing gets what's near them, too
                    if pack.id != area?.id { change(to: pack) } else if !query.isEmpty { search() }
                    if query.isEmpty { move(.go(c, zoom: 15)) }
                } else if stack == [.home], query.isEmpty, isAsked { goToMyLocation() }
            }
            if ways.values.contains(.noLocation), located != nil { findWays() }
            if !walkTargets.isEmpty, walksFrom.map({ $0.at.distance(to: c) > 50 }) ?? true { findWalks(to: walkTargets) }
            return
        }
        speed = max(0, fix.speed)
        lastAt = g.progress.at
        if !isPreview { clock = Date() }
        let text = g.update(c, accuracy: fix.horizontalAccuracy, speed: speed, time: clock)
        guide = g
        if let text { voice.say(text) }
        prompt(g)
        if g.progress.hasArrived || g.progress.stop != nil { size = .small }
        if g.needsNewRoute, !isAskingAgain { newRoute(from: c, heading: fix.course >= 0 ? fix.course : nil) }
        ride(after: 1)
    }

    private func newRoute(from c: Coordinate? = nil, heading: Double? = nil) {
        guard let g = guide, !g.trip.isTrail, g.trip.mode != .transit || g.progress.stop != nil else { return }
        let passed = passedBefore + (g.trip.mode == .transit ? 0 : g.passed)
        guard let question = question(from: c ?? g.progress.place, after: passed, mode: g.trip.mode, heading: heading ?? g.progress.heading) else { return }
        isAskingAgain = true
        passedBefore = passed
        Task {
            var way = await answer(question)
            // On the way, nobody waits for a download
            if case .needs(_, let trips) = way { way = trips.isEmpty ? .failed(.outside) : .found(trips) }
            isAskingAgain = false
            guard guide != nil else { return }
            guard case .found(let all) = way, let trip = all.first else {
                if g.trip.mode == .transit { say(way == .failed(.walkingIsFaster) ? "From here, walking is faster than public transport." : "No public transport goes on from here within a week.") }
                return
            }
            let next = Guide(trip, units: settings.units)
            guide = next
            leading?.route += 1
            showOutside(next)
            lastAt = 0
            if isPreview { runPreview() }
            ride(after: 0.6)
            voice.say(guide?.opening ?? "")
        }
    }

    /// On a bus or train, nobody steers, and the whole of what's around matters more than what's ahead.
    var isNorthUp: Bool { guide?.current?.line != nil }
    /// How far down the free part of the map the person is. Below the middle, more of what's ahead is on it.
    var puckDown: Double { isNorthUp ? 0.5 : 0.72 }

    /// Points the map where the person goes. Positions after the end don't move it, but the last step there does.
    private func ride(after seconds: Double) {
        guard follows, let g = guide, !g.progress.hasArrived || seconds < 1 else { return }
        let p = g.progress, mode = g.trip.mode
        let isRiding = isNorthUp, isWaiting = if case .wait = g.moment(at: clock) { true } else { false }
        // The map takes a second to get there, and by then the person is further
        let ahead = seconds >= 1 ? max(0, min(60, p.at - lastAt)) : 0
        let at = min(g.trip.path.length, p.at + ahead)
        let center: Coordinate, heading: Double
        if p.isOff, let c = location.coordinate { (center, heading) = (c, location.fix.map(\.course).flatMap { $0 >= 0 ? $0 : nil } ?? p.heading) } else { (center, heading) = (g.trip.path.point(at: at), g.trip.path.bearing(at: at, over: mode == .car ? 25 : 12)) }
        let isNear = p.toNext < (mode == .car ? 160 : 60)
        let zoom = isWaiting ? 16 : isRiding ? 14.5 : g.trip.isTrail ? 16.3 : mode == .car ? (isNear ? 17.2 : speed > 20 ? 15.6 : 16.4) : mode == .bike ? (isNear ? 17.6 : 17) : 17.8
        move(.ride(center, heading: isRiding ? 0 : heading, zoom: zoom, pitch: mode == .car ? 45 : 0, down: puckDown, seconds: seconds))
    }

    private func runPreview() {
        preview?.cancel()
        guard let trip = guide?.trip else { return }
        guard trip.mode != .transit else { previewTimetable(of: trip); return }
        // Faster than in real life, so that a look at the way doesn't take as long as going there
        let (pace, hurry): (Double, Double) = switch trip.mode {
        case .walk, .transit: (1.35, 4)
        case .bike: (4.8, 2.5)
        case .car: (11, 1.6)
        }
        // A look at a whole trail takes three minutes at most
        let least = trip.isTrail ? trip.path.length / 180 : 0
        preview = Task { [weak self] in
            var at = self?.guide?.progress.at ?? 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self, let g = self.guide, !g.progress.hasArrived, g.progress.stop == nil else { return }
                let limit = Double(g.progress.limit ?? 50) / 3.6
                let speed = trip.mode == .car ? min(limit * 0.94, g.progress.toNext < 60 ? 6 : g.progress.toNext < 140 ? 10 : 40) : pace
                at = min(trip.path.length, at + max(least, speed * hurry))
                let p = trip.path.point(at: at)
                self.location.pretend(CLLocation(coordinate: CLLocationCoordinate2D(latitude: p.lat, longitude: p.lon), altitude: 0, horizontalAccuracy: 5, verticalAccuracy: 5,
                                                 course: trip.path.bearing(at: at), speed: speed, timestamp: Date()))
            }
        }
    }

    /// A preview by public transport follows the timetable, and its clock runs ahead.
    private func previewTimetable(of trip: Trip) {
        preview = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self, let g = self.guide, !g.progress.hasArrived, g.progress.stop == nil else { return }
                let wait: TimeInterval? = if case .wait(let ride) = g.moment(at: clock) { ride.start.timeIntervalSince(clock) } else { nil }
                clock += wait.map { max(30, $0 / 3) } ?? (g.current?.line == nil ? 10 : 20)
                let from = g.progress.at, at = max(from, trip.meters(at: clock)), p = trip.path.point(at: at)
                // As fast as the preview is, so that the guide looks far enough ahead
                location.pretend(CLLocation(coordinate: CLLocationCoordinate2D(latitude: p.lat, longitude: p.lon), altitude: 0, horizontalAccuracy: 5, verticalAccuracy: 5,
                                            course: trip.path.bearing(at: at), speed: (at - from) / 10, timestamp: Date()))
            }
        }
    }

    /// Sets a preview's clock to when the timetable has someone where the preview is. At a stop, that's shortly before the ride.
    private func setClock() {
        guard let g = guide, g.trip.mode == .transit else { return }
        let time = g.trip.time(at: g.progress.at)
        guard case .wait(let ride) = g.moment(at: .distantPast) else { clock = time; return }
        let came = g.parts.last { $0.end <= ride.start && $0.ride == nil }?.end ?? ride.start
        clock = max(came, ride.start.addingTimeInterval(-120))
    }

    /// By public transport, the phone is often in a pocket and its voice off. So the prompts also come as notifications.
    private func prompt(_ g: Guide) {
        showOutside(g)
        guard g.trip.mode == .transit, !isPreview else { return }
        let name = goal
        switch g.cue {
        case .getOn, .getOff, .offRoute: if let cue = g.cue { notices.show(Guide.Prompt(cue, in: g, to: name, zone: zone, now: clock), isQuiet: voice.isOn) }
        case .turn, .arrived, nil: break
        }
        notices.plan(g.getOffPrompts.map { (Guide.Prompt(.getOff($0.ride), in: g, to: name, zone: zone, now: clock), $0.time) })
    }

    private func glance(_ g: Guide) -> Glance { g.glance(to: goal, units: settings.units, zone: zone, now: isPreview ? clock : Date()) }

    private func showOutside(_ g: Guide) { if !isPreview { live.show(glance(g)) } }

    /// Whether the app is on screen. While it isn't, a trip by public transport has notifications, and the watch doesn't
    /// show its own on top of those.
    func setActive(_ isActive: Bool) {
        guard leading != nil, guide?.trip.mode == .transit else { return }
        if isActive { leading?.notifies = false } else { Task { if await notices.isAllowed, UIApplication.shared.applicationState != .active { leading?.notifies = true } } }
    }

    /// The trip for the watch, which then follows it on its own.
    var led: Wrist.Led? {
        guard let leading, let guide, let last = guide.trip.path.points.last else { return nil }
        let place = guide.trip.isTrail ? nil : destination
        let spot = Wrist.Spot(id: place?.id ?? "trail", name: goal, symbol: place?.kind.symbol ?? "figure.hiking", group: place?.kind.group ?? "nature", coordinate: place?.coordinate ?? last, note: "")
        return Wrist.Led(leading, spot: spot, trip: guide.trip, zone: zone.identifier, passed: guide.passed)
    }

    /// The person ended the trip on the watch.
    func end(led id: UUID) { if leading?.id == id { endGuiding() } }

    /// Keeps the minutes until a departure right, and goes on by the timetable where no position comes.
    private func keepTime() {
        ticking?.cancel()
        ticking = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                guard !Task.isCancelled, let self, var g = guide, g.trip.mode == .transit else { return }
                clock = Date()
                let before = g.progress.at, text = g.tick(clock)
                guard g.progress.at != before else { showOutside(g); continue }
                lastAt = before
                guide = g
                if let text { voice.say(text) }
                prompt(g)
                ride(after: 1)
            }
        }
    }
}
