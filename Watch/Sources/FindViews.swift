import SwiftUI

/// The search field, and the places that the person likely wants.
struct HomeView: View {
    @Environment(WatchModel.self) private var model
    @State private var text = ""

    var body: some View {
        List {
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

    @ViewBuilder private func row(_ mode: TravelMode, _ way: WatchModel.Found<Trip>) -> some View {
        switch way {
        case .here(let trip):
            Button { Task { await model.go(trip, to: spot) } } label: {
                HStack {
                    SpotRow(symbol: mode.symbol, color: Theme.mode(mode), title: mode.label, note: model.units.distance(trip.meters))
                    Spacer(minLength: 0)
                    Text(Units.duration(trip.seconds)).font(.body.weight(.semibold)).monospacedDigit().lineLimit(1).fixedSize()
                }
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
}
