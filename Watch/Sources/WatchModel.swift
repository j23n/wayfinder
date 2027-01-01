import CoreLocation
import Foundation
import Observation
import WatchKit

/// What the watch app shows and does: it finds places and ways with the iPhone, and follows a way alone.
@MainActor @Observable
final class WatchModel {
    enum Page: Hashable {
        case results(String)
        case ways(Wrist.Spot)
        case departures(Wrist.Spot)
    }

    /// What came of a question to the iPhone.
    enum Found<Value> {
        case looking
        case here(Value)
        case problem(Wrist.Problem)
        case noPhone
        case noPosition
    }

    /// A trip that the person follows.
    struct Going {
        var guide: Guide
        let spot: Wrist.Spot
        /// For the times by public transport, which are those of the place.
        var zone = TimeZone.current
        /// The iPhone's trip, when it started there.
        var led: UUID?
        /// Which of its routes this is.
        var route = 0
    }

    /// What the iPhone found for one way to travel. By public transport, it's the next trips.
    struct Way {
        var trips: [Trip]
        var zone = TimeZone.current
        /// The last day of a timetable that has ended.
        var ended: String?
    }

    static let modes: [TravelMode] = [.transit, .walk, .bike, .car]

    let position: Position
    private let taps = Taps()
    private let phone: Phone?
    private let ask: (Wrist.Question) async throws -> Wrist.Answer
    private let defaults: UserDefaults

    init(position: Position = Position(), defaults: UserDefaults = .standard, ask: ((Wrist.Question) async throws -> Wrist.Answer)? = nil) {
        let phone = ask == nil ? Phone() : nil
        self.phone = phone
        self.ask = ask ?? { question in
            guard let phone else { throw Phone.NotNear() }
            return try await phone.ask(question)
        }
        self.position = position
        self.defaults = defaults
        known = defaults.data(forKey: "known").flatMap { try? Wrist.read(Wrist.Known.self, from: $0) } ?? Wrist.Known()
        recents = defaults.data(forKey: "recents").flatMap { try? Wrist.read([Wrist.Spot].self, from: $0) } ?? []
    }

    func start() {
        taps.start()
        position.onFix = { [weak self] in self?.moved($0) }
        phone?.onKnown = { [weak self] in self?.known = $0 }
        phone?.onLeading = { [weak self] in self?.heard($0, ended: $1) }
        phone?.start()
    }

    /// Whether the screen is on and the app is on it.
    var isActive = false {
        didSet {
            guard isActive != oldValue else { return }
            if isActive {
                taps.clear()
                position.goOn()
                // With the wrist down, the iPhone may be out of reach although it's near
                askedAgainAt = nil
                streetsFailedAt = nil
                join()
                getStreets()
            } else if going == nil { position.stop() }
        }
    }

    var path: [Page] = []

    // MARK: Places

    /// From the iPhone. It stays here for when the iPhone isn't near.
    var known: Wrist.Known { didSet { defaults.set(try? Wrist.data(known), forKey: "known") } }
    /// Where the person went with the watch.
    private var recents: [Wrist.Spot] { didSet { defaults.set(try? Wrist.data(recents), forKey: "recents") } }

    var units: Units { Units(miles: known.miles) }

    /// The last places first, and each only once.
    var spots: [Wrist.Spot] {
        var seen: Set<String> = []
        return (recents + known.spots).filter { seen.insert($0.id).inserted }
    }

    private func remember(_ spot: Wrist.Spot) {
        var spot = spot
        spot.note = "Recent"
        recents = Array(([spot] + recents.filter { $0.id != spot.id }).prefix(5))
    }

    private(set) var results = Found<[Wrist.Spot]>.looking

    func search(_ text: String) async {
        results = .looking
        // Without a position, the iPhone looks around the place it shows
        let near = await position.find()
        do {
            let answer = try await ask(.search(text, near: near))
            guard !Task.isCancelled else { return }
            results = switch answer {
            case .spots(let all): .here(all)
            case .problem(let problem): .problem(problem)
            case .way, .departures, .streets, .led: .problem(.broken)
            }
        } catch {
            guard !Task.isCancelled else { return }
            results = (error as? Wrist.Problem).map { .problem($0) } ?? .noPhone
        }
    }

    // MARK: Ways

    private(set) var ways: [TravelMode: Found<Way>] = [:]
    /// Where those ways lead, and when the watch asked for them.
    private var lookedFor: (spot: Wrist.Spot, at: Date)?

