import Foundation

extension Guide {
    /// What a notification says while nobody looks at the app.
    public struct Prompt: Hashable, Sendable {
        public var title: String
        public var text: String

        /// - Parameters:
        ///   - name: where the trip leads.
        ///   - zone: for the times by public transport.
        public init(_ cue: Cue, in guide: Guide, to name: String, zone: TimeZone = .current, now: Date = Date()) {
            switch cue {
            case .turn(let step): (title, text) = (step.sign.label + " now", step.street.isEmpty ? step.text : step.street)
            case .getOn(let ride):
                title = "Take the " + ride.line.sign
                text = [ride.headsign.isEmpty ? "" : "towards " + ride.headsign, "at " + Units.clock(ride.departures(from: now).first ?? ride.start, in: zone)].filter { !$0.isEmpty }.joined(separator: ", ")
            case .getOff(let ride):
                // Its times may have moved, but not its line and its stop
                let coming = guide.coming(at: now).drop { $0.ride?.line != ride.line || $0.ride?.stops.last?.name != ride.stops.last?.name }
                title = "Get off at the next stop"
                text = (ride.stops.last?.name ?? "") + ", " + Units.clock(coming.first?.end ?? ride.end, in: zone)
                if case .change(let other)? = coming.dropFirst().first?.kind { text += ". Then change to the \(other.line.sign)." }
            case .offRoute: (title, text) = ("Off the route", "Go back, or open Wayfinder to choose another trip.")
            case .arrived: (title, text) = ("You have arrived", name)
            }
        }

        /// A new route, after the person left the old one.
        public init(newRoute guide: Guide) { (title, text) = ("New route", guide.current?.text ?? "") }

        public static let offRoute = Prompt(title: "Off the route", text: "Turn back, or open Wayfinder for a new route.")

        private init(title: String, text: String) { (self.title, self.text) = (title, text) }
    }
}
