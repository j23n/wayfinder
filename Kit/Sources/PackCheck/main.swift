import Foundation
import WayfinderKit

// Opens a map the way the app does and asks it for places, journeys and departures. pipeline/check.py runs it on the
// old and on the new build of a map, with the same questions, and compares the answers.
//
//     swift run --package-path Kit packcheck Maps/rome < questions.json

struct Questions: Decodable {
    /// Unix times to leave at.
    var times: [Double]
    /// Trips by public transport: latitude and longitude of the start, then of the end.
    var trips: [[Double]]
    /// Points to list the departures at.
    var stops: [[Double]]
    var searches: [String]
    /// Places to look for any departure at: latitude, longitude and how many meters around.
    var served: [[Double]]?
    /// Unix times to look at them from.
    var hours: [Double]?
    /// Departures from the operators' files: latitude, longitude and Unix time.
    var expected: [[Double]]?
    /// More of them, from any file: latitude, longitude, Unix time and an index in `modes`. 0 is any mode.
    var like: [[Double]]?
    /// Points where no departure may be there twice.
    var once: [[Double]]?
    /// IDs of the map's metro and tram lines.
    var rails: [String]?
    /// Stops to collect the signs of the timetable's metros and trams at.
    var signs: [[Double]]?
}

let rails: Set = ["tram", "subway", "funicular", "train"]
let modes = ["", "tram", "subway", "funicular", "train", "ferry"]

struct Answers: Encodable {
    /// Minutes until each trip arrives, in the order of the times and then of the trips. Nil when there is none.
    var trips: [Double?] = []
    /// How many departures there are of each mode, for each of the times. Empty without a timetable.
    var departures: [[String: Int]] = []
    /// Whether each search found something.
    var searches: [Bool] = []
    /// Whether anything leaves from each of the places.
    var served: [Bool] = []
    /// Whether the timetable has each of the departures.
    var expected: [Bool] = []
    /// Whether something of that mode leaves from near there within half an hour of each of the times, or a train within 5 minutes.
    var like: [Bool] = []
    /// How many departures there are at the points of `once`, and how many of them are there twice.
    var departed = 0, twice = 0
    /// Some of those that are there twice.
    var again: [String] = []
    /// Whether the app has times for each of the `rails` on some day of the week after the first time.
    var rails: [Bool] = []
    /// The signs of the timetable's metros and trams at the points of `signs`.
    var signs: [String] = []
}

/// One operator's tram is another's train, such as the one to Bologna's airport. But none is a bus or a ferry.
func alike(_ a: String, _ b: String) -> Bool { a == b || rails.contains(a) && rails.contains(b) }

/// 230 for 230_OP1, as versions.py has it.
func plain(_ line: String) -> String { String(line.uppercased().split { "_ /-".contains($0) }.first ?? "") }

