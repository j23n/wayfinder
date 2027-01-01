import COpeningHours
import Foundation

/// OpenStreetMap's opening_hours, such as "Mo-Fr 08:00-12:00,14:00-19:00; PH off". opening-hours-rs reads them
/// (https://github.com/remi-dupre/opening-hours-rs), and knows many countries' holidays and when the sun rises and sets.
/// What it can't read is nil, and the app shows the text as it is instead of guessing.
public struct OpeningHours: Sendable {
    public enum State: Hashable, Sendable {
        /// Open, and closing at a time when that is within a week.
        case open(until: Date?)
        case closed(opens: Date?)
    }

    /// Minutes after a day's midnight.
    struct Span: Hashable { var from: Int, to: Int }

    /// The library's hours, which only it reads and nothing changes, so every thread can.
    private final class Hours: @unchecked Sendable {
        let pointer: OpaquePointer
        init(_ p: OpaquePointer) { pointer = p }
        deinit { oh_close(pointer) }
    }

    private let hours: Hours

    /// How to write them, for people who haven't done it before.
    public static let examples: [(text: String, meaning: String)] = [
        ("Mo-Fr 09:00-18:00", "Monday to Friday"),
        ("Mo-Fr 08:00-12:00,14:00-19:00", "With a break at noon"),
        ("Mo-Fr 09:00-18:00; Sa 10:00-13:00", "Other times on Saturday"),
        ("We,Fr-Sa 18:00-02:00", "Wednesday, Friday and Saturday, until 2 at night"),
        ("Mo-Sa 09:00-19:00; PH off", "Closed on public holidays"),
        ("Apr-Oct 10:00-20:00", "Every day, from April to October"),
        ("24/7", "Always open"),
        ("\"by appointment\"", "Without times: any words, between quotes"),
    ]

    /// Whether it's only words between quotes, such as "by appointment". OpenStreetMap takes them, but they have no times.
    public static func isNote(_ text: String) -> Bool {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.count > 2 && text.hasPrefix("\"") && text.hasSuffix("\"") && !text.dropFirst().dropLast().contains("\"")
    }

    /// As OpenStreetMap writes it. An iPhone's keyboard makes other quotes and dashes of them.
    public static func plain(_ text: String) -> String {
        text.replacing(/[“”„]/, with: "\"").replacing(/[–—]/, with: "-")
    }

    /// The place tells the country, for its holidays, and the sun.
    public init?(_ text: String, at place: Coordinate) {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "–", with: "-")
        guard !clean.isEmpty, let p = oh_open(clean, place.lat, place.lon) else { return nil }
        hours = Hours(p)
    }

    /// The times on one day. The last can end after it.
    func spans(on date: Date, _ calendar: Calendar) -> [Span] {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        guard let y = c.year, let m = c.month, let d = c.day else { return [] }
        let limit = 24, noon = date.addingTimeInterval(12 * 3600)
        var out = [Int32](repeating: 0, count: 2 * limit)
        let count = Int(oh_day(hours.pointer, Int32(y), UInt32(m), UInt32(d), Int32(calendar.timeZone.secondsFromGMT(for: noon)), &out, Int32(limit)))
        return (0 ..< count).map { Span(from: Int(out[2 * $0]), to: Int(out[2 * $0 + 1])) }
    }

    public func state(at now: Date, in zone: TimeZone) -> State {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let midnight = calendar.startOfDay(for: now)
        var all: [(from: Date, to: Date)] = []
        for i in -1 ... 7 {
            guard let day = calendar.date(byAdding: .day, value: i, to: midnight) else { continue }
            let c = calendar.dateComponents([.year, .month, .day], from: day)
            // What the clock says, also on the days when it changes
            func clock(_ minutes: Int) -> Date? { calendar.date(from: DateComponents(year: c.year, month: c.month, day: c.day, minute: minutes)) }
            for s in spans(on: day, calendar) {
                guard let a = clock(s.from), let b = clock(s.to) else { continue }
                if let last = all.last, a <= last.to { all[all.count - 1].to = max(last.to, b) } else { all.append((a, b)) }
            }
        }
        if let current = all.first(where: { $0.from <= now && now < $0.to }) {
            return .open(until: current.to.timeIntervalSince(now) > 6 * 86400 ? nil : current.to)
        }
        return .closed(opens: all.first { $0.from > now }?.from)
    }

    /// "Open until 19:00", "Closed, opens 14:00", "Closed, opens Monday 09:00".
    public func summary(at now: Date, in zone: TimeZone) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        func clock(_ d: Date) -> String {
            let c = calendar.dateComponents([.hour, .minute], from: d)
            return String(format: "%d:%02d", c.hour ?? 0, c.minute ?? 0)
        }
        switch state(at: now, in: zone) {
        case .open(nil): return "Open all day, every day"
        case .open(let until?): return "Open until " + clock(until)
        case .closed(nil): return "Closed"
        case .closed(let opens?):
            let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: opens)).day ?? 0
            let names = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"]
            let day = days == 0 ? "" : days == 1 ? "tomorrow " : names[calendar.component(.weekday, from: opens) - 1] + " "
            return "Closed, opens " + day + clock(opens)
        }
    }

    public func isOpen(at now: Date, in zone: TimeZone) -> Bool {
        if case .open = state(at: now, in: zone) { return true }
        return false
    }

    /// The week from Monday, for the place's page: ("Monday", "8:00 to 12:00, 14:00 to 19:00").
    public func week(of now: Date, in zone: TimeZone) -> [(day: String, hours: String)] {
        var calendar = Calendar(identifier: .iso8601)
        calendar.timeZone = zone
        guard let monday = calendar.dateInterval(of: .weekOfYear, for: now)?.start else { return [] }
        func clock(_ m: Int) -> String { String(format: "%d:%02d", m % 1440 / 60, m % 60) }
        return ["Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday"].enumerated().map { i, name in
            let day = calendar.date(byAdding: .day, value: i, to: monday) ?? monday
            let s = spans(on: day, calendar)
            let text = s.isEmpty ? "Closed" : s == [Span(from: 0, to: 1440)] ? "Open all day" : s.map { clock($0.from) + " to " + clock($0.to) }.joined(separator: ", ")
            return (name, text)
        }
    }
}
