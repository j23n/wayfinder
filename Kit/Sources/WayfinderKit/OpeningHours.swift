import Foundation

/// OpenStreetMap's opening_hours, such as "Mo-Fr 08:00-12:00,14:00-19:00; Su off". It reads the parts that places
/// really use. For anything else it is nil, and the app shows the text as it is instead of guessing.
public struct OpeningHours: Hashable, Sendable {
    public enum State: Hashable, Sendable {
        /// Open, and closing at a time when that is within a week.
        case open(until: Date?)
        case closed(opens: Date?)
    }

    struct Span: Hashable { var from: Int, to: Int }
    struct Rule: Hashable {
        var weekdays: Set<Int>?          // 0 is Monday
        var holidays = false
        /// Days of the year as month * 100 + day. A range can go over the new year.
        var season: [Span]
        var spans: [Span]                // empty means closed
        var adds: Bool
    }

    let rules: [Rule]

    public init?(_ text: String) {
        let clean = text.replacingOccurrences(of: "\"[^\"]*\"", with: "", options: .regularExpression)
            .replacingOccurrences(of: "–", with: "-").replacingOccurrences(of: " - ", with: "-").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, !clean.contains("||") else { return nil }
        var rules: [Rule] = []
        for (i, part) in clean.split(separator: ";").enumerated() {
            for (j, piece) in Self.additions(String(part)).enumerated() {
                let piece = piece.trimmingCharacters(in: .whitespaces)
                if piece.isEmpty { continue }
                guard let rule = Self.rule(piece, adds: i > 0 && j > 0 || j > 0) else { return nil }
                rules.append(rule)
            }
        }
        guard !rules.isEmpty else { return nil }
        self.rules = rules
    }

    /// "Mo-Fr 08:00-12:00, Sa 09:00-12:00" is two rules. The comma in "08:00-12:00,14:00-18:00" isn't a new one.
    private static func additions(_ s: String) -> [String] {
        var out: [String] = [""], sawTime = false
        let pieces = s.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
        for (i, piece) in pieces.enumerated() {
            let startsWithLetter = piece.trimmingCharacters(in: .whitespaces).first?.isLetter == true && !piece.trimmingCharacters(in: .whitespaces).hasPrefix("sun")
            if i > 0, sawTime, startsWithLetter { out.append(piece); sawTime = piece.contains(":") } else {
                out[out.count - 1] += (i > 0 ? "," : "") + piece
                sawTime = sawTime || piece.contains(":")
            }
        }
        return out
    }

    private static let days = ["mo": 0, "tu": 1, "we": 2, "th": 3, "fr": 4, "sa": 5, "su": 6]
    private static let months = ["jan": 1, "feb": 2, "mar": 3, "apr": 4, "may": 5, "jun": 6, "jul": 7, "aug": 8, "sep": 9, "oct": 10, "nov": 11, "dec": 12]

