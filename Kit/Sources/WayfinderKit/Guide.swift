import Foundation

/// Follows a person along a trip: where on it they are, what comes next, and what to say when.
public struct Guide: Sendable {
    public struct Progress: Hashable, Sendable {
        /// Meters from the start.
        public var at = 0.0
        public var left = 0.0
        public var secondsLeft = 0.0
        /// The step the person is on. The one after it is what comes next.
        public var step = 0
        public var toNext = 0.0
        public var heading = 0.0
        /// On the route, not where the device thinks it is.
        public var place = Coordinate(lat: 0, lon: 0)
        public var isOff = false
        /// Off a trail: the closest point on it.
        public var back: Coordinate?
        public var hasArrived = false
        /// The chosen stop where the person is, by its number. The guide waits there.
        public var stop: Int?
        public var limit: Int?
        /// Bike: the stretch the person is on, how far it goes on, and the one after it.
        public var way: WayKind?
        public var wayLeft = 0.0
        public var nextWay: WayKind?
        /// Transit: the stops still to come on this ride.
        public var stopsLeft: Int?
    }

    /// What a position led to, besides the words for the voice.
    public enum Cue: Hashable, Sendable {
        /// The person is at a turn.
        case turn(Sign)
        case arrived
    }

    public let trip: Trip
    public private(set) var progress: Progress
    /// What the last position led to, if anything.
    public private(set) var cue: Cue?
    private var said: Set<Int> = []
    private var offFixes = 0
    private let units: Units
    /// The steps that are stops, and how many of them the person has left behind. Until then the way after the next one
    /// doesn't count, or a street that the route takes twice would skip the stop.
    private let stops: [Int]
    public private(set) var passed = 0

    public init(_ trip: Trip, units: Units = Units()) {
        self.trip = trip
        self.units = units
        stops = trip.steps.indices.filter { if case .stop = trip.steps[$0].sign { true } else { false } }
        progress = Progress()
        progress = measure(at: 0)
    }

    private var gate: Int? { stops.indices.contains(passed) ? stops[passed] : nil }
    /// Where the way to the next stop starts and ends, or to the end.
    private var from: Double { passed > 0 ? trip.steps[stops[passed - 1]].at + trip.steps[stops[passed - 1]].meters : 0 }
    private var to: Double { gate.map { trip.steps[$0].at } ?? trip.path.length }

    /// Off the route for a few positions in a row: time for a new one.
    public var needsNewRoute: Bool { offFixes >= 4 && trip.mode != .transit && !trip.isTrail }

    public var next: Step? { trip.steps.indices.contains(progress.step + 1) ? trip.steps[progress.step + 1] : nil }
    public var afterNext: Step? { trip.steps.indices.contains(progress.step + 2) ? trip.steps[progress.step + 2] : nil }
    public var current: Step? { trip.steps.indices.contains(progress.step) ? trip.steps[progress.step] : nil }

    /// Takes a new position, and gives what to say now, if anything.
    public mutating func update(_ c: Coordinate, accuracy: Double = 5, speed: Double = 0) -> String? {
        cue = nil
        guard !progress.hasArrived else { return nil }
        // A route can cross itself, so look near the last position first
        let window = max(150, speed * 12)
        // The device is within its accuracy two times out of three, and within twice that nearly always
        let allowed = max(trip.mode == .car ? 45 : trip.isTrail ? 40 : 30, min(accuracy, 50) * 2)
        if progress.stop != nil {
            // Whoever leaves the stop along the route goes on without saying so
            let leave = to + 60
            guard let on = trip.path.nearest(to: c, from: to, to: leave + window), on.off <= allowed, on.at > leave else { return nil }
            _ = goOn()
        }
        var hit = trip.path.nearest(to: c, from: max(from, progress.at - 60), to: min(to, progress.at + window))
        // Nobody is at the end of a loop right after its start
        let last = trip.isTrail && progress.at < 100 && to > 600 ? to - 150 : to
        if hit == nil || hit!.off > allowed, let any = trip.path.nearest(to: c, from: from, to: last), any.off < allowed || trip.isTrail { hit = any }
        guard let hit else { return nil }
        if hit.off > allowed {
            offFixes += 1
            let wasOff = progress.isOff
            progress.isOff = offFixes >= 2
            guard trip.isTrail else { return nil }
            progress.back = trip.path.point(at: hit.at)
            return progress.isOff && !wasOff ? "You are off the trail" : nil
        }
        offFixes = 0
        // Standing still jitters backwards
        let at = hit.at < progress.at && progress.at - hit.at < 25 ? progress.at : hit.at
        progress = measure(at: at)
        if to - at < (trip.mode == .car ? 25 : 15) { reach() }
        return speech(speed: speed)
    }

