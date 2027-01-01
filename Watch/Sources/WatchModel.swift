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
    }

    static let modes: [TravelMode] = [.walk, .bike, .car]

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
            case .way: .problem(.broken)
            }
        } catch {
            guard !Task.isCancelled else { return }
            results = (error as? Wrist.Problem).map { .problem($0) } ?? .noPhone
        }
    }

    // MARK: Ways

    private(set) var ways: [TravelMode: Found<Trip>] = [:]

    /// The iPhone finds one after another, and each shows as soon as it's there. The bike is last, because a long ride through
    /// several maps takes the longest to find.
    func findWays(to spot: Wrist.Spot) async {
        for mode in Self.modes { ways[mode] = .looking }
        guard let here = await position.find() else {
            if !Task.isCancelled { for mode in Self.modes { ways[mode] = .noPosition } }
            return
        }
        for mode in [TravelMode.walk, .car, .bike] {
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

    private func way(to spot: Wrist.Spot, from here: Coordinate, mode: TravelMode, heading: Double?) async -> Found<Trip> {
        do {
            return switch try await ask(.way(to: spot, from: here, mode: mode, heading: heading)) {
            case .way(let trip): .here(trip)
            case .problem(let problem): .problem(problem)
            case .spots: .problem(.broken)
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

    func go(_ trip: Trip, to spot: Wrist.Spot) async {
        let next = Going(guide: Guide(trip, units: units), spot: spot)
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
        remember(next.spot)
        forgetOff()
        position.start()
        position.setGuiding(next.guide.trip.mode)
        going = next
    }

    func end() {
        going = nil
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
        let guide = going.guide
        if let cue = guide.cue { tap(cue, in: guide, to: going.spot.name) }
        guard guide.progress.isOff else { forgetOff(); return }
        back = guide.wayBack(from: here)
        if guide.needsNewRoute { newRoute(from: here, heading: fix.course >= 0 ? fix.course : nil) }
    }

    private func tap(_ cue: Guide.Cue, in guide: Guide, to name: String) {
        let prompt = Wrist.Prompt(cue, in: guide, to: name)
        switch cue {
        case .turn(let sign):
            tap(sign.side == .left ? .navigationLeftTurn : sign.side == .right ? .navigationRightTurn : .navigationGenericManeuver, prompt)
            show(guide.next)
        case .arrived:
            turn = nil
            tap(.success, prompt)
            position.setGuiding(nil)
        }
    }

    private func tap(_ haptic: WKHapticType, _ prompt: Wrist.Prompt) {
        if isActive { taps.play(haptic) } else { taps.notify(prompt) }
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
            if case .here(let trip) = found {
                let guide = Guide(trip, units: units)
                going = Going(guide: guide, spot: old.spot)
                forgetOff()
                tap(.navigationGenericManeuver, Wrist.Prompt(newRoute: guide))
            } else if !saidOff {
                saidOff = true
                tap(.failure, .offRoute)
            }
        }
    }
}