    private static func rule(_ text: String, adds: Bool) -> Rule? {
        var rest = Substring(text.lowercased())
        var rule = Rule(weekdays: nil, season: [], spans: [], adds: adds)
        func skip() { while let c = rest.first, c == " " || c == ":" { rest.removeFirst() } }
        func word(_ table: [String: Int], _ length: Int) -> Int? {
            guard let v = table[String(rest.prefix(length))] else { return nil }
            rest.removeFirst(length)
            while let c = rest.first, c.isLetter { _ = c; rest.removeFirst() }   // "Mon", "October"
            return v
        }
        func number() -> Int? {
            let digits = rest.prefix { $0.isNumber }
            guard let n = Int(digits), digits.count <= 2 else { return nil }
            rest.removeFirst(digits.count)
            return n
        }
        // The season, such as "Apr-Oct" or "Jun 15-Sep 15"
        while months[String(rest.prefix(3))] != nil {
            guard let m = word(months, 3) else { return nil }
            var from = m * 100 + 1, to = m * 100 + 31
            func dayOfMonth() -> Int? {
                let keep = rest
                if rest.first == " " { rest.removeFirst() }
                if let d = number(), d <= 31, rest.first != ":" { return d }
                rest = keep
                return nil
            }
            if let d = dayOfMonth() { from = m * 100 + d; to = from }
            if rest.first == "-" {
                rest.removeFirst()
                if let m2 = word(months, 3) { to = m2 * 100 + (dayOfMonth() ?? 31) } else if let d = number() { to = m * 100 + d } else { return nil }
            }
            rule.season.append(Span(from: from, to: to))
            if rest.first == "," { rest.removeFirst() }
            skip()
        }
        // The weekdays, such as "Mo-Fr,PH"
        while true {
            if rest.hasPrefix("ph") || rest.hasPrefix("sh") {
                rest.removeFirst(2)
                rule.holidays = true
                if rule.weekdays == nil { rule.weekdays = [] }
            } else if let a = word(days, 2) {
                var set = rule.weekdays ?? []
                if rest.first == "[" { return nil }   // "the first Sunday"
                if rest.first == "-" {
                    rest.removeFirst()
                    guard let b = word(days, 2) else { return nil }
                    var d = a
                    while true { set.insert(d); if d == b { break }; d = (d + 1) % 7 }
                } else { set.insert(a) }
                rule.weekdays = set
            } else { break }
            if rest.first == "," { rest.removeFirst() }
            if rest.first == " ", let c = rest.dropFirst().first, c.isLetter { rest.removeFirst() }
        }
        skip()
        if rest.hasPrefix("off") || rest.hasPrefix("closed") { return rule }
        if rest.hasPrefix("24/7") || rest.hasPrefix("24 hours") || rest.hasPrefix("open") || (rest.isEmpty && (rule.weekdays != nil || !rule.season.isEmpty)) {
            rule.spans = [Span(from: 0, to: 1440)]
            return rule
        }
        func time() -> Int? {
            if rest.hasPrefix("sunrise") || rest.hasPrefix("dawn") { rest.removeFirst(rest.hasPrefix("dawn") ? 4 : 7); return 7 * 60 }
            if rest.hasPrefix("sunset") || rest.hasPrefix("dusk") { rest.removeFirst(rest.hasPrefix("dusk") ? 4 : 6); return 19 * 60 }
            guard let h = number(), h <= 48 else { return nil }
            guard let c = rest.first, c == ":" || c == "." || c == "h" else { return h * 60 }
            rest.removeFirst()
            return h * 60 + (number() ?? 0)
        }
        while !rest.isEmpty {
            guard let from = time() else { return nil }
            while rest.first == " " { rest.removeFirst() }
            var to = 1440
            if rest.first == "-" {
                rest.removeFirst()
                while rest.first == " " { rest.removeFirst() }
                guard let t = time() else { return nil }
                to = t
                if rest.first == "+" { rest.removeFirst() }
            } else if rest.first == "+" { rest.removeFirst() } else { return nil }
            if to <= from { to += 1440 }
            rule.spans.append(Span(from: from, to: to))
            while let c = rest.first, c == "," || c == " " { _ = c; rest.removeFirst() }
        }
        return rule.spans.isEmpty ? nil : rule
    }

    /// The times on one day, in minutes after its midnight. The last can end after it.
    func spans(on date: Date, _ calendar: Calendar) -> [Span] {
        let c = calendar.dateComponents([.weekday, .month, .day], from: date)
        guard let w = c.weekday, let m = c.month, let d = c.day else { return [] }
        let weekday = (w + 5) % 7, day = m * 100 + d
        var out: [Span] = []
        for r in rules {
            if let days = r.weekdays, !days.contains(weekday) { continue }
            if !r.season.isEmpty, !r.season.contains(where: { $0.from <= $0.to ? $0.from ... $0.to ~= day : day >= $0.from || day <= $0.to }) { continue }
            out = r.adds ? out + r.spans : r.spans
        }
        return out.sorted { $0.from < $1.from }
    }

    public func state(at now: Date, in zone: TimeZone) -> State {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let midnight = calendar.startOfDay(for: now)
        var all: [(from: Date, to: Date)] = []
        for i in -1 ... 7 {
            guard let day = calendar.date(byAdding: .day, value: i, to: midnight) else { continue }
            for s in spans(on: day, calendar) {
                guard let a = calendar.date(byAdding: .minute, value: s.from, to: day), let b = calendar.date(byAdding: .minute, value: s.to, to: day) else { continue }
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
