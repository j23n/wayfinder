import SwiftUI

struct RootView: View {
    @Environment(WatchModel.self) private var model

    var body: some View {
        @Bindable var model = model
        if let going = model.going {
            if going.guide.progress.hasArrived { ArrivedView(name: going.spot.name) } else { GuidanceView(going: going) }
        } else if model.waiting != nil { AskView() } else {
            NavigationStack(path: $model.path) {
                HomeView()
                    .navigationDestination(for: WatchModel.Page.self) { page in
                        switch page {
                        case .results(let text): ResultsView(text: text)
                        case .ways(let spot): WaysView(spot: spot)
                        case .departures(let spot): DeparturesView(spot: spot)
                        }
                    }
            }
        }
    }
}

/// Asked once, before the first trip.
struct AskView: View {
    @Environment(WatchModel.self) private var model

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                Text("Feel each step with your wrist down").font(.headline)
                Text("Turns and stops then come as notifications.").font(.footnote).foregroundStyle(Theme.muted)
                Button("Allow") { Task { await model.answerAboutNotifications(true) } }.buttonStyle(MainButton()).padding(.top, 8)
                Button("Not now") { Task { await model.answerAboutNotifications(false) } }.buttonStyle(MainButton(fill: Theme.button))
            }
            .padding(.horizontal, 8)
        }
    }
}

struct MainButton: ButtonStyle {
    var fill = Theme.accent

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.semibold))
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(fill, in: .capsule)
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}

/// A row with a round icon, a name and a line under it.
struct SpotRow: View {
    let symbol: String
    let color: Color
    let title: String
    let note: String

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 30, height: 30)
                .background(color, in: .circle)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 0) {
                Text(title).font(.body.weight(.semibold)).lineLimit(2).minimumScaleFactor(0.85)
                if !note.isEmpty { Text(note).font(.footnote).foregroundStyle(Theme.muted).lineLimit(1) }
            }
        }
        .padding(.vertical, 4)
    }
}

/// Something that the watch can't do right now, and how to go on.
struct ProblemView: View {
    let title: String
    let text: String
    let again: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.headline)
                Text(text).font(.footnote).foregroundStyle(Theme.muted)
                Button("Try again", action: again).buttonStyle(MainButton()).padding(.top, 8)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 8)
        }
    }

    static func noPhone(_ again: @escaping () -> Void) -> ProblemView {
        ProblemView(title: "Your iPhone isn’t near", text: "It has the maps and finds the way. Once you’re going, your watch manages alone.", again: again)
    }

    static func noPosition(isDenied: Bool, _ again: @escaping () -> Void) -> ProblemView {
        ProblemView(title: "Where are you?", text: isDenied ? "Allow Wayfinder to use your location in the watch’s Settings, under Privacy & Security." : "Your watch doesn’t know yet. It works best under the open sky.", again: again)
    }
}

extension Wrist.Problem {
    var text: String {
        switch self {
        case .noMap: "Your iPhone has no map for this trip"
        case .noWay: "No way there"
        case .tooFar: "Too far"
        case .walkingIsFaster: "Walking is faster"
        case .broken: "That didn’t work"
        }
    }
}