do {
    guard CommandLine.arguments.count == 2 else { throw CocoaError(.fileNoSuchFile) }
    let questions = try JSONDecoder().decode(Questions.self, from: FileHandle.standardInput.readDataToEndOfFile())
    let pack = try Pack(folder: URL(fileURLWithPath: CommandLine.arguments[1]))
    var answers = Answers()
    // The app shows a map also without its articles or its timetable, so a broken one makes no other noise
    if pack.info.sizes["articles"] != nil, pack.articles == nil { throw Pack.Problem.damaged("articles") }
    if pack.info.sizes["timetable"] != nil {
        guard let timetable = pack.timetable else { throw Pack.Problem.damaged("timetable") }
        for time in questions.times.map(Date.init(timeIntervalSince1970:)) {
            for t in questions.trips where t.count == 4 {
                let found = timetable.journeys(from: Coordinate(lat: t[0], lon: t[1]), to: Coordinate(lat: t[2], lon: t[3]), leaving: time)
                answers.trips.append(found.map(\.arrive).min().map { ($0.timeIntervalSince(time) / 60).rounded() })
            }
            var count: [String: Int] = [:]
            for s in questions.stops where s.count == 2 {
                for d in timetable.departures(near: Coordinate(lat: s[0], lon: s[1]), within: 200, after: time, limit: 200) { count[d.line.mode, default: 0] += 1 }
            }
            answers.departures.append(count)
            for s in questions.once ?? [] where s.count == 2 {
                var seen: [String: [Coordinate]] = [:]
                for d in timetable.departures(near: Coordinate(lat: s[0], lon: s[1]), within: 40, after: time, limit: 200) {
                    answers.departed += 1
                    let line = d.line.ref.isEmpty ? d.line.name : d.line.ref
                    let key = "\(plain(line)) \(d.headsign) \(Int(d.time.timeIntervalSince1970) / 60)", others = seen[key] ?? []
                    seen[key, default: []].append(d.from)
                    // Two trains that were joined on the way are there twice, but they began at different stations
                    if d.line.mode == "train" ? others.contains(where: { $0.distance(to: d.from) < 1000 }) : !others.isEmpty {
                        answers.twice += 1
                        if answers.again.count < 50 { answers.again.append("\(line) to \(d.headsign) at \(s[0]), \(s[1])") }
                    }
                }
            }
        }
        answers.served = (questions.served ?? []).map { s in
            let at = Coordinate(lat: s[0], lon: s[1])
            return (questions.hours ?? []).contains { !timetable.departures(near: at, within: s[2], after: Date(timeIntervalSince1970: $0), limit: 1).isEmpty }
        }
        answers.expected = (questions.expected ?? []).map { e in
            let time = Date(timeIntervalSince1970: e[2] - 61)
            return timetable.departures(near: Coordinate(lat: e[0], lon: e[1]), within: 60, after: time, limit: 5000).contains { abs($0.time.timeIntervalSince1970 - e[2]) < 60 }
        }
    }
    if let timetable = pack.timetable {
        answers.like = (questions.like ?? []).map { e in
            func leaves(within meters: Double, _ seconds: Double, _ isOne: (String) -> Bool) -> Bool {
                timetable.departures(near: Coordinate(lat: e[0], lon: e[1]), within: meters, after: Date(timeIntervalSince1970: e[2] - seconds), limit: 1000)
                    .contains { $0.time.timeIntervalSince1970 <= e[2] + seconds && isOne($0.line.mode) }
            }
            let mode = modes[Int(e[3])]
            // Another operator's train may leave half an hour later, but hardly at the same time. And one's tram may be the
            // other's train, such as Genoa's to Casella, whose stations the two place far apart
            return mode == "train" ? leaves(within: 600, 300) { alike($0, mode) }
                : leaves(within: 150, 1800) { e[3] == 0 || alike($0, mode) } || rails.contains(mode) && leaves(within: 600, 300) { $0 == "train" }
        }
    }
    if let timetable = pack.timetable, let now = questions.times.first.map(Date.init(timeIntervalSince1970:)) {
        let zone = TimeZone(identifier: pack.info.timezone) ?? .current
        answers.rails = (questions.rails ?? []).map { id in
            guard let line = pack.railways?.line(id), let start = line.ways.first?.stops.first else { return false }
            // What its page shows
            let shown = timetable.current(line, near: start.coordinate, at: now, in: zone) ?? line
            return (0 ..< 7).contains { day in shown.ways.indices.contains { timetable.service(of: shown, way: $0, at: now.addingTimeInterval(Double(day) * 86400), in: zone) != nil } }
        }
        answers.signs = Set((questions.signs ?? []).flatMap { s in
            timetable.lines(near: Coordinate(lat: s[0], lon: s[1]), within: 60).filter { ["tram", "subway"].contains($0.line.mode) }.map(\.line.sign)
        }).sorted()
    }
    answers.searches = questions.searches.map { !pack.places.search($0, from: pack.info.start.coordinate).isEmpty }
    FileHandle.standardOutput.write(try JSONEncoder().encode(answers))
} catch {
    FileHandle.standardError.write(Data("The app can't open this map: \(error)\n".utf8))
    exit(1)
}
