import Foundation

/// How distances and times read, in the units the person chose.
public struct Units: Hashable, Sendable {
    public var miles: Bool

    public init(miles: Bool = false) { self.miles = miles }

    /// "80 m", "1.2 km", "250 ft", "0.8 mi"
    /// "285 m" or "935 ft", for heights, ascent and descent.
    public func height(_ m: Double) -> String {
        let digits = String(Int((miles ? m * 3.28084 : m).rounded())), unit = miles ? " ft" : " m"
        guard digits.count > 3, digits.allSatisfy(\.isNumber) else { return digits + unit }
        return digits.dropLast(3) + "," + digits.suffix(3) + unit
    }

    public func distance(_ m: Double) -> String {
        let m = max(0, m)
        if miles {
            if m >= 300 { return String(format: m >= 16093 ? "%.0f mi" : "%.1f mi", m / 1609.344) }
            let feet = m * 3.28084
            return "\(feet < 100 ? Int((feet / 10).rounded()) * 10 : Int((feet / 50).rounded()) * 50) ft"
        }
        if m >= 975 { return String(format: m >= 9950 ? "%.0f km" : "%.1f km", m / 1000) }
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

    /// The time between two clock times as people see them, without the seconds: 22 min from 12:08 to 12:30.
    public static func seconds(from a: Date, to b: Date) -> TimeInterval {
        let minute = { (date: Date) in (date.timeIntervalSince1970 / 60).rounded(.down) }
        return max(0, minute(b) - minute(a)) * 60
    }

    public static func clock(_ date: Date, in zone: TimeZone) -> String {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = zone
        let p = c.dateComponents([.hour, .minute], from: date)
        return String(format: "%d:%02d", p.hour ?? 0, p.minute ?? 0)
    }

    /// The day of a time that isn't today: "tomorrow", "Monday" within the next six days, or "Jan 12". Empty for today.
    public static func day(_ date: Date, in zone: TimeZone, now: Date = Date()) -> String {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = zone
        c.locale = Locale(identifier: "en_US")
        let p = c.dateComponents([.month, .day, .weekday], from: date)
        guard let month = p.month, let day = p.day, let weekday = p.weekday else { return "" }
        switch c.dateComponents([.day], from: c.startOfDay(for: now), to: c.startOfDay(for: date)).day ?? 0 {
        case 0: return ""
        case 1: return "tomorrow"
        case 2 ... 6: return c.weekdaySymbols[weekday - 1]
        default: return "\(c.shortMonthSymbols[month - 1]) \(day)"
        }
    }

    /// A time with its day when that isn't today: "9:05", "tomorrow 9:05", "Jan 12, 9:05"
    public static func time(_ date: Date, in zone: TimeZone, now: Date = Date()) -> String {
        let day = day(date, in: zone, now: now), clock = clock(date, in: zone)
        return day.isEmpty ? clock : day + (day.contains(" ") ? ", " : " ") + clock
    }

    /// From one time to another. The second has its day only when that isn't the first one's: "Friday 9:05 – 9:40", "23:50 – tomorrow 0:20"
    public static func times(_ from: Date, _ to: Date, in zone: TimeZone, now: Date = Date()) -> String {
        let isSameDay = day(to, in: zone, now: from).isEmpty
        return time(from, in: zone, now: now) + " – " + (isSameDay ? clock(to, in: zone) : time(to, in: zone, now: now))
    }
}