    /// The iPhone finds one after another, and each shows as soon as it's there. The bike is last, because a long ride through
    /// several maps takes the longest to find.
    func findWays(to spot: Wrist.Spot) async {
        // The person may only come back from the departures
        if lookedFor.map({ $0.spot != spot || $0.at.timeIntervalSinceNow < -120 }) ?? true { ways = [:] }
        let open = [TravelMode.walk, .transit, .car, .bike].filter { if case .here = ways[$0] { false } else { true } }
        guard !open.isEmpty else { return }
        if ways.isEmpty { lookedFor = (spot, Date()) }
        for mode in open { ways[mode] = .looking }
        guard let here = await position.find() else {
            if !Task.isCancelled { for mode in open { ways[mode] = .noPosition } }
            return
        }
        for mode in open {
            let found = await way(to: spot, from: here, mode: mode, heading: nil)
            guard !Task.isCancelled else { return }
            ways[mode] = found
            guard case .noPhone = found else { continue }
            // The ways that are there already don't need the iPhone any more
            let missing = Self.modes.filter { if case .here = ways[$0] { false } else { true } }
            for other in missing { ways[other] = missing.count < Self.modes.count ? .problem(.broken) : .noPhone }
            return
        }
    }

    /// Looks again for public transport, for when the trips on screen have left.
    func findDepartures(to spot: Wrist.Spot) async {
        if lookedFor?.spot != spot { (ways, lookedFor) = ([:], (spot, Date())) }
        ways[.transit] = .looking
        let here = await position.find()
        let found: Found<Way> = if let here { await way(to: spot, from: here, mode: .transit, heading: nil) } else { .noPosition }
        // The person may have chosen another place meanwhile
        if lookedFor?.spot == spot { ways[.transit] = found }
    }

    private func way(to spot: Wrist.Spot, from here: Coordinate, mode: TravelMode, heading: Double?) async -> Found<Way> {
        do {
            return switch try await ask(.way(to: spot, from: here, mode: mode, heading: heading)) {
            case .way(let trip): .here(Way(trips: [trip]))
            case .departures(let next): next.trips.isEmpty ? .problem(.noWay) : .here(Way(trips: next.trips, zone: TimeZone(identifier: next.zone) ?? .current, ended: next.ended))
            case .problem(let problem): .problem(problem)
            case .spots, .streets, .led: .problem(.broken)
            }
        } catch { return (error as? Wrist.Problem).map { .problem($0) } ?? .noPhone }
    }

    // MARK: On the way

    private(set) var going: Going?
    /// The trip that waits until the person says whether they want notifications.
    private(set) var waiting: Going?
    /// The turn that fills the screen for a moment.
    private(set) var turn: Step?
    private var turnEnds: Task<Void, Never>?
    /// Off the route: the closest point on it.
    private(set) var back: Coordinate?
    private(set) var isAskingAgain = false
    private var askedAgainAt: Date?
    private var saidOff = false
    private var ticking: Task<Void, Never>?
    /// When the system shows the prompts to get off, if the app can't.
    private var planned: [Date] = []

    func go(_ trip: Trip, to spot: Wrist.Spot, zone: TimeZone = .current) async { await go(Going(guide: Guide(trip, units: units), spot: spot, zone: zone)) }

    private func go(_ next: Going) async {
        // Once. Whoever says "Not now" can still turn notifications on in the watch's settings
        if !defaults.bool(forKey: "askedForNotifications"), await taps.canAsk() { waiting = next } else { begin(next) }
    }

    func answerAboutNotifications(_ wantsThem: Bool) async {
        guard let next = waiting else { return }
        defaults.set(true, forKey: "askedForNotifications")
        if wantsThem { await taps.ask() }
        waiting = nil
        begin(next)
    }

    private func begin(_ next: Going) {
        if next.led == nil { remember(next.spot) }
        forgetOff()
        position.start()
        position.setGuiding(next.guide.trip.mode)
        going = next
        startStreets(keepsOld: false)
        if next.guide.trip.mode == .transit { keepTime() }
    }

    /// The person ends the trip. One from the iPhone ends there too.
    func end() {
        if let going, let id = going.led {
            left = id
            if !going.guide.progress.hasArrived { Task { _ = try? await ask(.end(id)) } }
        }
        stop()
    }

    private func stop() {
        going = nil
        startStreets(keepsOld: false)
        plan()
        turn = nil
        forgetOff()
        taps.clear()
        position.setGuiding(nil)
        if !isActive { position.stop() }
        path = []
    }

    func skip() {
        going?.guide.skip()
        turn = nil
        plan()
        if going?.guide.progress.hasArrived == true { position.setGuiding(nil) }
    }

