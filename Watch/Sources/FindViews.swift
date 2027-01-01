import SwiftUI

/// The search field, and the places that the person likely wants.
struct HomeView: View {
    @Environment(WatchModel.self) private var model
    @State private var text = ""

    var body: some View {
        List {
            if let trip = model.onPhone {
                Button { model.join() } label: { SpotRow(symbol: "iphone", color: Theme.accent, title: trip.name, note: model.isJoining ? "Getting it from your iPhone…" : "On your iPhone") }
            }
            TextField("Search", text: $text)
                .submitLabel(.search)
                .onSubmit {
                    let asked = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    text = ""
                    if !asked.isEmpty { model.path.append(.results(asked)) }
                }
            ForEach(model.spots) { SpotLink(spot: $0) }
            if model.spots.isEmpty {
                Text("Places that you save or go to show up here.").font(.footnote).foregroundStyle(Theme.muted).listRowBackground(Color.clear)
            }
        }
        .navigationTitle { Text("Wayfinder").foregroundStyle(Theme.pink) }
    }
}

private struct SpotLink: View {
    let spot: Wrist.Spot

    var body: some View {
        NavigationLink(value: WatchModel.Page.ways(spot)) {
            SpotRow(symbol: spot.symbol, color: Color(hex: GroupColor.hex(spot.group)), title: spot.name, note: spot.note)
        }
    }
}

struct ResultsView: View {
    let text: String
    @Environment(WatchModel.self) private var model
    @State private var tries = 0

    var body: some View {
        Group {
            switch model.results {
            case .looking: ProgressView("Searching")
            case .noPhone: ProblemView.noPhone { tries += 1 }
            case .noPosition: ProblemView.noPosition(isDenied: model.position.isDenied) { tries += 1 }
            case .problem(let problem): ProblemView(title: problem.text, text: "Your iPhone looked for “\(text)”.") { tries += 1 }
            case .here(let all) where all.isEmpty: ProblemView(title: "Nothing found", text: "Your iPhone searched the maps on it for “\(text)”.") { tries += 1 }
            case .here(let all): List(all) { SpotLink(spot: $0) }
            }
        }
        .navigationTitle(text)
        .task(id: tries) { await model.search(text) }
    }
}

/// How to go to a place.
struct WaysView: View {
    let spot: Wrist.Spot
    @Environment(WatchModel.self) private var model
    @State private var tries = 0

    var body: some View {
        Group {
            switch model.ways[.walk] ?? .looking {
            case .noPhone: ProblemView.noPhone { tries += 1 }
            case .noPosition: ProblemView.noPosition(isDenied: model.position.isDenied) { tries += 1 }
            default:
                List(WatchModel.modes) { mode in row(mode, model.ways[mode] ?? .looking) }
            }
        }
        .navigationTitle(spot.name)
        .task(id: tries) { await model.findWays(to: spot) }
    }

    @ViewBuilder private func row(_ mode: TravelMode, _ way: WatchModel.Found<WatchModel.Way>) -> some View {
        switch way {
        case .here(let way) where mode == .transit:
            let first = way.trips.min { $0.arrive ?? .distantFuture < $1.arrive ?? .distantFuture }
            NavigationLink(value: WatchModel.Page.departures(spot)) {
                row(mode, note: first?.arrive.map { "By " + Units.time($0, in: way.zone) } ?? "", seconds: first?.shownSeconds ?? 0)
            }
        case .here(let way):
            if let trip = way.trips.first {
                Button { Task { await model.go(trip, to: spot) } } label: { row(mode, note: model.units.distance(trip.meters), seconds: trip.seconds) }
            }
        case .problem(let problem): SpotRow(symbol: mode.symbol, color: Theme.button, title: mode.label, note: problem.text)
        default:
            HStack {
                SpotRow(symbol: mode.symbol, color: Theme.mode(mode), title: mode.label, note: "")
                Spacer(minLength: 0)
                ProgressView().frame(width: 24)
            }
        }
    }

    private func row(_ mode: TravelMode, note: String, seconds: Double) -> some View {
        HStack {
            SpotRow(symbol: mode.symbol, color: Theme.mode(mode), title: mode.label, note: note)
            Spacer(minLength: 0)
            Text(Units.duration(seconds)).font(.body.weight(.semibold)).monospacedDigit().lineLimit(1).fixedSize()
        }
    }
}

/// The next trips by public transport. The person chooses when to leave.
struct DeparturesView: View {
    let spot: Wrist.Spot
    @Environment(WatchModel.self) private var model

    var body: some View {
        Group {
            switch model.ways[.transit] ?? .looking {
            case .looking: ProgressView("Searching")
            case .noPhone: ProblemView.noPhone(again)
            case .noPosition: ProblemView.noPosition(isDenied: model.position.isDenied, again)
            case .problem(let problem): ProblemView(title: problem.text, text: "Your iPhone looked for buses and trains to \(spot.name).", again: again)
            case .here(let way): TimelineView(.periodic(from: .now, by: 15)) { list(way, at: $0.date) }
            }
        }
        .navigationTitle("Leave at")
    }

    private func again() { Task { await model.findDepartures(to: spot) } }

    @ViewBuilder private func list(_ way: WatchModel.Way, at now: Date) -> some View {
        // A minute late, most people still catch it
        let trips = way.trips.filter { $0.leave ?? .distantPast > now.addingTimeInterval(-60) }
        if trips.isEmpty { ProblemView(title: "These have left", text: "Your iPhone can look for the next ones.", again: again) } else {
            List {
                ForEach(trips, id: \.self) { trip in
                    Button { Task { await model.go(trip, to: spot, zone: way.zone) } } label: { DepartureRow(trip: trip, zone: way.zone, now: now) }
                }
                if let day = way.ended.flatMap({ try? Date($0, strategy: .iso8601.year().month().day()) }) {
                    Text("Some timetables ended in \(day.formatted(.dateTime.month(.wide).year())). Their times are those of their last weeks.").font(.footnote).foregroundStyle(Theme.muted).listRowBackground(Color.clear)
                }
            }
        }
    }
}

private struct DepartureRow: View {
    let trip: Trip
    let zone: TimeZone
    let now: Date

    var body: some View {
        let lines = trip.rides.map(\.value)
        VStack(alignment: .leading, spacing: 4) {
            if let leave = trip.leave, let arrive = trip.arrive {
                Text(Units.times(leave, arrive, in: zone, now: now)).font(.body.weight(.semibold)).monospacedDigit().lineLimit(2).minimumScaleFactor(0.8)
            }
            HStack(spacing: 4) {
                ForEach(Array(lines.prefix(3).enumerated()), id: \.offset) { LineBadge(line: $0.element) }
                if lines.count > 3 { Text("+\(lines.count - 3)").font(.footnote).foregroundStyle(Theme.muted) }
                Spacer(minLength: 4)
                Text(when).font(.footnote).foregroundStyle(Theme.muted).lineLimit(1).fixedSize()
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }

    private var when: String {
        let seconds = trip.leave?.timeIntervalSince(now) ?? 0
        return seconds < 30 ? "Now" : seconds < 5400 ? "In " + Units.duration(seconds) : ""
    }
}
