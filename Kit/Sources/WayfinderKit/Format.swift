import Foundation

/// How distances and times read, in the units the person chose.
public struct Units: Hashable, Sendable {
    public var miles: Bool

    public init(miles: Bool = false) { self.miles = miles }

    /// "80 m", "1.2 km", "250 ft", "0.8 mi"
    public func distance(_ m: Double) -> String {
        let m = max(0, m)
        if miles {
            if m >= 300 { return String(format: m >= 16093 ? "%.0f mi" : "%.1f mi", m / 1609.344) }
            return "\(Int((m * 3.28084 / 50).rounded()) * 50) ft"
        }
        if m >= 995 { return String(format: m >= 9950 ? "%.0f km" : "%.1f km", m / 1000) }
        return "\(m < 100 ? Int((m / 10).rounded()) * 10 : Int((m / 50).rounded()) * 50) m"
    }

    /// The same for a voice: "80 meters", "1.2 kilometers"
    public func spoken(_ m: Double) -> String {
        let s = distance(m)
        for (short, long) in [(" km", " kilometers"), (" mi", " miles"), (" ft", " feet"), (" m", " meters")] where s.hasSuffix(short) {
            return s.dropLast(short.count) + long
        }
        return s
    }

    public func speed(kmh: Double) -> String { "\(Int((miles ? kmh / 1.609344 : kmh).rounded()))" }
    public var speedName: String { miles ? "mph" : "km/h" }

    /// "8 min", "1 h 05"
    public static func duration(_ seconds: Double) -> String {
        let minutes = max(1, Int((seconds / 60).rounded()))
        return minutes < 60 ? "\(minutes) min" : String(format: "%d h %02d", minutes / 60, minutes % 60)
    }

    public static func clock(_ date: Date, in zone: TimeZone) -> String {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = zone
        let p = c.dateComponents([.hour, .minute], from: date)
        return String(format: "%d:%02d", p.hour ?? 0, p.minute ?? 0)
    }
}