    func hideTurn() { turn = nil }

    private func forgetOff() {
        back = nil
        askedAgainAt = nil
        saidOff = false
    }

    private func moved(_ fix: CLLocation) {
        guard var going, !going.guide.progress.hasArrived else { return }
        let here = Coordinate(lat: fix.coordinate.latitude, lon: fix.coordinate.longitude)
        _ = going.guide.update(here, accuracy: fix.horizontalAccuracy, speed: max(0, fix.speed))
        self.going = going
        getStreets()
        let guide = going.guide
        if let cue = guide.cue { tap(cue, in: going) }
        plan()
        guard guide.progress.isOff else { forgetOff(); return }
        back = guide.wayBack(from: here)
        if going.led != nil {
            // The iPhone finds the new route, and nobody needs one on a trail
            guard guide.needsNewRoute || guide.trip.isTrail, !saidOff else { return }
            saidOff = true
            tap(.failure, .offRoute)
        } else if guide.needsNewRoute { newRoute(from: here, heading: fix.course >= 0 ? fix.course : nil) }
    }

    /// Goes on by the timetable where no position comes, as in a tunnel.
    private func keepTime() {
        ticking?.cancel()
        ticking = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                guard !Task.isCancelled, let self, var going, going.guide.trip.mode == .transit, !going.guide.progress.hasArrived else { return }
                let before = going.guide.progress.at
                _ = going.guide.tick()
                guard going.guide.progress.at != before else { continue }
                self.going = going
                if let cue = going.guide.cue { tap(cue, in: going) }
                plan()
            }
        }
    }

    /// Without a position, the system may stop the app. So it gets the prompts to get off ahead, and shows each unless the app
    /// has tapped by then.
    private func plan() {
        let next = isPhonePrompting ? [] : going?.guide.getOffPrompts ?? []
        guard next.count != planned.count || zip(next, planned).contains(where: { abs($0.time.timeIntervalSince($1)) > 15 }) else { return }
        planned = next.map(\.time)
        taps.plan(going.map { going in
            next.map { (Guide.Prompt(.getOff($0.ride), in: going.guide, to: going.spot.name, zone: going.zone), $0.time.addingTimeInterval(15)) }
        } ?? [])
    }

    private func tap(_ cue: Guide.Cue, in going: Going) {
        let prompt = Guide.Prompt(cue, in: going.guide, to: going.spot.name, zone: going.zone)
        switch cue {
        case .turn(let step):
            tap(step.sign.side == .left ? .navigationLeftTurn : step.sign.side == .right ? .navigationRightTurn : .navigationGenericManeuver, prompt)
            show(step)
        case .getOn:
            turn = nil
            tap(.navigationGenericManeuver, prompt, alsoOnPhone: true)
        case .getOff:
            turn = nil
            tap(.notification, prompt, alsoOnPhone: true)
        case .offRoute: tap(.failure, prompt, alsoOnPhone: true)
        case .arrived:
            turn = nil
            tap(.success, prompt)
            position.setGuiding(nil)
        }
    }

    /// - Parameter alsoOnPhone: whether the iPhone has a notification for it too, on a trip that it follows.
    private func tap(_ haptic: WKHapticType, _ prompt: Guide.Prompt, alsoOnPhone: Bool = false) {
        if isActive { taps.play(haptic) } else if !(alsoOnPhone && isPhonePrompting) { taps.notify(prompt) }
    }

    private func show(_ step: Step?) {
        turn = step
        turnEnds?.cancel()
        turnEnds = Task {
            try? await Task.sleep(for: .seconds(5))
            if !Task.isCancelled { turn = nil }
        }
    }

    /// Asks the iPhone for a route from here. It may come back into reach, so this tries again every half a minute.
    private func newRoute(from here: Coordinate, heading: Double?) {
        guard let old = going, !isAskingAgain, askedAgainAt.map({ $0.timeIntervalSinceNow < -30 }) ?? true else { return }
        isAskingAgain = true
        askedAgainAt = Date()
        Task {
            let found = await way(to: old.spot, from: here, mode: old.guide.trip.mode, heading: heading)
            isAskingAgain = false
            // The person may have ended the trip or found back meanwhile
            guard let now = going, now.spot == old.spot, now.guide.trip == old.guide.trip, now.guide.progress.isOff else { return }
            if case .here(let way) = found, let trip = way.trips.first {
                let guide = Guide(trip, units: units)
                going = Going(guide: guide, spot: old.spot)
                startStreets(keepsOld: true)
                forgetOff()
                tap(.navigationGenericManeuver, Guide.Prompt(newRoute: guide))
            } else if !saidOff {
                saidOff = true
                tap(.failure, .offRoute)
            }
        }
    }

    // MARK: A trip from the iPhone

    /// The trip that the iPhone follows. The watch gets the whole of it once someone looks at the app.
    private var leading: Wrist.Leading?
    private(set) var isJoining = false
    /// The iPhone's trip that the person ended here.
    private var left: UUID?

    var isPhoneNear: Bool { phone?.isNear ?? false }

    /// The iPhone's trip, while the watch doesn't follow it.
    var onPhone: Wrist.Leading? { leading.flatMap { $0.id == left || ($0.id == going?.led && $0.route <= going?.route ?? 0) ? nil : $0 } }

    /// The iPhone shows notifications for this trip, and the system sends those to the watch while nobody uses the iPhone.
    private var isPhonePrompting: Bool { going?.led != nil && going?.led == leading?.id && leading?.notifies == true && isPhoneNear }

    func heard(_ new: Wrist.Leading?, ended: UUID? = nil) {
        leading = new
        if new == nil {
            if waiting?.led != nil { waiting = nil }
            if let id = going?.led {
                // At the end, the watch says so until the person has seen it. When only the iPhone's app has stopped, it goes on alone
                if id != ended { going?.led = nil } else if going?.guide.progress.hasArrived == false { stop() }
            }
        } else if isActive || going?.led != nil { join() }
        plan()
    }

    /// Follows the iPhone's trip here too, or its new route. A trip that started on the watch goes on.
    func join() {
        guard let wanted = onPhone, !isJoining, waiting == nil, going == nil || going?.led != nil else { return }
        isJoining = true
        Task {
            let answer = try? await ask(.led)
            isJoining = false
            guard case .led(let found)? = answer else { return }
            guard let led = found else { if leading == wanted { left = wanted.id }; return }
            // Meanwhile, the person may have started or ended one here
            guard led.id != left, waiting == nil, going == nil || going?.led != nil else { return }
            var guide = Guide(led.trip, units: units)
            for _ in 0 ..< led.passed { _ = guide.goOn() }
            let next = Going(guide: guide, spot: led.spot, zone: TimeZone(identifier: led.zone) ?? .current, led: led.id, route: led.route)
            guard let old = going else { await go(next); return }
            going = next
            startStreets(keepsOld: true)
            if old.guide.progress.isOff { tap(.navigationGenericManeuver, Guide.Prompt(newRoute: guide)) }
            forgetOff()
            join()
        }
    }

    // MARK: The map

    /// The streets along the way, as far as they're here.
    private(set) var streets: [Sketch.Shape] = []
    /// The parts of the way whose streets are still missing.
    private var missing: [ClosedRange<Double>] = []
    private var gettingStreets: Task<Void, Never>?
    private var streetsFailedAt: Date?
    /// Whether the streets are still those of the last route.
    private var hasOldStreets = false

    /// Whether the iPhone would have to send the streets here, and can't.
    var lacksStreets: Bool {
        guard let at = going?.guide.progress.at, streetsFailedAt != nil else { return false }
        return missing.contains { $0.contains(at) }
    }

    private func startStreets(keepsOld: Bool) {
        gettingStreets?.cancel()
        (gettingStreets, streetsFailedAt) = (nil, nil)
        hasOldStreets = keepsOld
        if !keepsOld { streets = [] }
        missing = going?.guide.trip.sketched ?? []
        getStreets()
    }

    /// Gets the streets for the next 50 km, part after part. Without the iPhone, it tries again every half a minute.
    private func getStreets() {
        guard let going, gettingStreets == nil, streetsFailedAt.map({ $0.timeIntervalSinceNow < -30 }) ?? true else { return }
        let at = going.guide.progress.at, trip = going.guide.trip
        guard let part = missing.first(where: { $0.upperBound > at && $0.lowerBound < at + 50_000 }) else { return }
        gettingStreets = Task {
            let answer = try? await ask(.streets(along: Path(trip.path.slice(from: part.lowerBound, to: part.upperBound)), mode: trip.mode))
            guard !Task.isCancelled else { return }
            gettingStreets = nil
            guard case .streets(let found)? = answer else { streetsFailedAt = Date(); return }
            if hasOldStreets { (streets, hasOldStreets) = ([], false) }
            streets += found.shapes
            missing.removeAll { $0 == part }
            streetsFailedAt = nil
            getStreets()
        }
    }
}
