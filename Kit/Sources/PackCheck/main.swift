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
}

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
}

do {
    guard CommandLine.arguments.count == 2 else { throw CocoaError(.fileNoSuchFile) }
    let questions = try JSONDecoder().decode(Questions.self, from: FileHandle.standardInput.readDataToEndOfFile())
    let pack = try Pack(folder: URL(fileURLWithPath: CommandLine.arguments[1]))
    var answers = Answers()
    if pack.info.sizes["timetable"] != nil {
        // The app shows a map also without its timetable, so a broken one makes no other noise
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
    answers.searches = questions.searches.map { !pack.places.search($0, from: pack.info.start.coordinate).isEmpty }
    FileHandle.standardOutput.write(try JSONEncoder().encode(answers))
} catch {
    FileHandle.standardError.write(Data("The app can't open this map: \(error)\n".utf8))
    exit(1)
}
