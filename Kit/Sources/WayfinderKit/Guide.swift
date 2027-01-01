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
        case turn(Step)
        /// Transit: the person is at the stop of their next ride.
        case getOn(Ride)
        /// Transit: the next stop is the one to get off at.
        case getOff(Ride)
        /// Transit: the person has been off the way for a while. They choose another trip themselves.
        case offRoute
        case arrived
    }

    public let trip: Trip
    public private(set) var progress: Progress
    /// What the last position led to, if anything.
    public private(set) var cue: Cue?
    private var said: Set<Int> = []
    private var offFixes = 0
    /// Transit: since when the person is off the way, and whether they heard about it.
    private var offSince: Date?
    private var saidOff = false
    private let units: Units
    /// The steps that are stops, and how many of them the person has left behind. Until then the way after the next one
    /// doesn't count, or a street that the route takes twice would skip the stop.
    private let stops: [Int]
    public private(set) var passed = 0
    /// Transit: what the trip is made of.
    public let parts: [TripPart]
    /// Transit: the ride that the person said they are on, as its step.
    private var boarded: Int?
    /// Transit: when the last position came, and how much later than in the timetable the person was then.
    private var seen: Date?
    /// When any position came that is good enough, also one off the way.
    private var heard: Date?
    private var late: TimeInterval = 0
    /// Transit: how late each ride was that the person has been on, by its step.
    private var lateOn: [Int: TimeInterval] = [:]
    private var saidTurns: Set<Double> = []

    public init(_ trip: Trip, units: Units = Units()) {
        self.trip = trip
        self.units = units
        parts = trip.parts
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
    public mutating func update(_ c: Coordinate, accuracy: Double = 5, speed: Double = 0, time: Date = Date()) -> String? {
        cue = nil
        guard !progress.hasArrived else { return nil }
        let isRiding = current?.ride != nil
        // In a tunnel, a device only guesses where it is. The timetable knows better
        if trip.mode == .transit, accuracy > 100 { return nil }
        heard = time
        // A route can cross itself, so look near the last position first
        let window = max(150, speed * 12)
        // The device is within its accuracy two times out of three, and within twice that nearly always
        // Some timetables only know the stops, and the way between two of them is a straight line
        let allowed = isRiding ? 200 : max(trip.mode == .car ? 45 : trip.isTrail ? 40 : 30, min(accuracy, 50) * 2)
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
            if trip.mode == .transit {
                // Between high houses, a position can be wrong for a moment
                let since = offSince ?? time
                offSince = since
                guard !saidOff, time.timeIntervalSince(since) > 20 else { return nil }
                saidOff = true
                cue = .offRoute
                return "You are off the route"
            }
            guard trip.isTrail else { return nil }
            progress.back = trip.path.point(at: hit.at)
            return progress.isOff && !wasOff ? "You are off the trail" : nil
        }
        offFixes = 0
        (offSince, saidOff) = (nil, false)
        // Standing still jitters backwards
        let at = hit.at < progress.at && progress.at - hit.at < 25 ? progress.at : hit.at
        progress = measure(at: at)
        note(time)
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

    /// Goes on to the next step, for when the person took another way there. At a bus stop, the person gets on.
    public mutating func skip(time: Date = Date()) {
        cue = nil
        guard progress.stop == nil else { _ = goOn(); return }
        if let ride = waiting(at: time) {
            boarded = ride.step
            progress = measure(at: max(progress.at, trip.steps[ride.step].at))
            (seen, heard, late) = (time, time, max(0, time.timeIntervalSince(ride.ride.start)))
            return
        }
        defer { note(time) }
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

    // MARK: Public transport

    /// The ride that the person waits for, with its step.
    private func waiting(at time: Date) -> (step: Int, ride: Ride)? {
        guard let current else { return nil }
        if let ride = current.ride {
            guard boarded != progress.step else { return nil }
            // Nothing leaves before its time, so then it's only the position that isn't exact
            return progress.at - current.at < (time < ride.start ? 150 : 60) ? (progress.step, ride) : nil
        }
        return progress.toNext < 30 ? next?.ride.map { (progress.step + 1, $0) } : nil
    }

    /// The part of the trip that the person is on. At a stop, it's the ride that they wait for.
    public func part(at time: Date = Date()) -> TripPart? {
        let step = waiting(at: time)?.step ?? progress.step
        return parts.last { $0.step == step }
    }

    /// The part that the person is on and the ones after it, with the times to expect: later ones after a missed train, or when
    /// this one is late.
    public func coming(at time: Date = Date()) -> [TripPart] {
        guard !progress.hasArrived, let now = part(at: time), let first = parts.firstIndex(of: now) else { return [] }
        var clock = time, out: [TripPart] = []
        for var part in parts[first...] {
            let seconds = part.seconds
            if let ride = part.ride {
                let moved = part == now ? ride.moved(by: late) : ride.moved(by: (ride.departures(from: clock).first ?? max(clock, ride.start)).timeIntervalSince(ride.start))
                part.kind = .ride(moved)
                (part.start, part.end) = (moved.start, moved.end)
            } else if part == now {
                let end = time.addingTimeInterval(walkLeft)
                clock = end
                // Nobody walks exactly as fast as planned, and a time that changes all the time is no help
                if abs(end.timeIntervalSince(part.end)) >= 60 { (part.start, part.end) = (end.addingTimeInterval(-seconds), end) }
                out.append(part)
                continue
            } else if case .stop = part.kind {
                // It lasts until the next ride
                (part.start, part.end) = (clock, max(clock, part.end))
            } else { (part.start, part.end) = (clock, clock.addingTimeInterval(seconds)) }
            clock = part.end
            out.append(part)
        }
        return out
    }

    /// All parts of the trip, those behind the person with the times that they had and the others with the times to expect.
    public func expected(at time: Date = Date()) -> [TripPart] {
        let coming = coming(at: time)
        guard let first = coming.first else { return parts }
        return parts.prefix { $0.id < first.id }.map { part in
            guard let ride = part.ride?.moved(by: lateOn[part.step] ?? 0) else { return part }
            var part = part
            (part.kind, part.start, part.end) = (.ride(ride), ride.start, ride.end)
            return part
        } + coming
    }

    /// When the person gets there by public transport. Nil on other trips.
    public func arrival(at time: Date = Date()) -> Date? { trip.mode == .transit ? coming(at: time).last?.end ?? trip.arrive : nil }

    /// What the person does at a time. Nil on other trips, off the way, at a chosen stop and at the end.
    public func moment(at time: Date = Date()) -> TransitMoment? {
        guard trip.mode == .transit, !progress.hasArrived, !progress.isOff, progress.stop == nil, let current, let n = parts.lastIndex(where: { $0.step == progress.step }) else { return nil }
        if let wait = waiting(at: time) { return .wait(wait.ride) }
        switch parts[n].kind {
        case .stop: return nil
        case .change(let ride): return .change(to: ride, seconds: parts[n].seconds * (current.meters > 0 ? progress.toNext / current.meters : 1))
        case .walk(let name, let turns):
            let turn = nextTurn(turns)
            return .walk(to: name, turn: turn, meters: turn.map { $0.at - progress.at } ?? progress.toNext, then: next?.ride)
        case .ride(let ride):
            let along = progress.at - current.at, left = ride.meters.indices.dropFirst().filter { ride.meters[$0] > along + 20 }
            guard left.count > 1, let first = left.first else { return .getOff(ride, then: parts.indices.contains(n + 1) ? parts[n + 1] : nil) }
            return .ride(ride, stops: left.count, next: ride.stops[first])
        }
    }

    private func nextTurn(_ turns: [Step]) -> Step? { turns.first { $0.sign != .start && $0.at > progress.at + 3 } }

    /// The seconds until the end of this step.
    private var walkLeft: TimeInterval { current.map { $0.meters > 0 ? $0.seconds * progress.toNext / $0.meters : 0 } ?? 0 }

    /// Remembers when the last position came, and how late the person was.
    private mutating func note(_ time: Date) {
        guard trip.mode == .transit else { return }
        (seen, heard) = (time, time)
        if let ride = waiting(at: time)?.ride ?? current.flatMap({ $0.ride == nil ? next?.ride : nil }) {
            // Whoever is there too late for it takes the next one
            let there = time.addingTimeInterval(waiting(at: time) == nil ? walkLeft : 0)
            late = lateness(of: ride, from: there)
        } else if current?.ride != nil { late = max(0, time.timeIntervalSince(trip.time(at: progress.at))) }
        if current?.ride != nil { lateOn[progress.step] = late }
    }

    /// How late the person takes a ride when they are at its stop from a time on.
    private func lateness(of ride: Ride, from there: Date) -> TimeInterval { max(0, (ride.departures(from: there).first ?? there).timeIntervalSince(ride.start)) }

    /// The ride that follows another one without a walk through the city between them, with the seconds to get there.
    private func rideAfter(_ i: Int) -> (step: Int, ride: Ride, walk: TimeInterval)? {
        let steps = trip.steps
        if steps.indices.contains(i + 1), let ride = steps[i + 1].ride { return (i + 1, ride, 0) }
        if steps.indices.contains(i + 2), steps[i + 1].sign == .straight, let ride = steps[i + 2].ride { return (i + 2, ride, steps[i + 1].seconds) }
        return nil
    }

    /// When the person should hear about each stop to get off at, by the timetable and how late they are: on this ride and the
    /// ones right after it. Empty while no ride is near. So an app can plan the prompts for when the system stops it in a tunnel.
    public var getOffPrompts: [(ride: Ride, time: Date)] {
        guard trip.mode == .transit, seen != nil, !progress.hasArrived, !progress.isOff, let current else { return [] }
        let isNear = progress.toNext < 300 || (progress.step > 0 && trip.steps[progress.step - 1].ride != nil)
        var i = current.ride != nil || !isNear ? progress.step : progress.step + 1, late = late, out: [(Ride, Date)] = []
        while trip.steps.indices.contains(i), let ride = trip.steps[i].ride {
            // With only one stop to go, the prompt comes right after the one to get on
            if ride.count > 1, !said.contains((i + 1) * 2 + 1) { out.append((ride, ride.stops[ride.count - 1].time.addingTimeInterval(late))) }
            guard let after = rideAfter(i) else { break }
            late = lateness(of: after.ride, from: ride.end.addingTimeInterval(late + after.walk))
            i = after.step
        }
        return out
    }

    /// Goes on by the timetable while no position comes, as in a tunnel. Gives what to say, if anything.
    public mutating func tick(_ time: Date = Date()) -> String? {
        cue = nil
        guard trip.mode == .transit, !progress.hasArrived, progress.stop == nil, seen != nil, let heard, time.timeIntervalSince(heard) > 40, let current else { return nil }
        var i = progress.step
        if current.ride == nil {
            guard next?.ride != nil, progress.toNext < 300 || (i > 0 && trip.steps[i - 1].ride != nil) else { return nil }
            i += 1
        }
        let first = trip.steps[i]
        var late = late, least = 0.0
        // Whoever is late on one ride may still get the next one in time, or wait for a later one
        while let ride = trip.steps[i].ride, let after = rideAfter(i), time >= ride.end.addingTimeInterval(late) {
            lateOn[i] = late
            late = lateness(of: after.ride, from: ride.end.addingTimeInterval(late + after.walk))
            least = trip.steps[i].at + trip.steps[i].meters
            i = after.step
        }
        let now = time.addingTimeInterval(-late), last = trip.steps[i]
        // Nobody knows if the person is off the last one until a position comes
        let at = min(max(least, trip.meters(at: now)), last.at + last.meters - 1)
        guard at > progress.at, current.ride != nil || now > first.ride?.start ?? .distantFuture || progress.step > 0 else { return nil }
        self.late = late
        progress = measure(at: at)
        if trip.steps[progress.step].ride != nil { lateOn[progress.step] = late }
        return speech(speed: 0)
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
                p.stopsLeft = s.ride?.meters.dropFirst().filter { s.at + $0 > at + 20 }.count
            }
        }
        p.heading = trip.path.bearing(at: at)
        p.place = trip.path.point(at: at)
        // At a stop, the line may first go around a corner. Toward the next stop says more
        let ride = steps.indices.contains(p.step) ? steps[p.step].ride.flatMap { at - steps[p.step].at < 30 ? $0 : nil } ?? (p.toNext < 30 && steps.indices.contains(p.step + 1) ? steps[p.step + 1].ride : nil) : nil
        if let ride, ride.stops.count > 1 { p.heading = p.place.bearing(to: ride.stops[1].coordinate) }
        if let l = trip.limits.last(where: { $0.from <= at }), l.value > 0 { p.limit = l.value }
        if let i = trip.ways.lastIndex(where: { $0.from <= at }) {
            p.way = trip.ways[i].value
            p.wayLeft = trip.ways[i].to - at
            p.nextWay = trip.ways.indices.contains(i + 1) ? trip.ways[i + 1].value : nil
        }
        return p
    }

    // MARK: Speech

    public var opening: String {
        guard let first = trip.steps.first else { return "" }
        if let start = first.turns.first, start.sign == .start { return first.text + ". " + (start.now.isEmpty ? start.text : start.now) }
        return first.now.isEmpty ? first.text : first.now
    }

    private mutating func speech(speed: Double) -> String? {
        if progress.hasArrived { cue = .arrived; return "You have arrived" }
        if progress.stop != nil { return "You are at " + (next?.text ?? "the stop") }
        guard let next else { return nil }
        let n = progress.step + 1
        if let current, !current.stops.isEmpty {
            // The last position before the stop was some way off
            if boarded != progress.step, progress.at - current.at < 60, said.insert(progress.step * 2 + 1).inserted {
                cue = current.ride.map { .getOn($0) }
                return "Take the " + current.text
            }
            guard progress.stopsLeft == 1, said.insert(n * 2 + 1).inserted, let last = current.stops.last else { return nil }
            cue = current.ride.map { .getOff($0) }
            return "Get off at the next stop, " + last.name
        }
        if !trip.isChange(progress.step), let turn = nextTurn(current?.turns ?? []) {
            let meters = turn.at - progress.at
            if meters <= 14, saidTurns.insert(turn.at).inserted {
                cue = .turn(turn)
                return turn.now.isEmpty ? turn.text : turn.now
            }
            if meters <= 60, meters > 25, !turn.early.isEmpty, !saidTurns.contains(turn.at), saidTurns.insert(-turn.at).inserted { return ahead(turn, meters) }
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
            if let ride = next.ride {
                cue = .getOn(ride)
                return "Take the " + next.text
            }
            if case .stop = next.sign { return nil }
            if next.sign != .arrive { cue = .turn(next) }
            return next.sign == .arrive ? nil : next.now.isEmpty ? next.text : next.now
        }
        // Not when the turn was only just before
        if progress.toNext <= far, progress.toNext > near * 1.8, !next.early.isEmpty, said.insert(n * 2).inserted {
            return ahead(next, progress.toNext)
        }
        return nil
    }

    private func ahead(_ step: Step, _ meters: Double) -> String { "In " + units.spoken(meters) + ", " + step.early.prefix(1).lowercased() + step.early.dropFirst() }
}