    private mutating func reach() {
        if let gate, case .stop(let n) = trip.steps[gate].sign { progress.stop = n } else { progress.hasArrived = true }
    }

    /// Leaves the stop, and gives what to say.
    public mutating func goOn() -> String {
        guard gate != nil else { return "" }
        passed += 1
        progress = measure(at: from)
        said.insert(progress.step * 2)
        said.insert(progress.step * 2 + 1)
        return current.map { $0.now.isEmpty ? $0.text : $0.now } ?? ""
    }

    /// Goes on to the next step, for when the person took another way there.
    public mutating func skip() {
        guard progress.stop == nil else { _ = goOn(); return }
        guard let next else { progress.hasArrived = true; return }
        if case .stop = next.sign {
            progress = measure(at: to)
            reach()
            return
        }
        progress = measure(at: min(trip.path.length, next.at + 0.5))
        said.insert(progress.step * 2)
        said.insert(progress.step * 2 + 1)
        if next.sign == .arrive { progress.hasArrived = true }
    }

    /// The closest point of what is left of the route, for someone who has left it.
    public func wayBack(from c: Coordinate) -> Coordinate? {
        trip.path.nearest(to: c, from: max(from, progress.at - 60), to: to).map { trip.path.point(at: $0.at) }
    }

    private func measure(at: Double) -> Progress {
        var p = Progress()
        p.at = at
        p.left = max(0, trip.path.length - at)
        let steps = trip.steps
        // At a stop, the step is still the one that leads there
        p.step = steps[..<(gate ?? steps.count)].lastIndex { $0.at <= at + 0.01 && $0.sign != .arrive } ?? 0
        if steps.indices.contains(p.step) {
            let s = steps[p.step]
            p.toNext = max(0, s.at + s.meters - at)
            let part = s.meters > 0 ? p.toNext / s.meters : 0
            p.secondsLeft = s.seconds * part + steps.dropFirst(p.step + 1).reduce(0) { $0 + $1.seconds }
            if !s.stops.isEmpty {
                p.stopsLeft = s.stops.dropFirst().filter { (trip.path.nearest(to: $0.coordinate, from: s.at - 1, to: s.at + s.meters + 1)?.at ?? 0) > at + 20 }.count
            }
        }
        p.heading = trip.path.bearing(at: at)
        p.place = trip.path.point(at: at)
        if let l = trip.limits.last(where: { $0.from <= at }), l.value > 0 { p.limit = l.value }
        if let i = trip.ways.lastIndex(where: { $0.from <= at }) {
            p.way = trip.ways[i].value
            p.wayLeft = trip.ways[i].to - at
            p.nextWay = trip.ways.indices.contains(i + 1) ? trip.ways[i + 1].value : nil
        }
        return p
    }

    // MARK: Speech

    public var opening: String { trip.steps.first.map { $0.now.isEmpty ? $0.text : $0.now } ?? "" }

    private mutating func speech(speed: Double) -> String? {
        if progress.hasArrived { cue = .arrived; return "You have arrived" }
        if progress.stop != nil { return "You are at " + (next?.text ?? "the stop") }
        guard let next else { return nil }
        let n = progress.step + 1
        if let current, !current.stops.isEmpty {
            guard progress.stopsLeft == 1, said.insert(n * 2 + 1).inserted, let last = current.stops.last else { return nil }
            return "Get off at the next stop, " + last.name
        }
        let near: Double, far: Double
        switch trip.mode {
        case .walk, .transit: (near, far) = (14, 60)
        case .bike: (near, far) = (max(25, speed * 5), 160)
        case .car: (near, far) = (max(35, speed * 5), max(250, speed * 25))
        }
        if progress.toNext <= near {
            guard said.insert(n * 2 + 1).inserted else { return nil }
            said.insert(n * 2)
            if case .ride = next.sign { return next.text }
            if case .stop = next.sign { return nil }
            if next.sign != .arrive { cue = .turn(next.sign) }
            return next.sign == .arrive ? nil : next.now.isEmpty ? next.text : next.now
        }
        // Not when the turn was only just before
        if progress.toNext <= far, progress.toNext > near * 1.8, !next.early.isEmpty, said.insert(n * 2).inserted {
            return "In " + units.spoken(progress.toNext) + ", " + next.early.prefix(1).lowercased() + next.early.dropFirst()
        }
        return nil
    }
}
