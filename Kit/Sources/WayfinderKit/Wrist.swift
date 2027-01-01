import Foundation

/// What the iPhone and the watch say to each other. The watch has no maps, so it asks the iPhone for places and ways, and then
/// follows a way alone.
public enum Wrist {
    /// A place as the watch shows it.
    public struct Spot: Codable, Hashable, Sendable, Identifiable {
        public var id: String
        public var name: String
        /// Its kind's SF Symbol and group.
        public var symbol: String
        public var group: String
        public var coordinate: Coordinate
        /// Such as "2.1 km, open" or "Want to go".
        public var note: String

        public init(id: String, name: String, symbol: String, group: String, coordinate: Coordinate, note: String) {
            (self.id, self.name, self.symbol, self.group, self.coordinate, self.note) = (id, name, symbol, group, coordinate, note)
        }
    }

    /// What the iPhone sends before anyone asks, so that the watch also has it alone.
    public struct Known: Codable, Hashable, Sendable {
        public var spots: [Spot]
        public var miles: Bool

        public init(spots: [Spot] = [], miles: Bool = false) { (self.spots, self.miles) = (spots, miles) }
    }

    public enum Question: Codable, Hashable, Sendable {
        case search(String, near: Coordinate?)
        /// - Parameter heading: the direction of travel, when the person is on their way already.
        case way(to: Spot, from: Coordinate, mode: TravelMode, heading: Double?)
        /// What to draw around a part of a way.
        case streets(along: Path, mode: TravelMode)
        /// The trip that the iPhone follows now.
        case led
        /// The person ended that trip on the watch.
        case end(UUID)
        /// Another piece of an answer.
        case more(answer: UUID, piece: Int)
    }

    public enum Problem: String, Codable, Error, Sendable {
        /// One of the ends isn't on the iPhone's maps.
        case noMap
        case noWay, tooFar, broken
        /// Buses and trains go there, but later than someone on foot.
        case walkingIsFaster
    }

    /// The next trips by public transport, the first one to leave in front.
    public struct Departures: Codable, Hashable, Sendable {
        public var trips: [Trip]
        /// The time zone of the trips' place, such as "Europe/Rome".
        public var zone: String
        /// The last day of a timetable that has ended, such as "2027-03-02".
        public var ended: String?

        /// - Parameter all: in any order. Only the first few to leave stay, because each makes the answer longer.
        public init(_ all: [Trip], zone: String, ended: String? = nil) {
            trips = Array(all.sorted { ($0.leave ?? .distantPast, $0.arrive ?? .distantPast) < ($1.leave ?? .distantPast, $1.arrive ?? .distantPast) }.prefix(6)).map(\.forWrist)
            (self.zone, self.ended) = (zone, ended)
        }
    }

    /// A trip that started on the iPhone, which tells the watch about it before anyone asks.
    public struct Leading: Codable, Hashable, Sendable {
        public var id: UUID
        /// Counts the new routes.
        public var route: Int
        /// Where it leads.
        public var name: String
        /// Whether the iPhone shows notifications with this trip's prompts. The system sends those to the watch.
        public var notifies: Bool

        public init(id: UUID = UUID(), route: Int = 0, name: String, notifies: Bool = false) { (self.id, self.route, self.name, self.notifies) = (id, route, name, notifies) }
    }

    /// All that the watch needs to follow that trip too.
    public struct Led: Codable, Hashable, Sendable {
        public var id: UUID
        public var route: Int
        public var spot: Spot
        public var trip: Trip
        public var zone: String
        /// How many of the chosen stops on the way the person has left behind.
        public var passed: Int

        public init(_ leading: Leading, spot: Spot, trip: Trip, zone: String, passed: Int = 0) {
            (id, route, self.spot, self.trip, self.zone, self.passed) = (leading.id, leading.route, spot, trip.forWrist, zone, passed)
        }
    }

    public enum Answer: Codable, Hashable, Sendable {
        case spots([Spot])
        case way(Trip)
        case departures(Departures)
        case streets(Sketch)
        /// Nil when the iPhone follows no trip any more.
        case led(Led?)
        case problem(Problem)
    }

    public static func data(_ value: some Encodable) throws -> Data {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        return try encoder.encode(value)
    }

    public static func read<Value: Decodable>(_ type: Value.Type, from data: Data) throws -> Value { try PropertyListDecoder().decode(type, from: data) }

    private struct Piece: Codable {
        var answer: UUID
        var count: Int
        var data: Data
    }

    /// The iPhone's answers, cut into pieces: one message can have 65 KB, and a long drive is larger.
    public struct Outbox: Sendable {
        private var kept: [(id: UUID, pieces: [Data])] = []
        private let size: Int

        public init(size: Int = 50_000) { self.size = size }

        /// The first piece. The others wait until the watch asks for them, and the last few answers stay for that.
        public mutating func add(_ answer: Answer) throws -> Data {
            let data = try Wrist.data(answer), id = UUID(), count = max(1, (data.count + size - 1) / size)
            let pieces = try (0 ..< count).map { try Wrist.data(Piece(answer: id, count: count, data: data.dropFirst($0 * size).prefix(size))) }
            if count > 1 { kept = kept.suffix(5) + [(id, pieces)] }
            return pieces[0]
        }

        public func piece(_ i: Int, of answer: UUID) -> Data? {
            kept.first { $0.id == answer }.flatMap { $0.pieces.indices.contains(i) ? $0.pieces[i] : nil }
        }
    }

    /// Asks a question and puts the answer's pieces together.
    /// - Parameter send: takes a message to the iPhone, and gives its reply.
    public static func ask(_ question: Question, isolation: isolated (any Actor)? = #isolation, send: (Data) async throws -> Data) async throws -> Answer {
        let first = try read(Piece.self, from: try await send(try data(question)))
        var all = first.data
        for i in 1 ..< max(1, first.count) { all += try read(Piece.self, from: try await send(try data(Question.more(answer: first.answer, piece: i)))).data }
        return try read(Answer.self, from: all)
    }
}

extension Trip {
    /// Without what the watch has no room for.
    public var forWrist: Trip {
        var trip = self
        (trip.ways, trip.limits, trip.heights) = ([], [], nil)
        for i in trip.steps.indices { trip.steps[i].lanes = [] }
        return trip
    }
}
