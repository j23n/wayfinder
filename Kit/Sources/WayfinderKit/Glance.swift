import Foundation

/// What comes next on a trip in a few words, for the little room outside the app: the lock screen and the watch's Smart Stack.
public struct Glance: Hashable, Sendable {
    public var symbol: String
    /// Such as "320 m" or "3 stops".
    public var main: String
    public var title: String
    /// By public transport: the line to take or the one that the person is on.
    public var line: Journey.Line?
    /// Such as "Leaves 14:08".
    public var note = ""
    /// Such as "Arrive 14:31".
    public var arrive = ""
}

extension Guide {
    /// - Parameters:
    ///   - name: where the trip leads.
    ///   - zone: for the times.
    public func glance(to name: String, units: Units = Units(), zone: TimeZone = .current, now: Date = Date()) -> Glance {
        let p = progress
        if p.hasArrived { return Glance(symbol: "flag.fill", main: "Arrived", title: name) }
        let end = arrival(at: now) ?? now.addingTimeInterval(p.secondsLeft), arrive = "Arrive " + Units.clock(end, in: zone)
        if p.stop != nil { return Glance(symbol: "mappin", main: "At a stop", title: next?.text ?? "", arrive: arrive) }
        if p.isOff {
            return Glance(symbol: "exclamationmark.triangle.fill", main: trip.isTrail ? "Off the trail" : "Off the route",
                          title: trip.isTrail ? "Go back to it" : trip.mode == .transit ? "Go back, or choose another trip" : "Turn back, or wait for a new route")
        }
        if let moment = moment(at: now) { return glance(moment, arrive, units, zone, now) }
        if trip.isTrail { return Glance(symbol: trip.mode == .bike ? "bicycle" : "figure.hiking", main: units.distance(p.left) + " to go", title: current?.text ?? name, arrive: arrive) }
        return Glance(symbol: next?.sign.symbol ?? "arrow.up", main: units.distance(p.toNext), title: next.map { $0.street.isEmpty ? $0.text : $0.street } ?? name, arrive: arrive)
    }

    private func glance(_ moment: TransitMoment, _ arrive: String, _ units: Units, _ zone: TimeZone, _ now: Date) -> Glance {
        // With the times to expect, which aren't the planned ones after a missed train
        let rides = coming(at: now).compactMap(\.ride)
        func leaves(_ ride: Ride) -> String { "Leaves " + Units.clock(ride.start, in: zone) }
        switch moment {
        case .walk(let to, let turn, let meters, let then):
            let ride = rides.first ?? then
            return Glance(symbol: turn?.sign.symbol ?? "figure.walk", main: units.distance(meters), title: turn.map { $0.street.isEmpty ? $0.text : $0.street } ?? to,
                          line: ride?.line, note: ride.map(leaves) ?? "", arrive: arrive)
        case .change(let ride, let seconds):
            let ride = rides.first ?? ride
            return Glance(symbol: "figure.walk", main: Units.duration(seconds), title: "Change to the " + ride.line.sign, line: ride.line, note: leaves(ride), arrive: arrive)
        case .wait(let ride):
            let next = ride.departures(from: now).first, wait = next?.timeIntervalSince(now) ?? 0
            return Glance(symbol: "clock", main: next == nil ? "Due" : wait < 30 ? "Now" : wait < 5400 ? Units.duration(wait) : Units.clock(now.addingTimeInterval(wait), in: zone),
                          title: ride.headsign.isEmpty ? "From " + (ride.stops.first?.name ?? "") : "towards " + ride.headsign, line: ride.line, note: "Leaves " + Units.clock(next ?? ride.start, in: zone), arrive: arrive)
        case .ride(let ride, let stops, _):
            return Glance(symbol: "tram.fill", main: "\(stops) stops", title: "Get off at " + (ride.stops.last?.name ?? ""), line: ride.line,
                          note: "There " + Units.clock((rides.first ?? ride).end, in: zone), arrive: arrive)
        case .getOff(let ride, _):
            return Glance(symbol: "figure.walk.departure", main: "Next stop", title: "Get off at " + (ride.stops.last?.name ?? ""), line: ride.line,
                          note: "There " + Units.clock((rides.first ?? ride).end, in: zone), arrive: arrive)
        }
    }
}
